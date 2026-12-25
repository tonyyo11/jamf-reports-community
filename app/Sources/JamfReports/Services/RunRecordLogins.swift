import Foundation

/// The logins a workspace names besides its own (`EnvironmentProfiles.seedLoginProducts`),
/// hidden in what the other Macs on a shared workspace read and in what leaves this Mac. The
/// workspace's own name is left, since its folder carries it.
///
/// A run record is rewritten as it is stored, so each placeholder names its products and what
/// stood there can be read back from config.yaml. A name under four characters, or one that is a
/// product or log word, is hidden only where a line names it as a login, and only as written, so
/// that word stays everywhere else.
struct RunRecordLogins: Sendable {
    static let productWords = Set(
        "jamf pro protect school platform security cloud".split(separator: " ").map(String.init))
    private static let productOrder = ["PRO", "PLATFORM", "PROTECT", "SECURITY_CLOUD", "SCHOOL"]

    /// A login inside a longer name or a host name is not this login; a sentence's period is.
    private static let notAfter = #"(?![A-Za-z0-9_-]|\.[A-Za-z0-9])"#
    private static let anywhere = #"(?<![A-Za-z0-9_-])(?<![A-Za-z0-9]\.)"#
    private static let whereNamed = #"(?:(?<=\b(?i:for|as|profile|login) )"#
        + #"|(?<=\b(?i:profile|login): )|(?<=\b(?i:profile|login)=)|(?<=-p[ =])|(?<=['"“‘])"#
        // jamf-cli also names one inside brackets or parentheses; a `[marker]` is the log's own,
        // in any case, as the line classifier reads it.
        + #"|(?<=[\[({<])(?!(?i:"# + DiagnosticRedactor.leadingMarkers + #")\]))"#

    private struct Rule: Sendable {
        let expression: NSRegularExpression
        let placeholder: String
    }

    private let rules: [Rule]
    /// What `hiding` matches; nothing for a set that withholds every line.
    var expressions: [NSRegularExpression] { withholds ? [] : rules.map(\.expression) }
    /// Whether no line keeps its text: a login to hide went unread.
    private(set) var withholds = false

    /// The other Macs read a run record: with a login unread, no line of it keeps its text.
    init(workspace: URL) {
        let folder = workspace.lastPathComponent
        let (logins, listed) = LogRedactor.noticingGaps {
            SharedConfigPin.$unreadRecordIsNoGap.withValue(true) {
                RunRecordLogins(profile: ProfileName.name(fromPathComponent: folder) ?? folder)
            }
        }
        guard listed else {
            // The one rule takes all of a line's text, past separators too. The readers of a run
            // record find a `[marker]` indented or in any case, so that stays.
            let marker = #"(?:\[(?i:"# + DiagnosticRedactor.leadingMarkers + #")\])?"#
            let pattern = #"^([ \t]*"# + marker + #"[ \t]*)\S[\s\S]*"#
            rules = [Rule(
                expression: DiagnosticRedactor.mustCompile(pattern),
                placeholder: "$1" + AttentionItem.withheldText)]
            withholds = true
            return
        }
        self = logins
    }

    init(profile: String) {
        self.init(
            logins: EnvironmentProfiles.read(workspace: profile)
                .seedLoginProducts(workspace: profile),
            own: profile)
    }

    init(logins: [(login: String, product: String)], own: String) {
        // As typed, as printed (cut and cleaned) and in the forms of folders and labels.
        var products: [String: Set<String>] = [:]
        for (login, product) in logins {
            let shown = ConfigSchema.displayText(login)
            let forms = [
                login, shown,
                login.replacingOccurrences(of: #"\p{Cc}"#, with: " ", options: .regularExpression),
                ProfileName.pathComponent(login), ProfileName.labelComponent(login),
            ]
            // The size cap, in bytes, keeps a peer's config.yaml from compiling megabytes into a
            // pattern. It never drops a form the app prints: the cut one, or one shown whole.
            for form in forms
            where form.count >= 2 && form.caseInsensitiveCompare(own) != .orderedSame
                && (form == shown || form.utf8.count <= 256
                    || ConfigSchema.displayText(form) == form) {
                products[form, default: []].insert(product)
            }
        }
        // One rule per form, longest first across every product, so a login that starts another
        // one never takes part of it. No rule matches inside a placeholder: `_` ends a name.
        let longestFirst = products.keys.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0 < $1
        }
        self.rules = longestFirst.map { Self.rule($0, served: products[$0] ?? []) }
    }

    private static func rule(_ form: String, served: Set<String>) -> Rule {
        let names = productOrder.filter(served.contains).joined(separator: "_")
        let word = form.lowercased()
        let distinct = form.count >= 4 && !productWords.contains(word)
            && !LogRedactor.commonLogWords.contains(word)
        return Rule(
            expression: expression(form, distinct: distinct),
            placeholder: "REDACTED_\(names)_LOGIN")
    }

    /// `line` with each login replaced, past a leading `[marker]` Run History reads.
    func hiding(in line: String) -> String {
        guard !rules.isEmpty else { return line }
        let marker = line.range(
            of: "^\\[(?:" + DiagnosticRedactor.leadingMarkers + ")\\]",
            options: .regularExpression)
        let start = marker?.upperBound ?? line.startIndex
        let rest = rules.reduce(String(line[start...])) { text, rule in
            rule.expression.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text),
                withTemplate: rule.placeholder)
        }
        return String(line[..<start]) + rest
    }

    /// `hiding(in:)` for each line of `text`.
    func hiding(inText text: String) -> String {
        rules.isEmpty ? text : text.components(separatedBy: "\n")
            .map(hiding(in:)).joined(separator: "\n")
    }

    /// `literal` anywhere and in any case for a distinct name, else only where a line names a
    /// login: after one of `whereNamed`, or, under four characters, starting the line as jamf-cli
    /// prefixes a profile (`ops: …`, `ops=…`, `ops` and a tab). A longer log or product word
    /// starts lines of its own (`backup: …`), so it is not read that way.
    private static func expression(_ literal: String, distinct: Bool) -> NSRegularExpression {
        let name = NSRegularExpression.escapedPattern(for: literal)
        if distinct {
            return DiagnosticRedactor.mustCompile(anywhere + name + notAfter, [.caseInsensitive])
        }
        let named = whereNamed + name + notAfter
        guard literal.count < 4 else { return DiagnosticRedactor.mustCompile(named) }
        let startsLine = #"(?<=^[ \t]{0,64})"# + name + #"(?=[ \t]*[:=]|\t)"#
        return DiagnosticRedactor.mustCompile("(?:\(named)|\(startsLine))", [.anchorsMatchLines])
    }
}
