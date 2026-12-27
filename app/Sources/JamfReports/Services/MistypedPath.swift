import Foundation

/// A folder typed in config.yaml that the reader did not take as written. Read as "none typed",
/// the default folder would stand in for it: its old data on the screens, new data in the wrong
/// place. So the key is refused, with the line and what to do.
struct MistypedPath: Equatable, Sendable {
    enum Problem: Equatable, Sendable {
        /// The file does not begin with settings.
        case topLevel
        /// A quote at one end, or one that is not `"` or `'`.
        case quotes
        /// A list, a block value, or the folder on the line below.
        case notOnItsLine
        case number
        /// Typed, and not read as this key: the indentation, the colon, or a second copy of its
        /// section further down.
        case misplaced
    }

    let section: String
    let key: String
    /// Counted from 1; nil when no one line is it.
    let line: Int?
    let problem: Problem

    /// The folder keys, with what the app uses when none is typed.
    static let defaults: [[String]: String] = [
        ["output", "output_dir"]: "Generated Reports",
        ["output", "archive_dir"]: "",
        ["jamf_cli", "data_dir"]: "jamf-cli-data",
        ["charts", "historical_csv_dir"]: "snapshots",
        ["retention", "archive_dir"]: "_archive"
    ]

    /// Why it is not used, for a log line or a row: English, no value typed in the file.
    var reason: String {
        let place = line.map { "line \($0) of config.yaml was not read as typed: " }
            ?? "config.yaml was not read as typed: "
        let advice = switch problem {
        case .topLevel: "the file has to begin with settings such as \"output:\", not with a list"
        case .quotes: "the quotes do not match; use a plain \" at both ends, or none"
        case .notOnItsLine: "write the folder on the line of \"\(key):\""
        case .number: "put the value in quotes"
        case .misplaced:
            "\"\(key):\" belongs once under \"\(section):\", indented with spaces like the lines "
                + "beside it, with a colon"
        }
        return place + advice
    }

    /// Nil when the key at `path` reads as typed, or is not typed. What a value would not change
    /// (empty, or the default) is not lost, so a file the app wrote itself and someone added a
    /// second block to still works.
    static func find(_ path: [String], in text: String) -> MistypedPath? {
        guard path.count == 2, defaults[path] != nil, text.contains(path[1]) else { return nil }
        let reader = Reader(section: path[0], key: path[1], text: text)
        return reader.problem.map {
            MistypedPath(section: path[0], key: path[1], line: reader.line(of: $0), problem: $0)
        }
    }

    private struct Reader {
        let section: String
        let key: String
        let text: String
        let document: YAMLCodec.YAMLDocument?
        /// Without its comments; a line that is only a comment is empty, so the numbers hold. Asked
        /// only for a key that did not read: it costs more than the parse.
        var lines: [String] {
            text.components(separatedBy: "\n").map { YAMLCodec.removingComments(from: $0) }
        }

        init(section: String, key: String, text: String) {
            self.section = section
            self.key = key
            self.text = text.replacingOccurrences(of: "\r\n", with: "\n")
            document = try? YAMLCodec.decode(text)
        }

        var problem: Problem? {
            guard let root = document?.root.mapping else {
                return keyLines.isEmpty ? nil : .topLevel
            }
            guard let value = root.value(for: section)?.mapping?.value(for: key) else {
                return isLost(in: root) ? .misplaced : nil
            }
            guard case .scalar(let scalar) = value else { return .notOnItsLine }
            switch scalar {
            case .null: return nil
            case .int, .bool: return .number
            case .string(let typed): return problem(of: typed)
            }
        }

        private func problem(of typed: String) -> Problem? {
            let isBlock = document?.parseNotes.contains {
                if case .blockScalar(let name, _) = $0.kind { return name == key }
                return false
            }
            if isBlock == true { return .notOnItsLine }
            guard let first = typed.first, let last = typed.last else { return nil }
            if Self.quotes.contains(first) { return .quotes }
            // A name can end with an apostrophe, and hold a pair of quotes.
            let isOdd = typed.filter { $0 == last }.count % 2 == 1
            return last != "'" && Self.quotes.contains(last) && isOdd ? .quotes : nil
        }

        /// Typed somewhere, and not read as this key.
        private func isLost(in root: YAMLCodec.YAMLMapping) -> Bool {
            if let value = root.value(for: key), !isDefault(value) { return true }
            let sections = root.entries.filter { Self.unquoted($0.key) == section }
            if sections.contains(where: { holds($0.value) }) { return true }
            return keyLines.filter { !$0.isDefault }.count > count(in: .mapping(root))
        }

        private func holds(_ value: YAMLCodec.YAMLValue) -> Bool { count(in: value) > 0 }

        /// How often the key, with a value that says something, was read anywhere below `value`.
        private func count(in value: YAMLCodec.YAMLValue) -> Int {
            switch value {
            case .scalar: 0
            case .sequence(let items): items.reduce(0) { $0 + count(in: $1) }
            case .mapping(let mapping):
                mapping.entries.reduce(0) { total, entry in
                    let isIt = Self.unquoted(entry.key) == key && !isDefault(entry.value)
                    return total + (isIt ? 1 : 0) + count(in: entry.value)
                }
            }
        }

        private func isDefault(_ value: YAMLCodec.YAMLValue) -> Bool {
            guard case .scalar(let scalar) = value else { return false }
            switch scalar {
            case .null: return true
            case .int, .bool: return false
            case .string(let text): return isDefault(text)
            }
        }

        private func isDefault(_ text: String) -> Bool {
            let bare = Self.unquoted(text)
            return bare.isEmpty || bare == MistypedPath.defaults[[section, key]]
        }

        /// The lines that set the key by their shape, right or wrong. Behind a `{` or a comma
        /// only with a colon: it can be a word there.
        private var keyLines: [(number: Int, isDefault: Bool)] {
            let name = "[\"']?\(key)[\"']?"
            let own = "^[\\s\u{A0}]*(?:-\\s+)?\(name)\\s*(?:[:=\\s]|$)"
            guard let pattern = try? NSRegularExpression(
                pattern: "(?:\(own)|[{,]\\s*\(name)\\s*:)(.*)$") else { return [] }
            return lines.enumerated().compactMap { index, line in
                let whole = NSRange(line.startIndex..., in: line)
                guard line.contains(key), let match = pattern.firstMatch(in: line, range: whole)
                else { return nil }
                let rest = Range(match.range(at: 1), in: line).map { String(line[$0]) }
                return (index + 1, isDefault(rest ?? ""))
            }
        }

        func line(of problem: Problem) -> Int? {
            guard problem != .topLevel else {
                return lines.firstIndex { !Self.trimmed($0).isEmpty }.map { $0 + 1 }
            }
            let found = keyLines
            return (found.first { !$0.isDefault } ?? found.first)?.number
        }

        private static let quotes: Set<Character> = [
            "\"", "'", "`", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}"
        ]

        private static func trimmed(_ text: String) -> String {
            text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\u{A0}\u{FEFF}\r"))
        }

        private static func unquoted(_ text: String) -> String {
            trimmed(text).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
    }
}
