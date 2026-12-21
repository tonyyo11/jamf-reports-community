import Foundation

/// The logins a workspace's other products use (Protect, Platform, Security Cloud, School),
/// hidden in what the other Macs on a shared workspace read: a run record and its attention
/// items. The workspace's own name is left, since its folder carries it.
struct RunRecordLogins: Sendable {
    static let placeholder = "REDACTED_LOGIN"

    /// A login that is one of these words, or a log word, is hidden only where a line names it
    /// (`for <login>`, `profile <login>`, a quoted name), so the word stays everywhere else.
    private static let productWords: Set<String> = [
        "jamf", "pro", "protect", "school", "platform", "security", "cloud",
    ]

    /// A login inside a longer name or a host name is not this login; a sentence's period is.
    private static let notAfter = #"(?![A-Za-z0-9_-]|\.[A-Za-z0-9])"#

    private let expressions: [NSRegularExpression]

    init(workspace: URL) {
        let folder = workspace.lastPathComponent
        let own = ProfileName.name(fromPathComponent: folder) ?? folder
        self.init(
            logins: EnvironmentProfiles.read(workspace: own).seedLogins(workspace: own), own: own)
    }

    init(logins: [String], own: String) {
        // As typed, as printed (cut and cleaned) and in the forms of folders and labels.
        let forms = Set(logins.flatMap { login in
            [login, ConfigSchema.displayText(login),
             login.replacingOccurrences(of: #"\p{Cc}"#, with: " ", options: .regularExpression),
             ProfileName.pathComponent(login), ProfileName.labelComponent(login)]
        }).filter { $0.count >= 2 && $0.caseInsensitiveCompare(own) != .orderedSame }
        let words = forms.filter {
            let word = $0.lowercased()
            return Self.productWords.contains(word) || LogRedactor.commonLogWords.contains(word)
        }
        self.expressions = [
            Self.expression(forms.subtracting(words), before:
                #"(?<![A-Za-z0-9_-])(?<![A-Za-z0-9]\.)"#),
            Self.expression(words, before:
                #"(?:(?<=\b(?:for|as|profile|login) )|(?<=--profile=)|(?<=-p )|(?<=['"]))"#),
        ].compactMap { $0 }
    }

    /// `line` with each login replaced, past a leading `[marker]` Run History reads.
    func hiding(in line: String) -> String {
        guard !expressions.isEmpty else { return line }
        let marker = line.range(
            of: #"^\[(?:info|ok|warn|error|fail|fatal|skip|plan|partial|debug)\]"#,
            options: .regularExpression)
        let start = marker?.upperBound ?? line.startIndex
        let rest = expressions.reduce(String(line[start...])) { text, expression in
            expression.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text),
                withTemplate: Self.placeholder)
        }
        return String(line[..<start]) + rest
    }

    /// One alternation of `literals`, longest first, in any case; nil with none.
    private static func expression(_ literals: Set<String>, before: String) -> NSRegularExpression? {
        guard !literals.isEmpty else { return nil }
        let alternatives = literals.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        return DiagnosticRedactor.mustCompile(
            before + "(?:" + alternatives + ")" + notAfter, [.caseInsensitive])
    }
}
