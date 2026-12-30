import Foundation

/// Which lines of a block, as typed, the reader did not take.
extension ConfigService {
    /// One line: its text (a list entry's, after the dash), the column that starts at, and how
    /// the reader took it.
    struct ScannedLine {
        let number: Int
        var text: String
        var column: Int
        var isItem: Bool
        /// Typed at column 0, where only a list item can belong to the block.
        var isStray: Bool
        var isPlaced: Bool
        let kinds: [YAMLCodec.ParseNote]
        let isAddress: Bool
        var key: String?
        /// The key the app knows that the line starts with, its colon left out or not.
        var name: String?
    }

    /// The last key that was read, and where its value starts when that is a later line.
    struct LineOwner {
        let key: String
        let column: Int
        let isEmpty: Bool
        var child: Int?
    }

    /// Walks a block's lines as typed and sorts what the reader did not take from them: under
    /// the key a line names, under the key above whose value it was part of, or by its number.
    struct UnreadLineScan {
        let isList: Bool
        let known: Set<String>
        let notes: [Int: [YAMLCodec.ParseNote]]
        let ends: [Int: Int]

        private var found = Unread()
        private var listColumn: Int?
        private var keyColumn: Int?
        private var entry: Int?
        private var owner: LineOwner?
        /// The last unread line, when nothing was read since: deeper lines go with it.
        private var head: (column: Int, isRun: Bool)?
        /// The reader left the list at a mis-indented entry, so it read none after it.
        private var leftList = false
        /// The reader left the block at a line at column 0, so what follows is not in its value.
        private var leftBlock = false
        /// The last line of the list the reader passed over, counted from 1.
        private var passedOver = 0

        init(
            isList: Bool, known: Set<String>, notes: [Int: [YAMLCodec.ParseNote]], ends: [Int: Int]
        ) {
            (self.isList, self.known, self.notes, self.ends) = (isList, known, notes, ends)
        }

        mutating func unread(in section: YAMLCodec.Section, lines: [String]) -> Unread {
            var index = section.lines.lowerBound + 1
            while index < section.lines.upperBound {
                defer { index += 1 }
                let content = lines[index].trimmingCharacters(in: .whitespaces)
                if content.isEmpty || content.hasPrefix("#") { continue }
                let kinds = (notes[index + 1] ?? []).filter(\.holdsItsBlock)
                read(line(index, lines[index], content, kinds), isCarried:
                    section.carried.contains(index))
                guard let end = ends[index + 1] else { continue }
                // Text under `|`, or too deep, went with its key; a passed-over list is read on.
                if kinds.contains(where: \.damagesItsValue) { index = end - 1 }
                passedOver = max(passedOver, end)
            }
            return found
        }

        private func line(
            _ index: Int, _ line: String, _ content: String, _ kinds: [YAMLCodec.ParseNote]
        ) -> ScannedLine {
            let isItem = YAMLCodec.isListItem(content)
            let isAddress = YAMLCodec.isAddress(
                isItem ? content.dropFirst().trimmingCharacters(in: .whitespaces) : content)
            return ScannedLine(
                number: index + 1, text: content, column: line.prefix { $0 == " " }.count,
                isItem: isItem, isStray: !isItem && YAMLCodec.isAtMargin(line),
                isPlaced: !leftBlock && index >= passedOver
                    && !kinds.contains(where: \.isMisplaced),
                kinds: kinds, isAddress: isAddress)
        }

        private mutating func read(_ typed: ScannedLine, isCarried: Bool) {
            var line = typed
            let startsEntry = line.isItem && startEntry(&line)
            if startsEntry, leftList {
                found.paths[UnreadPath(entry: entry)] = line.number
            }
            if leftList { return }
            if !line.isItem, !line.isAddress { nameKey(of: &line) }
            guard line.isPlaced, !line.isStray else { return misplaced(line, isCarried) }
            if startsEntry, line.key == nil, line.name == nil, !line.text.isEmpty {
                // An entry typed as a single value.
                found.paths[UnreadPath(entry: entry)] = line.number
                return
            }
            if keyColumn == nil, !line.isItem, !line.text.isEmpty { keyColumn = line.column }
            if line.column == keyColumn, !line.isItem { placedKey(line) } else { placedValue(line) }
        }

        private func nameKey(of line: inout ScannedLine) {
            line.key = YAMLCodec.blockKey(in: line.text)
            let word = YAMLCodec.firstWord(of: line.text)
            let isWord = line.key != word && known.contains(word)
                && (line.key == nil || line.key?.hasPrefix(word + " ") == true)
            line.name = isWord ? word : line.key.flatMap { known.contains($0) ? $0 : nil }
        }

        // MARK: Lines that were read

        private mutating func placedKey(_ line: ScannedLine) {
            head = nil
            guard let key = line.key, line.name ?? key == key else {
                // `org_name Team: One` and an address were read as keys nobody typed.
                owner = nil
                let read = YAMLCodec.blockKey(in: line.text) ?? line.text
                found.cleared.insert(UnreadPath(entry: entry, key: read))
                unplaced(line)
                return
            }
            let text = line.text.trimmingCharacters(in: .whitespaces)
            owner = LineOwner(
                key: key, column: line.column,
                isEmpty: text.hasSuffix(":") || YAMLCodec.isOnlyKey(text))
            found.cleared.remove(UnreadPath(entry: entry, key: key))
            if line.kinds.contains(where: \.damagesItsValue) {
                loseOwner(line)
            } else if !line.kinds.isEmpty {
                found.paths[UnreadPath(entry: entry, key: key)] = line.number
            }
        }

        private mutating func placedValue(_ line: ScannedLine) {
            if owner?.child == nil { owner?.child = line.column }
            // An item after an unread line may have been typed under that line.
            if line.isAddress || (line.isItem && head != nil)
                || line.kinds.contains(where: \.damagesItsValue) {
                loseOwner(line)
            } else if !line.kinds.isEmpty {
                nameOwner(line)
            }
        }

        // MARK: Lines that were not

        private mutating func misplaced(_ line: ScannedLine, _ isCarried: Bool) {
            if line.column == 0 { leftBlock = true }
            if isCarried { followOn(line) } else { unplaced(line) }
        }

        private mutating func unplaced(_ line: ScannedLine) {
            if let head, line.column > head.column, line.name == nil { return followOn(line) }
            if let owner {
                let isDeeper = line.column > owner.column
                if owner.child == nil, isDeeper { self.owner?.child = line.column }
                let isInside = owner.isEmpty && isDeeper && line.column >= owner.child ?? 0
                let isItsItem = line.isItem && (owner.isEmpty || isDeeper)
                let isItsText = line.key == nil && line.name == nil && isDeeper
                if isInside || isItsItem || isItsText {
                    head = nil
                    return loseOwner(line)
                }
            }
            if let key = line.name ?? line.key {
                found.paths[UnreadPath(entry: entry, key: key)] = line.number
                head = (line.column, false)
            } else {
                found.add(line: line.number, from: line.isStray && !line.isAddress
                    ? ConfigSchema.displayText(YAMLCodec.firstWord(of: line.text)) : nil)
                head = (line.column, true)
            }
        }

        /// The line goes on from the unread one above it, or from the last key's value.
        private mutating func followOn(_ line: ScannedLine) {
            guard let head else { return loseOwner(line) }
            if head.isRun { found.add(line: line.number, joining: true) }
        }

        private mutating func nameOwner(_ line: ScannedLine) {
            guard let owner else { return found.add(line: line.number) }
            let path = UnreadPath(entry: entry, key: owner.key)
            found.paths[path] = found.paths[path] ?? line.number
        }

        private mutating func loseOwner(_ line: ScannedLine) {
            nameOwner(line)
            if let owner { found.cleared.insert(UnreadPath(entry: entry, key: owner.key)) }
        }

        // MARK: Entries

        /// Moves on to the next entry when the `- ` item starts one of the block's, not one of a
        /// list inside an entry; `line` is then the text after the dash.
        private mutating func startEntry(_ line: inout ScannedLine) -> Bool {
            guard isList else { return false }
            let rest = line.text.dropFirst()
            let text = rest.trimmingCharacters(in: .whitespaces)
            // The reader takes an item led by a tab as one at column 0.
            let isRead = !leftBlock && line.number > passedOver
                && !line.kinds.contains(where: \.isPassedOver)
            if leftList || !isRead || !(listColumn == nil || listColumn == line.column) {
                guard let key = YAMLCodec.blockKey(in: text), known.contains(key),
                      leftList || !isRead else { return false }
                leftList = true
            }
            entry = (entry ?? -1) + 1
            (keyColumn, owner, head, listColumn) = (nil, nil, nil, line.column)
            (line.text, line.isItem, line.isPlaced) = (text, false, true)
            line.column += 1 + rest.prefix { $0 == " " }.count
            return true
        }
    }
}

extension YAMLCodec.ParseNote {
    /// Every note but a repeated key, whose last copy is the one read.
    var holdsItsBlock: Bool {
        if case .duplicateKey = kind { return false }
        return true
    }

    /// The line's key was read, and its value was not.
    var damagesItsValue: Bool {
        switch kind {
        case .blockScalar, .unclosedFlow, .nestingTooDeep: true
        default: false
        }
    }

    /// The line is not in the block's value. A tab with no space before it reads at column 0.
    var isMisplaced: Bool {
        if case .tab(spaces: 0) = kind { return true }
        return isPassedOver
    }

    var isPassedOver: Bool {
        switch kind {
        case .indentation, .noKey, .orphanItems, .secondDocument: true
        default: false
        }
    }
}
