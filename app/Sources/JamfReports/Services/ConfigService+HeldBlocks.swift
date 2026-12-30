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
}
