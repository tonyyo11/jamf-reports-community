import Foundation

/// The logins a workspace's other products use (Protect, Platform, Security Cloud, School),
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
    private static let productOrder = [
        "JAMF_PRO", "PLATFORM", "PROTECT", "SECURITY_CLOUD", "SCHOOL"]

    /// A login inside a longer name or a host name is not this login; a sentence's period is.
    private static let notAfter = #"(?![A-Za-z0-9_-]|\.[A-Za-z0-9])"#
    private static let anywhere = #"(?<![A-Za-z0-9_-])(?<![A-Za-z0-9]\.)"#
    private static let whereNamed = #"(?:(?<=\b(?i:for|as|profile|login) )"#
        + #"|(?<=\b(?i:profile|login): )|(?<=-profile=)|(?<=-p )|(?<=['"])"#
        // jamf-cli also names one inside brackets or parentheses; a `[marker]` is the log's own.
        + #"|(?<=[\[(])(?!(?:"# + DiagnosticRedactor.leadingMarkers + #")\]))"#

    private struct Rule: Sendable {
        let expression: NSRegularExpression
        let placeholder: String
    }

    private let rules: [Rule]

    init(workspace: URL) {
        let folder = workspace.lastPathComponent
        self.init(profile: ProfileName.name(fromPathComponent: folder) ?? folder)
    }

    init(profile: String) {
        self.init(logins: Self.logins(workspace: profile), own: profile)
    }

    /// The logins `workspace`'s config.yaml names besides its own name, with their products. The
    /// MDM login when it is not the workspace's own name (a `jamf_pro` that names another login,
    /// or a legacy `jamf_cli.profile` that does) is among them, hidden like the other products'.
    static func logins(workspace: String) -> [(login: String, product: String)] {
        let environment = EnvironmentProfiles.read(workspace: workspace)
        let mdm = environment.isSchool ? "SCHOOL" : "JAMF_PRO"
        let others = [environment.mdm, environment.namedOwner].compactMap { $0 }
            .filter { $0 != workspace }.map { (login: $0, product: mdm) }
        return environment.seedLoginProducts(workspace: workspace) + others
    }

    init(logins: [(login: String, product: String)], own: String) {
        // As typed, as printed (cut and cleaned) and in the forms of folders and labels.
        var products: [String: Set<String>] = [:]
        for (login, product) in logins {
            let forms = [
                login, ConfigSchema.displayText(login),
                login.replacingOccurrences(of: #"\p{Cc}"#, with: " ", options: .regularExpression),
                ProfileName.pathComponent(login), ProfileName.labelComponent(login),
            ]
            for form in forms
            where form.count >= 2 && form.caseInsensitiveCompare(own) != .orderedSame {
                products[form, default: []].insert(product)
            }
        }
        var groups: [String: [Bool: Set<String>]] = [:]
        for (form, served) in products {
            let names = Self.productOrder.filter(served.contains).joined(separator: "_")
            let word = form.lowercased()
            let distinct = form.count >= 4 && !Self.productWords.contains(word)
                && !LogRedactor.commonLogWords.contains(word)
            groups["REDACTED_\(names)_LOGIN", default: [:]][distinct, default: []].insert(form)
        }
        // The group holding the longest form runs first, so a login that starts another one
        // never takes part of it.
        self.rules = groups.flatMap { placeholder, byMatch in
            byMatch.map { (placeholder: placeholder, distinct: $0.key, forms: $0.value) }
        }
        .sorted { ($0.forms.map(\.count).max() ?? 0, $0.placeholder)
            > ($1.forms.map(\.count).max() ?? 0, $1.placeholder) }
        .compactMap { group in
            Self.expression(group.forms, distinct: group.distinct)
                .map { Rule(expression: $0, placeholder: group.placeholder) }
        }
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

    /// One alternation of `literals`, longest first: anywhere and in any case for a distinct
    /// name, else only where a line names a login.
    private static func expression(_ literals: Set<String>, distinct: Bool)
        -> NSRegularExpression?
    {
        guard !literals.isEmpty else { return nil }
        let alternatives = literals.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        return DiagnosticRedactor.mustCompile(
            (distinct ? anywhere : whereNamed) + "(?:" + alternatives + ")" + notAfter,
            distinct ? [.caseInsensitive] : [])
    }
}
