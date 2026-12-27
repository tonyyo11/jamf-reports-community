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
        /// Split as the parser splits; without its comments, and a line that is only a comment is
        /// empty, so the numbers hold. Asked only for a key that did not read: it costs more than
        /// the parse.
        var lines: [String] {
            text.components(separatedBy: .newlines).map { YAMLCodec.removingComments(from: $0) }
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
                return keyLines.contains { !$0.isDefault } ? .misplaced : nil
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
                guard case .blockScalar(let name, let sign) = $0.kind else { return false }
                return name == key && sign == typed  // the value read, not the last line like it
            }
            if isBlock == true { return .notOnItsLine }
            guard let first = typed.first, let last = typed.last else { return nil }
            guard Self.quotes.contains(first) || Self.quotes.contains(last) else { return nil }
            // Between quotes that match, any other quote is part of the name.
            if let raw = keyLines.last?.value, raw.count > 1, let open = raw.first,
               open == raw.last, open == "\"" || open == "'" { return nil }
            if Self.quotes.contains(first) { return .quotes }
            // A name can end with an apostrophe, and hold a pair of quotes.
            let isOdd = typed.filter { $0 == last }.count % 2 == 1
            return last != "'" && last != "\u{2019}" && isOdd ? .quotes : nil
        }

        private func isDefault(_ text: String) -> Bool {
            if ["null", "~"].contains(text) { return true }
            let bare = Self.unquoted(text)
            return bare.isEmpty || bare == MistypedPath.defaults[[section, key]]
        }

        /// The lines that set the key by their shape, right or wrong, under this section or under
        /// a line that names none: another section's key of the same name is its own. Behind a `{`
        /// or a comma only with a colon: it can be a word there.
        private var keyLines: [KeyLine] {
            let name = "[\"']?\(key)[\"']?"
            let own = "^[\\s\u{A0}]*(?:-\\s+)?\(name)\\s*(?:[:=\\s]|$)"
            guard let pattern = try? NSRegularExpression(
                pattern: "(?:(\(own))|[{,]\\s*\(name)\\s*:)(.*)$") else { return [] }
            var isHere = true
            var found: [KeyLine] = []
            for (index, line) in lines.enumerated() {
                isHere = Self.isHere(line, after: isHere, section: section, key: key)
                guard isHere, line.contains(key), let match = pattern.firstMatch(
                    in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
                var value = Range(match.range(at: 2), in: line).map { line[$0] } ?? ""
                if match.range(at: 1).location == NSNotFound {
                    value = value.prefix { $0 != "," && $0 != "}" }
                }
                let raw = Self.trimmed(String(value))
                found.append(KeyLine(number: index + 1, value: raw, isDefault: isDefault(raw)))
            }
            return found
        }

        /// Whether `line` and those below it are this section's: a name at the start of a line
        /// opens its own, and what is no name there (a colon left out) leaves the section open.
        private static func isHere(
            _ line: String, after isHere: Bool, section: String, key: String
        ) -> Bool {
            let isIndented = line.first.map { " \t\u{A0}".contains($0) } ?? true
            let text = trimmed(line)
            let name = unquoted(String(text.prefix { $0 != ":" }))
            if name == section { return true }
            if isIndented || text.isEmpty || text == "-" || text.hasPrefix("- ") { return isHere }
            return name == key || !text.contains(":")
        }

        func line(of problem: Problem) -> Int? {
            guard problem != .topLevel else {
                return lines.firstIndex { !Self.trimmed($0).isEmpty }.map { $0 + 1 }
            }
            let found = keyLines
            // A key set twice reads as its last value, so that is the line a value is wrong on.
            guard problem == .misplaced else { return found.last?.number }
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

/// A line that sets a key by its shape: its number, what it says and whether that is the default.
private struct KeyLine {
    let number: Int
    let value: String
    let isDefault: Bool
}
