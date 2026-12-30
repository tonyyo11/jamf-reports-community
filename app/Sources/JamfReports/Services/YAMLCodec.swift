import Foundation

enum YAMLCodec {
    enum YAMLScalar: Equatable, Sendable {
        case string(String)
        case int(Int)
        case bool(Bool)
        case null
    }

    indirect enum YAMLValue: Equatable, Sendable {
        case scalar(YAMLScalar)
        case mapping(YAMLMapping)
        case sequence([YAMLValue])
    }

    struct YAMLEntry: Equatable, Sendable {
        var key: String
        var value: YAMLValue
    }

    struct YAMLMapping: Equatable, Sendable {
        var entries: [YAMLEntry]

        /// The last value set for `key`, the one the report engine's decoder reads.
        func value(for key: String) -> YAMLValue? {
            entries.last { $0.key == key }?.value
        }

        /// Replaces the value `value(for:)` returns, so an edit lands where it is read.
        mutating func set(_ key: String, value: YAMLValue) {
            if let index = entries.lastIndex(where: { $0.key == key }) {
                entries[index].value = value
            } else {
                entries.append(.init(key: key, value: value))
            }
        }
    }

    struct YAMLDocument: Equatable, Sendable {
        var originalText: String
        var root: YAMLValue
        /// Keys whose values were reconstructed from the corrupt
        /// `key: []` + orphaned `- item` pattern (written by GUI builds
        /// prior to the compact-sequence parser fix). Empty for well-formed
        /// documents. Callers should log a warning and re-save to heal the
        /// underlying file.
        var repairedKeys: Set<String> = []
        /// Lines the reader did not take as written, in line order. Empty for a well-formed file.
        var parseNotes: [ParseNote] = []
        /// The last line of what a note covers, by the note's line, where that is a later one: a
        /// list with no key, the text under `|` or `>`, a block nested too deep.
        var noteEnds: [Int: Int] = [:]
    }

    /// A line the reader did not take as written. `line` counts from 1.
    struct ParseNote: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// Indented `found` spaces where its block's keys sit at `expected`; not read.
            case indentation(found: Int, expected: Int)
            /// No `key: value` where a key was expected; not read.
            case noKey
            /// A tab in the indentation, which YAML does not allow; read as indented `spaces`.
            case tab(spaces: Int)
            /// The key is set again on `readLine`, and that value is the one read.
            case duplicateKey(String, readLine: Int)
            /// A `|` or `>` block value, which the reader does not support: the value reads as
            /// the indicator and the lines under it are not read.
            case blockScalar(key: String, indicator: String)
            /// List items with no key above them to belong to; not read.
            case orphanItems
            /// A `[` or `{` not closed on its line; the value reads as the line's text.
            case unclosedFlow
            /// A `---` after the first content line; what follows reads as the same document.
            case secondDocument
            /// Collections nested past `maxNestingDepth`: a flow list or mapping reads as its
            /// text, a block is not read.
            case nestingTooDeep
        }

        let line: Int
        let kind: Kind

        /// What happened to the line. Keys pass through `ConfigSchema.displayText`; no value
        /// typed in the file is shown.
        var detail: String {
            switch kind {
            case .indentation(let found, let expected):
                "indented \(Self.spaces(found)) where \(Self.spaces(expected)) were expected, "
                    + "so it was not read"
            case .noKey:
                "no \"key: value\" on this line, so it was not read"
            case .tab(let spaces):
                "a tab in the indentation, which YAML does not allow; read as indented "
                    + Self.spaces(spaces)
            case .duplicateKey(let key, let readLine) where readLine == line:
                "\"\(ConfigSchema.displayText(key))\" is set twice on this line; "
                    + "the second value is the one read"
            case .duplicateKey(let key, let readLine):
                "\"\(ConfigSchema.displayText(key))\" is set again on line \(readLine), "
                    + "and that value is the one read"
            case .blockScalar(let key, let indicator):
                "\"\(ConfigSchema.displayText(key))\" uses a block value (\(indicator)), which "
                    + "is not supported: it reads as \"\(indicator)\" and the lines under it "
                    + "are not read"
            case .orphanItems:
                "a list item with no key above it, so it was not read"
            case .unclosedFlow:
                "a [ or { list not closed on this line, so the value reads as this line's text"
            case .secondDocument:
                "a --- starts a second document, but the app reads one: everything after this "
                    + "line is read as part of the same file"
            case .nestingTooDeep:
                "nested more than \(YAMLCodec.maxNestingDepth) levels deep, so what is below "
                    + "that depth was not read as written"
            }
        }

        /// `Line N: <detail>`, as the Config screen lists it.
        var display: String { "Line \(line): \(detail)" }

        /// The line's text (for a block value, the lines under it) is not in what was read,
        /// so writing its block afresh loses it.
        var isUnread: Bool {
            switch kind {
            case .indentation, .noKey, .blockScalar, .orphanItems, .secondDocument,
                 .nestingTooDeep: true
            case .tab, .duplicateKey, .unclosedFlow: false
            }
        }

        private static func spaces(_ count: Int) -> String {
            count == 1 ? "1 space" : "\(count) spaces"
        }
    }

    /// How many collections (mappings, lists, `[` and `{` values) the reader follows into one
    /// another. Every level is a stack frame, and the file may be written by another Mac.
    static let maxNestingDepth = 64

    enum CodecError: Error, LocalizedError {
        case invalidTopLevel

        var errorDescription: String? {
            switch self {
            case .invalidTopLevel: "config.yaml must contain a top-level YAML mapping."
            }
        }
    }

    static func decode(_ text: String) throws -> YAMLDocument {
        // A byte-order mark is not part of the first key, and a CRLF is one line break: a
        // note's line number is then the one an editor shows, and `encode` does not write an
        // empty line after every line it keeps.
        let text = (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
            .replacingOccurrences(of: "\r\n", with: "\n")
        var parser = Parser(text: text)
        let root = parser.parseBlock(indent: 0)
        guard case .mapping = root else { throw CodecError.invalidTopLevel }
        let notes = parser.notes.enumerated()
            .sorted { ($0.element.line, $0.offset) < ($1.element.line, $1.offset) }
            .map(\.element)
        return YAMLDocument(
            originalText: text, root: root, repairedKeys: parser.repairedKeys, parseNotes: notes,
            noteEnds: parser.noteEnds)
    }

    static func emptyDocument() -> YAMLDocument {
        YAMLDocument(originalText: "", root: .mapping(.init(entries: [])))
    }

    static func encode(
        _ document: YAMLDocument,
        replacingTopLevelKeys keys: Set<String>,
        removingTopLevelKeys removed: Set<String> = []
    ) throws -> String {
        guard case .mapping(let root) = document.root else { throw CodecError.invalidTopLevel }

        var output: [String] = []
        let lines = document.originalText.components(separatedBy: .newlines)
        let blocks = replacedBlocks(in: lines, keys: keys, root: root)
        let removedLines = Set(removed.flatMap { key in
            topLevelBlockRanges(of: key, in: lines).flatMap { Array($0) }
        })
        var replaced: Set<String> = []
        var index = 0

        while index < lines.count {
            if removedLines.contains(index) {
                index += 1
            } else if let block = blocks[index], let value = root.value(for: block.key) {
                output.append(contentsOf: emitTopLevel(key: block.key, value: value))
                replaced.insert(block.key)
                index = block.end
            } else {
                output.append(lines[index])
                index += 1
            }
        }

        if output.last == "" {
            output.removeLast()
        }

        for entry in root.entries where keys.contains(entry.key) && !replaced.contains(entry.key) {
            if !output.isEmpty { output.append("") }
            output.append(contentsOf: emitTopLevel(key: entry.key, value: entry.value))
        }

        return output.joined(separator: "\n") + "\n"
    }

    /// The lines, counted from 1, that `encode` replaces for `keys` or drops for `removed`.
    static func replacedLines(
        _ document: YAMLDocument, replacingTopLevelKeys keys: Set<String>,
        removingTopLevelKeys removed: Set<String> = []
    ) -> [ClosedRange<Int>] {
        guard case .mapping(let root) = document.root else { return [] }
        let lines = document.originalText.components(separatedBy: .newlines)
        let dropped = removed.flatMap { topLevelBlockRanges(of: $0, in: lines) }
            .map { ($0.lowerBound + 1)...$0.upperBound }
        return (replacedBlocks(in: lines, keys: keys, root: root)
            .map { ($0.key + 1)...$0.value.end } + dropped)
            .sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Whether any of `ranges` (lines counted from 1) holds a `#` comment, on a line of its own
    /// or after a value. A replaced block is written afresh, without its comments.
    static func hasComment(_ document: YAMLDocument, onLines ranges: [ClosedRange<Int>]) -> Bool {
        let lines = document.originalText.components(separatedBy: .newlines)
        return ranges.contains { range in
            range.contains { number in
                guard number <= lines.count else { return false }
                let trimmed = lines[number - 1].trimmingCharacters(in: .whitespaces)
                return stripInlineComment(trimmed) != trimmed
            }
        }
    }

    /// Each key in `keys` that `root` sets, by the line its block starts on (counted from 0),
    /// with the line after the block. Only the last copy of a repeated key is the one read, so
    /// only it is rewritten; an earlier copy stays as typed.
    private static func replacedBlocks(
        in lines: [String], keys: Set<String>, root: YAMLMapping
    ) -> [Int: (key: String, end: Int)] {
        var last: [String: Range<Int>] = [:]
        for section in sections(in: lines) where section.isReadable && keys.contains(section.name) {
            last[section.name] = section.lines
        }
        return last.filter { root.value(for: $0.key) != nil }
            .reduce(into: [:]) { $0[$1.value.lowerBound] = ($1.key, $1.value.upperBound) }
    }

    /// Every top-level copy of `key` in `lines`, as the lines it spans (counted from 0, end
    /// exclusive), the same span `encode` replaces for the last copy.
    static func topLevelBlockRanges(
        of key: String, in lines: [String], endingAtNames: Bool = false
    ) -> [Range<Int>] {
        sections(in: lines, endingAtNames: endingAtNames)
            .filter { $0.isReadable && $0.name == key }.map(\.lines)
    }

    /// A top-level section as typed, with the lines a rewrite of it removes (counted from 0).
    struct Section {
        let name: String
        /// False for a section the app knows whose own name has no colon or is in quotes: the
        /// reader does not find it by its name.
        let isReadable: Bool
        fileprivate(set) var lines: Range<Int>
        /// Lines inside a bracket or quote opened on a line above.
        fileprivate(set) var carried = IndexSet()
    }

    /// The sections of a file, in order: the one answer to where a block ends, for the encoder and
    /// for every check of what a rewrite would remove. A section goes on to the next line at column
    /// 0 that is `name:` or that starts with a section the app knows or once knew, or to a `---`.
    /// Its last line is the last indented, `- ` or tab-led one, or one at column 0 that goes on
    /// from a value above it; blank lines, comments and stray words after that are not its own.
    /// `endingAtNames`: only a `name:` line ends one, for a redactor, which must rather take in
    /// too much.
    static func sections(in lines: [String], endingAtNames: Bool = false) -> [Section] {
        let starts = lines.map(sectionStart)
        let stops = lines.map { !endingAtNames && stripInlineComment($0) == "---" }
        var sections: [Section] = []
        var isOpen = false
        var value = OpenValue()
        for (index, line) in lines.enumerated() {
            if stops[index] { isOpen = false }
            // A section's word inside a value typed over several lines is that value's text.
            let isCarried = isOpen && index <= value.end
            if let start = starts[index], start.isReadable || !(isCarried || endingAtNames) {
                sections.append(
                    .init(name: start.name, isReadable: start.isReadable, lines: index..<index + 1))
                (isOpen, value) = (true, OpenValue())
            } else if isOpen {
                let content = line.trimmingCharacters(in: .whitespaces)
                if content.isEmpty || line.trimmingPrefix("\t").hasPrefix("#") { continue }
                if isBlockText(line) || isCarried || value.isMissing {
                    sections[sections.count - 1].lines = sections[sections.count - 1]
                        .lines.lowerBound..<index + 1
                }
                if isCarried {
                    sections[sections.count - 1].carried.insert(index)
                    continue
                }
            }
            guard isOpen else { continue }
            value = OpenValue(at: index, in: lines) { stops[$0] || starts[$0]?.isReadable == true }
        }
        return sections
    }

    /// The names a line at column 0 can start a section with although the reader finds none there.
    private static let sectionNames = (ConfigSchema.knownKeys(at: []) ?? [])
        .union(ConfigSchema.retiredKeys.keys.filter { !$0.contains(".") })

    private static func sectionStart(_ line: String) -> (name: String, isReadable: Bool)? {
        let text = stripInlineComment(line.trimmingCharacters(in: .whitespaces))
        guard isAtMargin(line), !text.isEmpty, !isListItem(text), !isAddress(text)
        else { return nil }
        let key = parseKeyValue(text)?.key
        let word = firstWord(of: text)
        if sectionNames.contains(word) { return (word, key == word) }
        return key.map { ($0, true) }
    }

    /// Whether the reader takes `line` as standing at the margin: only a space or a tab indents, so
    /// a line led by other white space starts a section of its own.
    static func isAtMargin(_ line: String) -> Bool { line.first != " " && line.first != "\t" }

    /// The first word of a trimmed line, without its quotes, up to a colon or a space.
    static func firstWord(of text: String) -> String {
        let quotes = CharacterSet(charactersIn: "\"'")
        return String(text.trimmingCharacters(in: quotes).prefix { $0 != ":" && !$0.isWhitespace })
            .trimmingCharacters(in: quotes)
    }

    /// Whether a trimmed line is a web address, which the reader takes for a key named `https`.
    static func isAddress(_ text: String) -> Bool {
        guard let colon = text.firstIndex(of: ":"), colon != text.startIndex else { return false }
        return text[colon...].hasPrefix("://") && text[..<colon].allSatisfy(\.isLetter)
    }

    /// `- item`, or a bare `-` whose item is the block on the lines under it.
    static func isListItem(_ text: String) -> Bool { text.hasPrefix("- ") || text == "-" }

    /// A value typed over several lines, which this reader does not support: a bracket or quote
    /// not closed on its line, or a key with nothing after it.
    struct OpenValue {
        /// The line that closes the bracket or quote; -1 when none is open, or none closes it
        /// before the next section.
        private(set) var end = -1
        /// A key with nothing after it: the next line is its value.
        private(set) var isMissing = false
        /// How far on the closing bracket or quote is looked for.
        private static let reach = 1_000

        init() {}

        init(at index: Int, in lines: [String], stopsAt stops: (Int) -> Bool) {
            var depth = 0
            var quote: Character?
            let text = stripInlineComment(lines[index].trimmingCharacters(in: .whitespaces))
            let item = isListItem(text) ? String(text.dropFirst(2)) : text
            let value = parseKeyValue(item)?.value ?? item
            isMissing = value.isEmpty
            if value.first == "[" || value.first == "{" {
                depth = Self.depth(value)
            } else if let first = value.first, first == "\"" || first == "'",
                      value.count == 1 || value.last != first {
                quote = first
            }
            guard depth > 0 || quote != nil else { return }
            for next in lines.indices[(index + 1)...].prefix(Self.reach) {
                if stops(next) { return }
                let text = stripInlineComment(lines[next].trimmingCharacters(in: .whitespaces))
                depth += quote == nil ? Self.depth(text) : 0
                if quote.map({ text.last == $0 }) ?? (depth <= 0) {
                    end = next
                    return
                }
            }
        }

        private static func depth(_ text: String) -> Int {
            text.reduce(0) { $0 + ("[{".contains($1) ? 1 : "]}".contains($1) ? -1 : 0) }
        }
    }

    /// The key a trimmed line (or a list item's text) sets; nil for a flow collection.
    static func blockKey(in text: String) -> String? {
        guard text.first != "{", text.first != "[" else { return nil }
        return parseKeyValue(stripInlineComment(text))?.key
    }

    /// Whether a trimmed line is a key with nothing after it but a comment.
    static func isOnlyKey(_ text: String) -> Bool {
        parseKeyValue(stripInlineComment(text))?.value.isEmpty == true
    }

    /// `text` without its `#` comments: a line that is only a comment is dropped, a trailing
    /// comment is cut with its indentation kept. A `#` inside quotes or not after a space stays.
    /// A quote opens only at the start of a scalar, as YAML defines it, so the apostrophe in
    /// `Don't stop # note` does not hide the comment. The reader's `stripInlineComment` uses the
    /// same scan; this is for a copy that leaves the Mac.
    static func removingComments(from text: String) -> String {
        text.components(separatedBy: "\n").compactMap { line -> String? in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { return nil }
            guard let start = commentStart(in: line) else { return line }
            var kept = line[..<start]
            while let last = kept.last, last == " " || last == "\t" { kept.removeLast() }
            return String(kept)
        }.joined(separator: "\n")
    }

    /// Where a `#` comment starts in one line: outside quotes, at the line's start or after
    /// whitespace. A quote opens only where a scalar can start (the line start, after `- `, after
    /// `: ` or a colon ending the line, and in a flow collection after `[`, `{` or `,`);
    /// `''` and `\"` inside a quoted scalar are escapes.
    static func commentStart(in line: String) -> String.Index? {
        var quote: Character?
        var scalarStart = true
        var flowDepth = 0
        var previous: Character?
        var skipNext = false
        for index in line.indices {
            let char = line[index]
            let following = line.index(after: index)
            let next = following < line.endIndex ? line[following] : nil
            defer { previous = char }
            if skipNext { skipNext = false; continue }
            if let open = quote {
                if open == "\"", char == "\\" { skipNext = true } else if char == open {
                    if open == "'", next == "'" { skipNext = true } else { quote = nil }
                }
                continue
            }
            if char == "#", previous == nil || previous?.isWhitespace == true { return index }
            if char.isWhitespace { continue }
            let atStart = scalarStart
            scalarStart = false
            if atStart, char == "'" || char == "\"" { quote = char; continue }
            if char == "[" || char == "{", atStart || flowDepth > 0 {
                flowDepth += 1
                scalarStart = true
            } else if char == "]" || char == "}", flowDepth > 0 {
                flowDepth -= 1
            }
            if char == "-", atStart, next == nil || next == " " {
                scalarStart = true
            } else if char == ":", next == nil || next == " " {
                scalarStart = true
            } else if flowDepth > 0, char == "," {
                scalarStart = true
            }
        }
        return nil
    }

    /// Text of a block wherever it stands: indented, a list item, or led by a tab.
    private static func isBlockText(_ line: String) -> Bool {
        !isAtMargin(line) || isListItem(line.trimmingCharacters(in: .whitespaces))
    }

    private static func emitTopLevel(key: String, value: YAMLValue) -> [String] {
        let key = emitKey(key)
        switch value {
        case .scalar(let scalar):
            return ["\(key): \(emitScalar(scalar))"]
        case .mapping(let mapping):
            if mapping.entries.isEmpty { return ["\(key): {}"] }
            return ["\(key):"] + emitMapping(mapping, indent: 2)
        case .sequence(let values):
            if values.isEmpty { return ["\(key): []"] }
            return ["\(key):"] + emitSequence(values, indent: 2)
        }
    }

    private static func emitMapping(_ mapping: YAMLMapping, indent: Int) -> [String] {
        let spaces = String(repeating: " ", count: indent)
        var lines: [String] = []
        for entry in mapping.entries {
            let key = emitKey(entry.key)
            switch entry.value {
            case .scalar(let scalar):
                lines.append("\(spaces)\(key): \(emitScalar(scalar))")
            case .mapping(let nested):
                if nested.entries.isEmpty {
                    lines.append("\(spaces)\(key): {}")
                } else {
                    lines.append("\(spaces)\(key):")
                    lines.append(contentsOf: emitMapping(nested, indent: indent + 2))
                }
            case .sequence(let values):
                if values.isEmpty {
                    lines.append("\(spaces)\(key): []")
                } else {
                    lines.append("\(spaces)\(key):")
                    lines.append(contentsOf: emitSequence(values, indent: indent + 2))
                }
            }
        }
        return lines
    }

    private static func emitSequence(_ values: [YAMLValue], indent: Int) -> [String] {
        let spaces = String(repeating: " ", count: indent)
        var lines: [String] = []
        for value in values {
            switch value {
            case .scalar(let scalar):
                lines.append("\(spaces)- \(emitScalar(scalar))")
            case .mapping(let mapping):
                guard let first = mapping.entries.first else {
                    lines.append("\(spaces)- {}")
                    continue
                }
                lines.append(contentsOf: emitSequenceMappingFirstLine(first, spaces: spaces, indent: indent))
                let rest = YAMLMapping(entries: Array(mapping.entries.dropFirst()))
                lines.append(contentsOf: emitMapping(rest, indent: indent + 2))
            case .sequence(let nested):
                if nested.isEmpty {
                    lines.append("\(spaces)- []")
                    continue
                }
                lines.append("\(spaces)-")
                lines.append(contentsOf: emitSequence(nested, indent: indent + 2))
            }
        }
        return lines
    }

    private static func emitSequenceMappingFirstLine(
        _ entry: YAMLEntry,
        spaces: String,
        indent: Int
    ) -> [String] {
        let key = emitKey(entry.key)
        switch entry.value {
        case .scalar(let scalar):
            return ["\(spaces)- \(key): \(emitScalar(scalar))"]
        case .mapping(let nested):
            // Two past the item's keys, which sit at indent + 2.
            if nested.entries.isEmpty { return ["\(spaces)- \(key): {}"] }
            return ["\(spaces)- \(key):"] + emitMapping(nested, indent: indent + 4)
        case .sequence(let values):
            if values.isEmpty { return ["\(spaces)- \(key): []"] }
            return ["\(spaces)- \(key):"] + emitSequence(values, indent: indent + 2)
        }
    }

    /// `key` as the block reader gets it back whole: as it is when its line splits at the key's
    /// end and starts no list item or flow collection, else single-quoted, which the reader's
    /// quote tracking steps over (a `: `, a ` #`, a quote or a backslash in the key). The reader
    /// keeps a quoted key's quotes as part of the key (only flow keys are unquoted), so a key it
    /// read in quotes is written as it is and a second save changes nothing.
    private static func emitKey(_ key: String) -> String {
        // `singleLine` leaves LF and CR, which a value escapes inside quotes but a key cannot.
        let key = String(String.UnicodeScalarView(singleLine(key).unicodeScalars.map {
            $0 == "\n" || $0 == "\r" ? " " : $0
        }))
        let probe = parseKeyValue(stripInlineComment(key + ": x"))
        let startsStructure = key.hasPrefix("- ") || key.first == "{" || key.first == "["
        if probe?.key == key, probe?.value == "x", !startsStructure { return key }
        // Doubles the quotes `parseKeyValue` counts.
        return "'" + key.map { $0 == "'" ? "''" : String($0) }.joined() + "'"
    }

    private static func emitScalar(_ scalar: YAMLScalar) -> String {
        switch scalar {
        case .int(let value): return "\(value)"
        case .bool(let value): return value ? "true" : "false"
        case .null: return "null"
        case .string(let value): return quotedIfNeeded(singleLine(value))
        }
    }

    /// The reader decodes no backslash escapes and splits lines on `CharacterSet.newlines`, so
    /// a value holding VT, FF, U+0085, U+2028 or U+2029 would become two lines on the next
    /// read; a space keeps it whole.
    private static func singleLine(_ value: String) -> String {
        let breaks: Set<Unicode.Scalar> = ["\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]
        guard value.unicodeScalars.contains(where: breaks.contains) else { return value }
        AppLogger.collect.warning("config.yaml: a value held a line separator, written as a space")
        return String(String.UnicodeScalarView(
            value.unicodeScalars.map { breaks.contains($0) ? " " : $0 }))
    }

    private static func quotedIfNeeded(_ value: String) -> String {
        let special = CharacterSet(charactersIn: ":#&*!|>'\"%")
        let needsQuote = value.isEmpty
            || value.rangeOfCharacter(from: special) != nil
            || value.first?.isWhitespace == true
            || value.last?.isWhitespace == true
            // Scalars, not Characters: "\r\n" is one Character equal to neither.
            || value.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" })
            || ["true", "false", "null", "~"].contains(value.lowercased())
            || Int(value) != nil
            // A string that LOOKS like flow/block syntax must stay quoted, or the
            // round-trip type-flips it (e.g. "[a, b]" re-parses as a sequence and
            // the whole config decode fails on the type mismatch).
            || value.hasPrefix("[") || value.hasPrefix("{") || value.hasPrefix("-")
        guard needsQuote else { return value }
        // Escape in order: backslash first, then other special chars.
        // \n and \r are always escaped so a value containing a literal newline
        // cannot break the YAML line structure even when wrapped in quotes.
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\", options: .literal)
            .replacingOccurrences(of: "\"", with: "\\\"", options: .literal)
            .replacingOccurrences(of: "\n", with: "\\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\\r", options: .literal)
        return "\"\(escaped)\""
    }

    fileprivate static func parseKeyValue(_ line: String) -> (key: String, value: String)? {
        var inSingle = false
        var inDouble = false
        var previous: Character?

        for index in line.indices {
            let char = line[index]
            if char == "'", !inDouble { inSingle.toggle() }
            if char == "\"", !inSingle, previous != "\\" { inDouble.toggle() }
            if char == ":", !inSingle, !inDouble {
                let key = line[..<index].trimmingCharacters(in: .whitespaces)
                let valueStart = line.index(after: index)
                let value = line[valueStart...].trimmingCharacters(in: .whitespaces)
                return key.isEmpty ? nil : (key, value)
            }
            previous = char
        }
        return nil
    }
}

/// `value` up to a `#` that starts a comment (outside quotes, at the start or after a
/// space), trimmed; `value` unchanged when it has no comment.
private func stripInlineComment(_ value: String) -> String {
    guard let start = YAMLCodec.commentStart(in: value) else { return value }
    return String(value[..<start]).trimmingCharacters(in: .whitespaces)
}

extension YAMLCodec.YAMLValue {
    var mapping: YAMLCodec.YAMLMapping? {
        if case .mapping(let value) = self { return value }
        return nil
    }

    var sequence: [YAMLCodec.YAMLValue]? {
        if case .sequence(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        guard case .scalar(let scalar) = self else { return nil }
        switch scalar {
        case .string(let value): return value
        case .int(let value): return "\(value)"
        case .bool(let value): return value ? "true" : "false"
        case .null: return ""
        }
    }

    var intValue: Int? {
        guard case .scalar(let scalar) = self else { return nil }
        switch scalar {
        case .int(let value): return value
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        guard case .scalar(let scalar) = self else { return nil }
        switch scalar {
        case .bool(let value): return value
        case .string(let value):
            if value.lowercased() == "true" { return true }
            if value.lowercased() == "false" { return false }
            return nil
        default:
            return nil
        }
    }
}

private struct Parser {
    private let lines: [String]
    private var index = 0
    /// Keys whose orphaned `- item` lines were re-attached during parsing.
    /// See `YAMLCodec.YAMLDocument.repairedKeys`.
    private(set) var repairedKeys: Set<String> = []
    /// See `YAMLCodec.YAMLDocument.parseNotes`; collected in the order found.
    private(set) var notes: [YAMLCodec.ParseNote] = []
    /// See `YAMLCodec.YAMLDocument.noteEnds`.
    private(set) var noteEnds: [Int: Int] = [:]
    /// The line of the key or item whose value is being read, for a duplicate key inside a
    /// flow mapping.
    private var valueLine = 0
    /// Collections the reader is inside of right now, against `YAMLCodec.maxNestingDepth`.
    private var depth = 0

    init(text: String) {
        var lines = text.components(separatedBy: .newlines)
        // `---` opening the file marks where the document starts; it is not content.
        let content = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        if let first = content.firstIndex(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
           content[first] == "---" || content[first].hasPrefix("--- #") {
            lines[first] = ""
        }
        self.lines = lines
        for (offset, line) in lines.enumerated() {
            let lead = line.prefix { $0 == " " || $0 == "\t" }
            let content = line.dropFirst(lead.count)
            guard lead.contains("\t"), !content.isEmpty, !content.hasPrefix("#") else { continue }
            note(offset + 1, .tab(spaces: indentation(of: line)))
        }
    }

    /// `through`: the last line the note covers, when it is a later one.
    private mutating func note(
        _ line: Int, _ kind: YAMLCodec.ParseNote.Kind, through: Int? = nil
    ) {
        notes.append(.init(line: line, kind: kind))
        if let through, through > line { noteEnds[line] = through }
    }

    mutating func parseBlock(indent: Int) -> YAMLCodec.YAMLValue {
        skipIgnorable()
        guard index < lines.count else { return .mapping(.init(entries: [])) }
        let line = lines[index]
        if indentation(of: line) == indent, YAMLCodec.isListItem(trimmedContent(line)) {
            return .sequence(parseSequence(indent: indent).items)
        }
        return .mapping(parseMapping(indent: indent))
    }

    /// `seedKeys` are keys already read for this mapping (a list item's first key, on its `- `
    /// line), so a repeat of one is noted.
    private mutating func parseMapping(
        indent: Int, seedKeys: [String: Int] = [:]
    ) -> YAMLCodec.YAMLMapping {
        depth += 1
        defer { depth -= 1 }
        if skipsTooDeepBlock(indent: indent) { return .init(entries: []) }
        var entries: [YAMLCodec.YAMLEntry] = []
        var keyLines = seedKeys
        // The column of the last key's nested block, where a stray list item belongs, and the
        // column of that block's keys (for a list, its last item's), where a stray key belongs.
        var childIndent: Int?
        var keyColumn: Int?

        while index < lines.count {
            skipIgnorable()
            guard index < lines.count else { break }

            let line = lines[index]
            let currentIndent = indentation(of: line)
            let trimmed = trimmedContent(line)
            if currentIndent < indent { break }
            if YAMLCodec.isListItem(trimmed) {
                attachOrphanItems(
                    at: currentIndent, mappingIndent: indent, childIndent: childIndent,
                    entries: &entries)
                continue
            }
            guard currentIndent == indent else {
                let expected = Self.expectedColumn(
                    found: currentIndent, keyColumn: keyColumn, childIndent: childIndent,
                    mappingIndent: indent)
                note(index + 1, .indentation(found: currentIndent, expected: expected))
                index += 1
                continue
            }
            guard let parsed = YAMLCodec.parseKeyValue(stripInlineComment(trimmed)) else {
                note(index + 1, stripInlineComment(trimmed) == "---" ? .secondDocument : .noKey)
                index += 1
                continue
            }

            let keyLine = index + 1
            index += 1
            valueLine = keyLine
            let value: YAMLCodec.YAMLValue
            if parsed.value.isEmpty {
                // Compact block-sequence syntax, where list items share the parent key's
                // indent, is valid YAML (PyYAML / ruamel accept it):
                //   security_agents:
                //   - name: foo
                (value, childIndent, keyColumn) = parseNestedValue(
                    below: indent, listAtSameColumn: true)
            } else {
                value = parseScalar(parsed.value)
                (childIndent, keyColumn) = (nil, nil)
                skipBlockScalar(parsed.value, key: parsed.key, line: keyLine, indent: indent)
            }
            if let earlier = keyLines[parsed.key] {
                note(earlier, .duplicateKey(parsed.key, readLine: keyLine))
            }
            keyLines[parsed.key] = keyLine
            entries.append(.init(key: parsed.key, value: value))
        }

        return .init(entries: entries)
    }

    /// Sequence items no key took. Well-formed documents never reach here (a list under a bare
    /// `key:` is consumed by `parseNestedValue`), so this is a mis-indented item or the corrupt
    /// `key: []` + orphaned `- item` pattern from pre-fix GUI builds. Repair by attaching the
    /// items to the previous key when it holds an empty/null value; otherwise drop them. Either
    /// way parsing goes on, so the keys after the orphans are not silently lost.
    private mutating func attachOrphanItems(
        at currentIndent: Int, mappingIndent: Int, childIndent: Int?,
        entries: inout [YAMLCodec.YAMLEntry]
    ) {
        let orphanLine = index + 1
        let orphans = parseSequence(indent: currentIndent).items
        if let last = entries.indices.last,
           entries[last].value == .sequence([]) || entries[last].value == .scalar(.null) {
            entries[last].value = .sequence(orphans)
            repairedKeys.insert(entries[last].key)
        } else if currentIndent > mappingIndent, let childIndent, childIndent != currentIndent {
            note(
                orphanLine, .indentation(found: currentIndent, expected: childIndent),
                through: index)
        } else {
            note(orphanLine, .orphanItems, through: index)
        }
    }

    /// The column a mis-indented line should have been at: the last nested block's key column,
    /// else the block's own, whichever differs from where the line sits, else the mapping's.
    private static func expectedColumn(
        found: Int, keyColumn: Int?, childIndent: Int?, mappingIndent: Int
    ) -> Int {
        [keyColumn, childIndent].compactMap { $0 }.first { $0 != found } ?? mappingIndent
    }

    /// A `|` or `>` value is not supported. It keeps reading as the indicator, as before; the
    /// lines under it, which would each be skipped, are skipped here under one note.
    private mutating func skipBlockScalar(_ value: String, key: String, line: Int, indent: Int) {
        guard let first = value.first, first == "|" || first == ">", value.count <= 3,
              value.dropFirst().allSatisfy({ "+-123456789".contains($0) }) else { return }
        while index < lines.count,
              trimmedContent(lines[index]).isEmpty || indentation(of: lines[index]) > indent {
            index += 1
        }
        note(line, .blockScalar(key: key, indicator: value), through: index)
    }

    /// The value of a `key:` with nothing after the colon: the block on the following lines, at
    /// whatever column its first line sits, with that column and the column of its keys (for a
    /// list, its last item's keys). Null when nothing deeper follows (an empty mapping would
    /// later fail to decode as `[Element]` or `Optional<Element>`).
    private mutating func parseNestedValue(
        below column: Int, listAtSameColumn: Bool
    ) -> (value: YAMLCodec.YAMLValue, column: Int?, keyColumn: Int?) {
        guard let next = lines[index...].first(where: {
            let trimmed = trimmedContent($0)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }) else { return (.scalar(.null), nil, nil) }
        let child = indentation(of: next)
        let isList = YAMLCodec.isListItem(trimmedContent(next))
        guard child > column || (isList && listAtSameColumn && child == column) else {
            return (.scalar(.null), nil, nil)
        }
        guard isList else { return (.mapping(parseMapping(indent: child)), child, child) }
        let list = parseSequence(indent: child)
        return (.sequence(list.items), child, list.keyColumn)
    }

    /// The items, and the column of the last item's keys when it is a mapping.
    private mutating func parseSequence(
        indent: Int
    ) -> (items: [YAMLCodec.YAMLValue], keyColumn: Int?) {
        depth += 1
        defer { depth -= 1 }
        if skipsTooDeepBlock(indent: indent) { return ([], nil) }
        var values: [YAMLCodec.YAMLValue] = []
        var keyColumn: Int?

        while index < lines.count {
            skipIgnorable()
            guard index < lines.count else { break }

            let line = lines[index]
            let currentIndent = indentation(of: line)
            let trimmed = trimmedContent(line)
            if currentIndent < indent { break }
            guard currentIndent == indent, YAMLCodec.isListItem(trimmed) else { break }

            let afterDash = trimmed.dropFirst()
            let rest = afterDash.trimmingCharacters(in: .whitespaces)
            // The column the item's text starts at: `-   name:` puts its keys 4 past the dash.
            let itemIndent = indent + 1 + afterDash.prefix { $0 == " " }.count
            let itemLine = index + 1
            index += 1
            valueLine = itemLine

            if rest.isEmpty {
                let nested = parseNestedValue(below: indent, listAtSameColumn: false)
                values.append(nested.value)
                keyColumn = nested.keyColumn
            } else if rest.hasPrefix("{") || rest.hasPrefix("[") {
                // Flow-style item (`- {label: …}`). Must run before
                // parseKeyValue, which would otherwise split on the first
                // colon inside the braces and fabricate a `{label` key.
                values.append(parseScalar(rest))
                keyColumn = nil
            } else if let parsed = YAMLCodec.parseKeyValue(stripInlineComment(rest)) {
                let first: YAMLCodec.YAMLValue
                if parsed.value.isEmpty {
                    first = parseNestedValue(below: itemIndent, listAtSameColumn: true).value
                } else {
                    first = parseScalar(parsed.value)
                    skipBlockScalar(
                        parsed.value, key: parsed.key, line: itemLine, indent: itemIndent)
                }
                var entries = [YAMLCodec.YAMLEntry(key: parsed.key, value: first)]
                let continuation = parseMapping(
                    indent: itemIndent, seedKeys: [parsed.key: itemLine])
                entries.append(contentsOf: continuation.entries)
                values.append(.mapping(.init(entries: entries)))
                keyColumn = itemIndent
            } else {
                values.append(parseScalar(rest))
                keyColumn = nil
            }
        }

        return (values, keyColumn)
    }

    /// Past `maxNestingDepth` the block at `indent` is skipped under one note instead of read:
    /// each level is a stack frame, and a file another Mac wrote can nest as deep as it likes.
    private mutating func skipsTooDeepBlock(indent: Int) -> Bool {
        guard depth > YAMLCodec.maxNestingDepth else { return false }
        skipIgnorable()
        let first = index + 1
        while index < lines.count {
            let trimmed = trimmedContent(lines[index])
            if !trimmed.isEmpty, !trimmed.hasPrefix("#"), indentation(of: lines[index]) < indent {
                break
            }
            index += 1
        }
        note(first, .nestingTooDeep, through: index)
        return true
    }

    private mutating func skipIgnorable() {
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
            } else {
                break
            }
        }
    }

    private mutating func parseScalar(_ raw: String) -> YAMLCodec.YAMLValue {
        depth += 1
        defer { depth -= 1 }
        let value = stripInlineComment(raw).trimmingCharacters(in: .whitespaces)
        if value == "[]" { return .sequence([]) }
        if value == "{}" { return .mapping(.init(entries: [])) }
        // Each bracket past this depth would recurse once more, so the rest stays text, with
        // one note per line.
        if depth > YAMLCodec.maxNestingDepth, value.first == "[" || value.first == "{" {
            let tooDeep = YAMLCodec.ParseNote(line: valueLine, kind: .nestingTooDeep)
            if notes.last != tooDeep { notes.append(tooDeep) }
            return .scalar(.string(value))
        }
        // Flow-style collections — `{label: "Pass", min_failures: 0}` /
        // `[a, b]`. config.example.yaml's compliance bands ship in this form,
        // so the block-only parser turned every seeded workspace's config
        // unparseable ("config.yaml could not be parsed", #181 field report).
        // Malformed flow text falls through to a plain string scalar.
        if value.hasPrefix("{"), value.hasSuffix("}"), value.count >= 2,
           let mapping = parseFlowMapping(value) {
            return mapping
        }
        if value.hasPrefix("["), value.hasSuffix("]"), value.count >= 2,
           let sequence = parseFlowSequence(value) {
            return sequence
        }
        if value.first == "[" || value.first == "{",
           value.filter({ "[{".contains($0) }).count > value.filter({ "]}".contains($0) }).count {
            note(valueLine, .unclosedFlow)
        }
        if value == "null" || value == "~" { return .scalar(.null) }
        if value.lowercased() == "true" { return .scalar(.bool(true)) }
        if value.lowercased() == "false" { return .scalar(.bool(false)) }
        if let int = Int(value) { return .scalar(.int(int)) }
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            return .scalar(.string(unescapeDoubleQuoted(String(value.dropFirst().dropLast()))))
        }
        if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            return .scalar(.string(unescapeSingleQuoted(String(value.dropFirst().dropLast()))))
        }
        return .scalar(.string(value))
    }

    /// Parse `{key: value, key: value}`. Returns nil when any part is not a
    /// `key: value` pair, so almost-flow text degrades to a string scalar
    /// instead of silently dropping content.
    private mutating func parseFlowMapping(_ value: String) -> YAMLCodec.YAMLValue? {
        let inner = String(value.dropFirst().dropLast())
        var entries: [YAMLCodec.YAMLEntry] = []
        var seen = Set<String>()
        // Notes for a mapping that degrades to a string are taken back with it.
        let notesBefore = notes.count
        for part in splitFlowParts(inner) {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard let parsed = YAMLCodec.parseKeyValue(trimmed), !parsed.value.isEmpty else {
                notes.removeSubrange(notesBefore...)
                return nil
            }
            let key = unquoteFlowKey(parsed.key)
            if !seen.insert(key).inserted {
                note(valueLine, .duplicateKey(key, readLine: valueLine))
            }
            entries.append(.init(key: key, value: parseScalar(parsed.value)))
        }
        return .mapping(.init(entries: entries))
    }

    /// Parse `[a, b, {k: v}]`. Elements recurse through `parseScalar`, so
    /// nested flow collections work.
    private mutating func parseFlowSequence(_ value: String) -> YAMLCodec.YAMLValue? {
        let inner = String(value.dropFirst().dropLast())
        var values: [YAMLCodec.YAMLValue] = []
        for part in splitFlowParts(inner) {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            values.append(parseScalar(trimmed))
        }
        return .sequence(values)
    }

    /// Split flow-collection content on top-level commas — commas inside
    /// quotes or nested `{}` / `[]` do not split.
    private func splitFlowParts(_ inner: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var inSingle = false
        var inDouble = false
        var previous: Character?
        for char in inner {
            if char == "'", !inDouble { inSingle.toggle() }
            if char == "\"", !inSingle, previous != "\\" { inDouble.toggle() }
            if !inSingle, !inDouble {
                switch char {
                case "{", "[": depth += 1
                case "}", "]": depth -= 1
                case "," where depth == 0:
                    parts.append(current)
                    current = ""
                    previous = char
                    continue
                default: break
                }
            }
            current.append(char)
            previous = char
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append(current)
        }
        return parts
    }

    private func unquoteFlowKey(_ key: String) -> String {
        if key.hasPrefix("\""), key.hasSuffix("\""), key.count >= 2 {
            return unescapeDoubleQuoted(String(key.dropFirst().dropLast()))
        }
        if key.hasPrefix("'"), key.hasSuffix("'"), key.count >= 2 {
            return unescapeSingleQuoted(String(key.dropFirst().dropLast()))
        }
        return key
    }

    /// Inside single quotes, `''` is one `'`.
    private func unescapeSingleQuoted(_ value: String) -> String {
        value.replacingOccurrences(of: "''", with: "'")
    }

    private func unescapeDoubleQuoted(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\\"", with: "\"", options: .literal)
            .replacingOccurrences(of: "\\\\", with: "\\", options: .literal)
    }

    private func trimmedContent(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespaces)
    }

    private func indentation(of line: String) -> Int {
        line.prefix { $0 == " " }.count
    }
}
