import Foundation

/// A block of config.yaml that holds a value the Config screen edits and the app could not read is
/// held: a save leaves its lines as typed, since the screen shows a default or a piece of that
/// value. A confirmed Replace (`save(replacing:)`) writes the one block it names.
extension ConfigService {
    /// The blocks the Config screen writes, in the order it reports them.
    static let screenBlocks = [
        "custom_eas", "security_agents", "thresholds", "compliance", "platform", "output",
        "jamf_cli", "branding", "devices"
    ]

    /// The blocks other screens write. The Config screen has no values of its own for them, so
    /// its way out of a hold there keeps what the app read (`keepReadable`).
    static let keepBlocks = [
        "ai", "backup", "charts", "display", "html", "notify", "profiles", "protect",
        "school_cli", "security_policy"
    ]

    private static let listBlocks: Set<String> = ["security_agents", "custom_eas"]

    /// How the screen reads a key, so what it cannot read there.
    private enum Field {
        case text, flag
        /// Any single value: text that is not a number stays as typed (`setWholeNumbers`).
        case number
        /// A whole number. Other text would be dropped by a save (`optionalInt`).
        case wholeNumber
        case list
        /// One word or a list of words, read together.
        case words
        /// A list of settings.
        case mappings
        /// A switch that takes yes, on and 1 too (`WorkspacePaths.optIn`).
        case optIn
        case attributeType
    }

    private typealias NamedField = (key: String, field: Field)

    private static let blockFields: [String: [NamedField]] = [
        "thresholds": [
            ("stale_device_days", .number), ("checkin_overdue_days", .number),
            ("warning_disk_percent", .number), ("critical_disk_percent", .number),
            ("cert_warning_days", .number), ("profile_error_warning", .number),
            ("deployment_failure_warning_percent", .number),
            ("deployment_failure_critical_percent", .number),
            ("stale_basis", .words), ("contact_gap_days", .number)
        ],
        "compliance": [
            ("enabled", .flag), ("baseline_label", .text), ("failures_count_column", .text),
            ("failures_list_column", .text), ("framework", .text), ("baselines", .mappings)
        ],
        "platform": [("compliance_benchmarks", .list)],
        "output": [
            ("output_dir", .text), ("archive_dir", .text), ("file_prefix", .text),
            ("timestamp_outputs", .flag), ("archive_enabled", .flag),
            ("keep_latest_runs", .number), ("latest_copy", .flag), ("csv_folder", .flag),
            ("timestamp_authority", .text), ("allow_absolute_paths", .optIn)
        ],
        "jamf_cli": [
            ("use_cached_data", .flag), ("require_manifest", .flag), ("collect_skip", .list),
            ("collect_opt_in", .list), ("data_dir", .text), ("profile", .text),
            ("max_cache_age_hours", .number), ("keep_account_names", .flag),
            ("run_budget_minutes", .number), ("scan_budget_minutes", .number)
        ],
        "branding": [("org_name", .text), ("logo_path", .text), ("accent_color", .text)],
        "devices": [("exclude_unmanaged", .flag)]
    ]

    /// The keys an Extension Attribute of each type uses besides its name, column and type; a save
    /// removes the others.
    private static let attributeFields: [String: [NamedField]] = [
        "boolean": [("true_value", .text)],
        "percentage": [("warning_threshold", .wholeNumber), ("critical_threshold", .wholeNumber)],
        "version": [("current_versions", .list)],
        "text": [],
        "date": [("warning_days", .wholeNumber)]
    ]

    private static func entryFields(
        _ block: String, _ entry: YAMLCodec.YAMLMapping?
    ) -> [NamedField] {
        guard block == "custom_eas" else {
            return [("name", .text), ("column", .text), ("connected_value", .text)]
        }
        let type = entry?.value(for: "type")?.stringValue ?? ""
        return [("name", .text), ("column", .text), ("type", .attributeType)]
            + (attributeFields[type] ?? [])
    }

    /// Where an unread value sits in its block; no part set means the whole block.
    private struct UnreadPath: Hashable {
        var entry: Int?
        var key: String?
        var item: Int?

        /// `custom_eas[1].type`. A key the app does not know is text from the file.
        func text(in block: String) -> String {
            block + (entry.map { "[\($0)]" } ?? "")
                + (key.map { "." + ConfigSchema.displayText($0) } ?? "")
                + (item.map { "[\($0)]" } ?? "")
        }
    }

    /// What the app did not read of one block.
    private struct Unread {
        /// Named, each with the line it stands on.
        var paths: [UnreadPath: Int] = [:]
        /// Not read whole, so shown as their defaults, with their keys as the reader took them.
        var cleared: Set<UnreadPath> = []
        /// Lines no key names, counted from 1.
        var runs: [(lines: ClosedRange<Int>, from: String?)] = []

        var isEmpty: Bool { paths.isEmpty && runs.isEmpty }
        static let whole = Unread(paths: [UnreadPath(): 1])
        var isWhole: Bool { paths[UnreadPath()] != nil }

        mutating func add(line: Int, from: String? = nil, joining: Bool = false) {
            if let last = runs.last, joining || last.lines.upperBound + 1 == line {
                runs[runs.count - 1].lines =
                    last.lines.lowerBound...max(line, last.lines.upperBound)
            } else {
                runs.append((line...line, from))
            }
        }
    }

    // MARK: What is held

    static func heldBlocks(in document: YAMLCodec.YAMLDocument) -> [ConfigHeldBlock] {
        heldBlocks(screenBlocks, in: document)
    }

    /// Each of `blocks` that holds a line or a value the app did not read.
    static func heldBlocks(
        _ blocks: [String], in document: YAMLCodec.YAMLDocument
    ) -> [ConfigHeldBlock] {
        unread(blocks, in: document).map { block, unread in
            let known = ConfigSchema.knownKeys(at: [block]) ?? []
            func text(_ lines: ClosedRange<Int>, from: String? = nil) -> String {
                if lines.count == 1 { return L("line \(lines.lowerBound)") }
                guard let from else {
                    return L("lines \(lines.lowerBound) to \(lines.upperBound)")
                }
                return L("lines \(lines.lowerBound) to \(lines.upperBound), from \"\(from)\"")
            }
            let paths = inFieldOrder(block, unread.paths)
            return ConfigHeldBlock(
                block: block,
                keys: paths.map { $0.text(in: block) }
                    + unread.runs.map { text($0.lines, from: $0.from) },
                logKeys: Localization.english {
                    paths.map { path in
                        path.key.map(known.contains) ?? true
                            ? path.text(in: block)
                            : text((unread.paths[path] ?? 1)...(unread.paths[path] ?? 1))
                    } + unread.runs.map { text($0.lines) }
                })
        }
    }

    /// `block` when a scoped writer may not rewrite it: it is held, or it holds a value that the
    /// app's own reading of the block refuses, or takes as off or as a default.
    static func heldForWriting(
        _ block: String, in document: YAMLCodec.YAMLDocument
    ) -> ConfigHeldBlock? {
        var held = heldBlocks([block], in: document).first
            ?? ConfigHeldBlock(block: block, keys: [])
        guard !held.isWhole, let value = document.root.mapping?.value(for: block),
              value != .scalar(.null) else { return held.keys.isEmpty ? nil : held }
        for path in misread(of: block, value).paths where !held.keys.contains(path) {
            held.keys.append(path)
            // A deeper part of the path can be a name the file's author chose.
            let key = path.components(separatedBy: CharacterSet(charactersIn: ".[")).prefix(2)
                .joined(separator: ".")
            if !held.logKeys.contains(key) { held.logKeys.append(key) }
        }
        return held.keys.isEmpty ? nil : held
    }

    /// The `keepBlocks` that are held, for the Config screen to offer a way out of.
    static func heldSections(in document: YAMLCodec.YAMLDocument) -> [ConfigHeldBlock] {
        let sections = YAMLCodec.sections(
            in: document.originalText.components(separatedBy: .newlines))
        return keepBlocks.compactMap { block in
            guard var held = heldForWriting(block, in: document) else { return nil }
            held.readsNothing = readValue(of: block, in: document) == nil
            if let lines = section(block, of: sections)?.lines {
                held.hasComment = YAMLCodec.hasComment(
                    document, onLines: [(lines.lowerBound + 1)...max(lines.upperBound, 1)])
            }
            return held
        }
    }

    /// `block` without what `heldForWriting` names; nil when that leaves no setting.
    static func readValue(
        of block: String, in document: YAMLCodec.YAMLDocument
    ) -> YAMLCodec.YAMLValue? {
        guard var value = document.root.mapping?.value(for: block) else { return nil }
        if let unread = unread([block], in: document).first?.unread {
            guard !unread.isWhole else { return nil }
            value = readable(value, without: unread.cleared)
        }
        guard let kept = misread(of: block, value).kept, kept != .scalar(.null),
              kept.mapping?.entries.isEmpty != true else { return nil }
        return kept
    }

    /// Each value of `block` that the app refuses or misreads, and the block without them. The
    /// two come from one pass, so what a confirmation names is what goes. The loader names one
    /// value at a time, so the block is read again after each.
    private static func misread(
        of block: String, _ value: YAMLCodec.YAMLValue
    ) -> (paths: [String], kept: YAMLCodec.YAMLValue?) {
        // These come at once, numbered as typed, so the last goes first.
        var paths = block == "security_policy"
            ? SecurityPolicyConfigLoader.unreadPaths(in: value) : []
        var kept = paths.reversed().reduce(value) { value, path in
            let keys = path.components(separatedBy: ".").dropFirst()
            return removing(keys, from: value) ?? value
        }
        while let path = misreadValues(of: block, kept).first {
            // An entry of a list goes with its list, and an absent key with what lacks it.
            var keys = path.components(separatedBy: ".").dropFirst()
                .map { String($0.prefix { $0 != "[" }) }
            while !keys.isEmpty {
                if let smaller = removing(keys[...], from: kept) { kept = smaller; break }
                keys.removeLast()
            }
            paths.append(([block] + keys).joined(separator: "."))
            if keys.isEmpty { return (paths, nil) }
        }
        return (paths, kept)
    }

    /// `value` without the setting at `keys`, the last of which can name a list's entry
    /// (`score_factors[2]`); nil when it holds none there.
    private static func removing(
        _ keys: ArraySlice<String>, from value: YAMLCodec.YAMLValue
    ) -> YAMLCodec.YAMLValue? {
        guard let key = keys.first, var mapping = value.mapping else { return nil }
        if key.hasSuffix("]") {
            let parts = key.dropLast().components(separatedBy: "[")
            guard parts.count == 2, let index = Int(parts[1]),
                  var items = mapping.value(for: parts[0])?.sequence,
                  items.indices.contains(index) else { return nil }
            if keys.count == 1 {
                items.remove(at: index)
            } else {
                guard let smaller = removing(keys.dropFirst(), from: items[index])
                else { return nil }
                items[index] = smaller
            }
            mapping.set(parts[0], value: .sequence(items))
            return .mapping(mapping)
        }
        guard let inner = mapping.value(for: key) else { return nil }
        if keys.count == 1 {
            mapping.entries.removeAll { $0.key == key }
        } else {
            guard let smaller = removing(keys.dropFirst(), from: inner) else { return nil }
            mapping.set(key, value: smaller)
        }
        return .mapping(mapping)
    }

    /// The first keys of `block` the app refuses or reads as something else.
    private static func misreadValues(
        of block: String, _ value: YAMLCodec.YAMLValue
    ) -> [String] {
        var alone = YAMLCodec.emptyDocument()
        alone.root = .mapping(.init(entries: [.init(key: block, value: value)]))
        var paths: [String] = []
        do {
            let text = try YAMLCodec.encode(alone, replacingTopLevelKeys: [block])
            let root = try ConfigLoader.rawMapping(fromYAML: text)
            paths = (ConfigDoctorService.fileReadBooleanRows(root)
                + ConfigDoctorService.displayValueRows(root)
                + ConfigDoctorService.chartStyleValueRows(root))
                .filter { $0.severity == .warn }.map(\.title)
            paths += typedWords.filter { word in
                guard word.path[0] == block,
                      let typed = ConfigLoader.rawValue(at: word.path, in: root),
                      !(typed is NSNull) else { return false }
                return !((typed as? String).map(word.isRead) ?? false)
            }.map { $0.path.joined(separator: ".") }
            _ = try ConfigLoader.loadFromString(text)
        } catch {
            let detail = ConfigLoader.displayDetail(of: error) ?? block
            paths.append(detail.components(separatedBy: ": ")[0])
        }
        return paths
    }

    /// The settings that take one of a few words and read any other text as their default.
    private static let typedWords: [(path: [String], isRead: @Sendable (String) -> Bool)] = [
        (["notify", "provider"], { NotifyConfig.Provider(rawValue: $0.lowercased()) != nil }),
        (["notify", "detail"], { NotifyConfig.Detail(rawValue: $0.lowercased()) != nil }),
        // The two tiers the app once wrote read as on-device, and a save drops them.
        (["ai", "tier"], {
            AIConfig.Tier(rawValue: $0.lowercased()) != nil
                || ["pcc", "external"].contains($0.lowercased())
        }),
        (["ai", "reasoning_level"], {
            AIConfig.ReasoningLevel(rawValue: $0.lowercased()) != nil
        })
    ]

    /// Whether an unread line outside `block` starts with its name, as an indented `block:` does.
    static func hasMisplacedLine(for block: String, in document: YAMLCodec.YAMLDocument) -> Bool {
        let lines = document.originalText.components(separatedBy: .newlines)
        return document.parseNotes.contains { note in
            note.holdsItsBlock && lines.indices.contains(note.line - 1) && YAMLCodec.firstWord(
                of: lines[note.line - 1].trimmingCharacters(in: .whitespaces)) == block
        }
    }

    /// Whether any copy of `block` has a line the reader did not read, whatever its value is.
    static func hasUnreadLine(_ block: String, in document: YAMLCodec.YAMLDocument) -> Bool {
        let lines = document.originalText.components(separatedBy: .newlines)
        let noted = Set(document.parseNotes.filter(\.holdsItsBlock).map(\.line))
        return YAMLCodec.topLevelBlockRanges(of: block, in: lines).contains { range in
            range.contains { index in
                let content = lines[index].trimmingCharacters(in: .whitespaces)
                let isStray = index > range.lowerBound && YAMLCodec.isAtMargin(lines[index])
                    && !content.isEmpty && !content.hasPrefix("#")
                    && !YAMLCodec.isListItem(content)
                return noted.contains(index + 1) || isStray || YAMLCodec.isAddress(content)
            }
        }
    }

    /// The root without the values the screen could not read, which then read as their defaults.
    static func readableRoot(of document: YAMLCodec.YAMLDocument) -> YAMLCodec.YAMLMapping {
        var root = document.root.mapping ?? .init(entries: [])
        for (block, unread) in unread(screenBlocks, in: document) {
            guard let value = root.value(for: block), !unread.isWhole else {
                root.entries.removeAll { $0.key == block }
                continue
            }
            root.set(block, value: readable(value, without: unread.cleared))
        }
        return root
    }

    private static func readable(
        _ value: YAMLCodec.YAMLValue, without cleared: Set<UnreadPath>
    ) -> YAMLCodec.YAMLValue {
        func dropping(_ mapping: YAMLCodec.YAMLMapping, entry: Int?) -> YAMLCodec.YAMLValue {
            var kept = mapping
            kept.entries.removeAll { cleared.contains(UnreadPath(entry: entry, key: $0.key)) }
            // An item that was not read goes, and the rest of its list stays.
            for key in Set(cleared.filter { $0.entry == entry && $0.item != nil }.map(\.key)) {
                guard let key, let items = kept.value(for: key)?.sequence else { continue }
                kept.set(key, value: .sequence(items.enumerated().filter {
                    !cleared.contains(UnreadPath(entry: entry, key: key, item: $0.offset))
                }.map(\.element)))
            }
            return .mapping(kept)
        }
        switch value {
        case .mapping(let mapping): return dropping(mapping, entry: nil)
        case .sequence(let entries):
            return .sequence(entries.enumerated().map { offset, entry in
                entry.mapping.map { dropping($0, entry: offset) } ?? entry
            })
        case .scalar: return value
        }
    }

    /// `document` with `block`'s lines, and the unread ones among them, cut down to `block: null`
    /// and its value to `kept`, what was read, so nothing misread is written back.
    static func cleared(
        _ block: String, to kept: YAMLCodec.YAMLValue?, in document: YAMLCodec.YAMLDocument
    ) throws -> YAMLCodec.YAMLDocument {
        var lines = document.originalText.components(separatedBy: .newlines)
        guard let section = section(block, of: YAMLCodec.sections(in: lines)) else {
            return document
        }
        lines.replaceSubrange(section.lines, with: ["\(block): null"])
        var cleared = try YAMLCodec.decode(lines.joined(separator: "\n"))
        var root = cleared.root.mapping ?? .init(entries: [])
        root.entries.removeAll { $0.key == block }
        if let kept, kept != .scalar(.null), kept.mapping?.entries.isEmpty != true {
            root.set(block, value: kept)
        }
        cleared.root = .mapping(root)
        return cleared
    }

    /// The copy of `block` that counts: the last one the reader finds by its name, else the last
    /// typed without its colon or in quotes.
    private static func section(
        _ block: String, of sections: [YAMLCodec.Section]
    ) -> YAMLCodec.Section? {
        let copies = sections.filter { $0.name == block }
        return copies.last(where: \.isReadable) ?? copies.last
    }

    private static func unread(
        _ blocks: [String], in document: YAMLCodec.YAMLDocument
    ) -> [(block: String, unread: Unread)] {
        guard let root = document.root.mapping else { return [] }
        let lines = document.originalText.components(separatedBy: .newlines)
        let sections = YAMLCodec.sections(in: lines)
        let notes = Dictionary(grouping: document.parseNotes, by: \.line)
        return blocks.compactMap { block in
            guard let section = section(block, of: sections) else { return nil }
            guard section.isReadable, let value = root.value(for: block) else {
                return (block, .whole)
            }
            let isList = listBlocks.contains(block)
            let wanted = isList ? value.sequence != nil : value.mapping != nil
            let header = notes[section.lines.lowerBound + 1] ?? []
            guard wanted || value == .scalar(.null),
                  !header.contains(where: \.holdsItsBlock) else { return (block, .whole) }
            var scan = UnreadLineScan(
                isList: isList, known: ConfigSchema.knownKeys(at: [block]) ?? [], notes: notes,
                ends: document.noteEnds)
            var unread = scan.unread(in: section, lines: lines)
            for path in unreadValues(block, value) {
                unread.paths[path] = unread.paths[path] ?? section.lines.lowerBound + 1
                unread.cleared.insert(path)
            }
            return unread.isEmpty ? nil : (block, unread)
        }
    }

    /// The values of `block` that are not what their key takes.
    private static func unreadValues(
        _ block: String, _ value: YAMLCodec.YAMLValue
    ) -> [UnreadPath] {
        if let mapping = value.mapping {
            return unreadValues(in: mapping, fields: blockFields[block] ?? [], entry: nil)
        }
        return (value.sequence ?? []).enumerated().flatMap { offset, entry -> [UnreadPath] in
            if entry == .scalar(.null) { return [] }
            guard let mapping = entry.mapping else { return [UnreadPath(entry: offset)] }
            return unreadValues(in: mapping, fields: entryFields(block, mapping), entry: offset)
        }
    }

    /// `paths` by entry, then as the screen lists the keys, then as typed.
    private static func inFieldOrder(
        _ block: String, _ paths: [UnreadPath: Int]
    ) -> [UnreadPath] {
        let names = listBlocks.contains(block)
            ? entryFields(block, nil).map(\.key) + attributeFields.values.flatMap { $0 }.map(\.key)
                .sorted()
            : (blockFields[block] ?? []).map(\.key)
        func rank(_ path: UnreadPath) -> [Int] {
            let place = path.key.map { names.firstIndex(of: $0) ?? names.count } ?? -1
            return [path.entry ?? -1, place, paths[path] ?? 0, path.item ?? -1]
        }
        return paths.keys.sorted {
            let (left, right) = (rank($0), rank($1))
            // Two keys the app does not know can stand on one line only in a flow mapping.
            return left == right ? ($0.key ?? "") < ($1.key ?? "")
                : left.lexicographicallyPrecedes(right)
        }
    }

    private static func unreadValues(
        in mapping: YAMLCodec.YAMLMapping, fields: [NamedField], entry: Int?
    ) -> [UnreadPath] {
        fields.flatMap { key, field -> [UnreadPath] in
            let path = UnreadPath(entry: entry, key: key)
            let value = mapping.value(for: key) ?? .scalar(.null)
            if case .list = field, let items = value.sequence {
                return items.indices.filter { items[$0].stringValue == nil }
                    .map { UnreadPath(entry: entry, key: key, item: $0) }
            }
            if case .attributeType = field {
                return value.stringValue.map { attributeFields[$0] != nil } == true ? [] : [path]
            }
            return reads(value, as: field) ? [] : [path]
        }
    }

    private static func reads(_ value: YAMLCodec.YAMLValue, as field: Field) -> Bool {
        if value == .scalar(.null) { return true }
        switch field {
        case .text, .number: return value.stringValue != nil
        case .flag: return value.boolValue != nil
        case .wholeNumber: return value.stringValue.map(isBlankOrWholeNumber) ?? false
        case .words: return value.stringValue != nil
            || value.sequence?.allSatisfy { $0.stringValue != nil } == true
        case .mappings: return value.sequence?.allSatisfy { $0.mapping != nil } == true
        case .optIn:
            return value.boolValue != nil
                || ["yes", "no", "on", "off", "1", "0"]
                    .contains(value.stringValue?.lowercased() ?? "")
        case .list, .attributeType: return false
        }
    }

    static func isBlankOrWholeNumber(_ text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty || Int(typed) != nil
    }

    /// One line: its text (a list entry's, after the dash), the column that starts at, and how
    /// the reader took it.
    private struct ScannedLine {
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
    private struct LineOwner {
        let key: String
        let column: Int
        let isEmpty: Bool
        var child: Int?
    }

    /// Walks a block's lines as typed and sorts what the reader did not take from them: under
    /// the key a line names, under the key above whose value it was part of, or by its number.
    private struct UnreadLineScan {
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

private extension YAMLCodec.ParseNote {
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
