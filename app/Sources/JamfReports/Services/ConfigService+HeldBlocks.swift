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
        let tabbed = tabLines(in: document)
        let found = Dictionary(uniqueKeysWithValues: unread(blocks, in: document))
        return blocks.compactMap { block in
            if let held = heldBlock(block, atTabLineOf: tabbed, in: document) { return held }
            guard let unread = found[block] else { return nil }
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
                },
                inUse: settingsInUse(block, paths.filter(unread.cleared.contains), in: document))
        }
    }

    /// A line led by a tab that carries the name of a section the app reads, counted from 1. The
    /// reader takes such a line for the section itself, wherever it stands, so which lines set the
    /// section is not what a person sees in the file.
    private struct TabLine {
        let name: String
        let number: Int
        /// The sections, as typed, it stands in.
        let around: Set<String>
    }

    private static func tabLines(in document: YAMLCodec.YAMLDocument) -> [TabLine] {
        let tabbed = document.parseNotes.filter { $0.kind == .tab(spaces: 0) }.map(\.line)
        guard !tabbed.isEmpty else { return [] }
        let names = ConfigSchema.knownKeys(at: []) ?? []
        let lines = document.originalText.components(separatedBy: .newlines)
        let sections = YAMLCodec.sections(in: lines)
        return tabbed.compactMap { line in
            guard let name = YAMLCodec.blockKey(
                in: lines[line - 1].trimmingCharacters(in: .whitespaces)), names.contains(name)
            else { return nil }
            return TabLine(
                name: name, number: line,
                around: Set(sections.filter { $0.lines.contains(line - 1) }.map(\.name)))
        }
    }

    /// `block` as held for a line of `tabbed`, whatever else in it was not read: the last of its
    /// own, which is the one the reader takes, or else one of another section that stands in it.
    private static func heldBlock(
        _ block: String, atTabLineOf tabbed: [TabLine], in document: YAMLCodec.YAMLDocument
    ) -> ConfigHeldBlock? {
        let own = tabbed.last { $0.name == block }
        guard let line = own ?? tabbed.last(where: { $0.around.contains(block) }) else {
            return nil
        }
        var held = ConfigHeldBlock(
            block: block, keys: [L("line \(line.number)")], logKeys: ["line \(line.number)"],
            tabLine: line.number, isOutsideSections: line.around.isEmpty, isBlocked: own == nil)
        guard own != nil else { return held }
        let value = document.root.mapping?.value(for: block)
        let known = ConfigSchema.knownKeys(at: [block]) ?? []
        // Without the line, those under it would set the section above. So the line stays when it
        // sets anything the app reads, and when the section typed below it does.
        held.losesOnlyTab = value?.mapping?.entries.contains { known.contains($0.key) }
            ?? (value?.sequence?.isEmpty == false)
            || YAMLCodec.sections(in: document.originalText.components(separatedBy: .newlines))
                .contains {
                    $0.isReadable && $0.name == block && $0.lines.lowerBound >= line.number
                }
        return held
    }

    /// Those of `paths`, which go with all they hold, whose list or mapping still has something in
    /// it that the app reads and no field of the Config screen shows.
    private static func settingsInUse(
        _ block: String, _ paths: [UnreadPath], in document: YAMLCodec.YAMLDocument
    ) -> [String] {
        let shown = ["platform.compliance_benchmarks", "thresholds.stale_basis"]
        let known = ConfigSchema.knownKeys(at: [block]) ?? []
        guard let value = document.root.mapping?.value(for: block) else { return [] }
        let wrongShape = Set(unreadValues(block, value))
        let names = paths.compactMap { path -> (key: String, text: String)? in
            guard path.entry == nil, path.item == nil, let key = path.key, known.contains(key),
                  !wrongShape.contains(path), !shown.contains(path.text(in: block)),
                  value.mapping?.value(for: key).map(holdsSomething) == true else { return nil }
            return (key, path.text(in: block))
        }
        guard !names.isEmpty, let read = misread(of: block, value).kept?.mapping else { return [] }
        return names.filter { read.value(for: $0.key).map(holdsSomething) == true }.map(\.text)
    }

    private static func holdsSomething(_ value: YAMLCodec.YAMLValue) -> Bool {
        value.mapping?.entries.isEmpty == false || value.sequence?.isEmpty == false
    }

    /// `heldBlocks` as the Config screen reports them, with what a copy of the file leaves out.
    static func reportedBlocks(in document: YAMLCodec.YAMLDocument) -> [ConfigHeldBlock] {
        noting(heldBlocks(in: document), in: document)
    }

    private static func noting(
        _ held: [ConfigHeldBlock], in document: YAMLCodec.YAMLDocument
    ) -> [ConfigHeldBlock] {
        guard !held.isEmpty else { return held }
        let copy = scrubbedForBackup(Data(document.originalText.utf8))
        let omitted = omittedKeys(in: String(data: copy, encoding: .utf8) ?? "")
        return held.map { held in
            var held = held
            held.backupOmitted = omitted
            return held
        }
    }

    /// `block` when a scoped writer may not rewrite it: it is held, or it holds a value that the
    /// app's own reading of the block refuses, or takes as off or as a default.
    static func heldForWriting(
        _ block: String, in document: YAMLCodec.YAMLDocument
    ) -> ConfigHeldBlock? {
        var held = heldBlocks([block], in: document).first
            ?? ConfigHeldBlock(block: block, keys: [])
        guard !held.isWhole, held.tabLine == nil,
              let value = document.root.mapping?.value(for: block),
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

    /// The held blocks the Config screen offers a Keep for: the `keepBlocks`, and any section held
    /// for its own line led by a tab, which a Replace would leave in the file.
    static func heldSections(in document: YAMLCodec.YAMLDocument) -> [ConfigHeldBlock] {
        let sections = YAMLCodec.sections(
            in: document.originalText.components(separatedBy: .newlines))
        let tabbed = Set(tabLines(in: document).map(\.name)).subtracting(keepBlocks).sorted()
        return noting(heldBlocks(tabbed, in: document) + keepBlocks.compactMap { block in
            guard var held = heldForWriting(block, in: document) else { return nil }
            guard held.tabLine == nil else { return held }
            held.readsNothing = held.inUse.isEmpty && readValue(of: block, in: document) == nil
            if let lines = section(block, of: sections)?.lines {
                held.hasComment = YAMLCodec.hasComment(
                    document, onLines: [(lines.lowerBound + 1)...max(lines.upperBound, 1)])
            }
            return held
        }, in: document)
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

    /// The sections besides `block` with a setting the app reads in `old` and not, or not the same,
    /// in `new`. One that only gains a setting is not among them. The entries of a list count as
    /// typed, since one the app refuses makes it refuse the good ones beside it, but only when one
    /// of them holds a key of that list: others were typed for another section.
    static func sectionsLosing(
        from old: YAMLCodec.YAMLDocument, to new: YAMLCodec.YAMLDocument, besides block: String
    ) -> [String] {
        (ConfigSchema.knownKeys(at: []) ?? []).subtracting([block]).filter { name in
            let typed = old.root.mapping?.value(for: name)
            guard typed != new.root.mapping?.value(for: name) else { return false }
            let known = ConfigSchema.knownKeys(at: [name]) ?? []
            if ConfigSchema.listSections.contains(name) {
                return typed?.sequence?.contains {
                    $0.mapping?.entries.contains { known.contains($0.key) } == true
                } == true
            }
            let settings = readValue(of: name, in: old)?.mapping?.entries ?? []
            let after = readValue(of: name, in: new)
            return settings.contains {
                known.contains($0.key) && $0.value != .scalar(.null)
                    && after?.mapping?.value(for: $0.key) != $0.value
            }
        }.sorted()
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
