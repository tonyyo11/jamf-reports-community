import CryptoKit
import Foundation

/// Options controlling a diagnostic-bundle run. Mirrors the Python
/// `cmd_diagnostic_bundle` flags: `redact == false` is `--no-redact`; each
/// `redact*` flag false is the matching `--keep-*` flag.
struct DiagnosticBundleOptions: Sendable {
    var logLookbackDays: Int = 7
    var summaryLimit: Int = 10
    /// Master switch. `false` == `--no-redact`: emits raw content.
    var redact: Bool = true
    var redactHostnames: Bool = true
    var redactSerials: Bool = true
    var redactEmails: Bool = true
    var redactDeviceNames: Bool = true
    var redactUsernames: Bool = true
}

enum DiagnosticBundleError: Error, LocalizedError {
    case invalidProfile(String)
    case archiveFailed(String)
    /// The workspace folder is a link under shared storage: every folder the bundle reads would
    /// be read where the link leads.
    case linkedWorkspaceFolder(String)

    var errorDescription: String? {
        switch self {
        case .invalidProfile(let p): ProfileName.invalidMessage(p)
        case .archiveFailed(let msg): "Could not create diagnostic archive: \(msg)"
        case .linkedWorkspaceFolder(let p):
            // Shown in Settings through `localizedDescription`, so it goes through the catalog.
            L("The workspace folder for \(ConfigSchema.displayText(p)) is a link on shared storage, so no diagnostic bundle was made from it.")
        }
    }
}

/// Native port of the Python `LogRedactor`. Reproduces the redaction *behavior*
/// (not the placeholder digests, which are intentionally per-instance random):
/// always-on credential patterns, exact-key JSON redaction, and stable
/// `<kind>-<8hex>` PII placeholders backed by HMAC-SHA256 with a fresh random
/// salt per instance. Stability holds within one bundle only — by design.
///
/// Not `Sendable`: an instance is created and used entirely within a single
/// `DiagnosticBundleService.buildBundle` call (off the main actor), never
/// crossing a concurrency boundary. The mutable cache/seeded state is therefore
/// safe without locking.
final class DiagnosticRedactor {
    private let redactHostnames: Bool
    private let redactSerials: Bool
    private let redactEmails: Bool
    private let redactDeviceNames: Bool
    private let redactUsernames: Bool

    /// 16-byte CSPRNG salt — matches Python `secrets.token_bytes(16)`.
    private let salt: SymmetricKey
    private var cache: [String: String] = [:]
    private var seededRegexes: [String: [NSRegularExpression]] = [:]
    private var scopeIDRegex: NSRegularExpression?
    private var serverHostRegex: NSRegularExpression?
    private var workspaceNameRegex: NSRegularExpression?
    private var loginRules: [RunRecordLogins] = []

    static let secretPatterns = buildSecretPatterns()
    private let hostnameURLRE: NSRegularExpression
    private let hostnameBareRE: NSRegularExpression
    private let emailRE: NSRegularExpression
    private let serialRE: NSRegularExpression
    private let homePathRE: NSRegularExpression
    /// This user's home when it is not under `/Users`, which `homePathRE` covers.
    private let otherHomeRE: NSRegularExpression?
    /// The part of a sync folder's name after its provider, which often holds the organisation
    /// (`OneDrive-Contoso`, `~/OneDrive - Contoso`).
    private var syncFolderRE: NSRegularExpression
    private let ipv4RE: NSRegularExpression
    private let phoneE164RE: NSRegularExpression
    private let phoneNANPRE: NSRegularExpression

    /// Literals per compiled alternation. Not a cap: a category with more is split across
    /// several regexes, since a cap dropped the shortest literals from redaction.
    private static let seedChunkSize = 5000
    private static let minSeedLen = 4
    private static let seededCategories =
        ["serial", "device", "udid", "host", "ip", "phone", "user", "email", "org"]

    /// Exact key match (lowercased) → value replaced with `REDACTED_<UPPER>`.
    static let sensitiveJSONKeys: Set<String> = [
        "client_secret", "client_id", "access_token", "refresh_token",
        "password", "secret", "api_key", "apikey", "authorization",
        "token", "bearer_token", "session_token", "pat", "private_key",
        "password_sha256", "institutional_recovery_key",
    ]

    /// Exact key match (lowercased) → PII category for placeholdering.
    static let piiJSONKeys: [String: String] = [
        "serial": "serial", "serialnumber": "serial", "serial_number": "serial",
        "computername": "device", "computer_name": "device",
        "devicename": "device", "device_name": "device",
        "displayname": "device", "assettag": "device", "asset_tag": "device",
        "managementid": "device", "management_id": "device",
        "udid": "udid",
        "hostname": "host", "host_name": "host", "host": "host",
        "collectedbyhost": "host",
        "ipaddress": "ip", "ip_address": "ip",
        "lastipaddress": "ip", "lastreportedip": "ip", "lastreportedipv4": "ip",
        "username": "user", "user_name": "user", "user": "user",
        "realname": "user", "real_name": "user",
        // operatorUserHost is "username@hostname-first-label"; the email regex
        // won't match (no TLD) and no other pattern covers name@machine.
        // Redact the full value under the "user" category.
        "operatoruserhost": "user",
        "email": "email", "emailaddress": "email", "email_address": "email",
        "phone": "phone", "phonenumber": "phone", "phone_number": "phone",
        "mobilephone": "phone", "mobile_phone": "phone",
        "telephone": "phone", "telephonenumber": "phone",
        "filevault2enabledusernames": "user",
        "building": "org", "department": "org", "room": "org", "position": "org",
    ]

    /// Exact key match (lowercased) → PII category of the KEYS of the map it holds, for a
    /// snapshot that keys a map by an identifier (`computer-prestage-scope`'s serial map).
    /// Seeding and `redactJSON` read these keys as they read `piiJSONKeys` values.
    static let identifierKeyedJSONKeys: [String: String] = [
        "serialsbyprestageid": "serial",
    ]

    init(
        redactHostnames: Bool = true,
        redactSerials: Bool = true,
        redactEmails: Bool = true,
        redactDeviceNames: Bool = true,
        redactUsernames: Bool = true,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.redactHostnames = redactHostnames
        self.redactSerials = redactSerials
        self.redactEmails = redactEmails
        self.redactDeviceNames = redactDeviceNames
        self.redactUsernames = redactUsernames
        self.salt = SymmetricKey(size: .bits128)
        self.hostnameURLRE = Self.mustCompile(
            #"(https?://)([a-z0-9][a-z0-9\-\.]{1,253}\.[a-z]{2,63})\b"#, [.caseInsensitive])
        // This and the address below are held to the longest valid name and address, so a long
        // dotted run is not read again from each of its parts.
        self.hostnameBareRE = Self.mustCompile(
            #"\b((?:[a-z0-9][a-z0-9\-]{0,62}\.){1,126}jamfcloud\.(?:com|io))\b"#,
            [.caseInsensitive])
        // Past that length the search may start inside the run, so its domain is still hidden.
        self.emailRE = Self.mustCompile(
            #"(?:\b|(?<=[A-Za-z0-9._%+\-])(?=\w))[A-Za-z0-9._%+\-]{1,254}+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b"#)
        self.serialRE = Self.mustCompile(#"\b[B-DF-HJ-NP-TV-Z0-9]{10,12}\b"#)
        self.homePathRE = Self.mustCompile(#"(/Users/)([A-Za-z0-9._-]+)"#)
        self.otherHomeRE = home.count < 2 || home.hasPrefix("/Users/") ? nil : Self.mustCompile(
            #"(?<![A-Za-z0-9._-])"# + NSRegularExpression.escapedPattern(for: home)
                + #"(?![A-Za-z0-9._-])"#)
        self.syncFolderRE = Self.syncFolderExpression(seeded: [])
        // The lookarounds keep a version such as `v1.2.3.4` or `1.2.3.4.5` out of the match.
        self.ipv4RE = Self.mustCompile(
            #"(?<![\w.\-])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}"#
            + #"(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?![\w\-]|\.\d)"#)
        // A phone number needs a leading `+` (E.164, digit groups split by single spaces, dots,
        // hyphens or parentheses, 7-15 digits in all) or separators (NANP), so a bare 10-digit
        // Jamf ID, a date or a timestamp is not one. The lookahead counts the digits; the
        // second guard keeps a `+2020-2026` year range out. The groups are possessive and
        // there is no end guard, so a trailing letter (`...0958x`) never shortens the match and
        // leaves digits behind. Known over-masking, accepted: `+2026-10-18` style text after a
        // plus sign and `+1.29.100.200`.
        self.phoneE164RE = Self.mustCompile(
            #"(?<![\w+])\+(?=(?:[ .\-()]*\d){7,15}(?![ .\-()]*\d))"#
            + #"(?!(?:19|20)\d\d[ .\-](?:19|20)\d\d\b)"#
            + #"[1-9]\d*+(?:[ .\-]?\(\d++\)|[ .\-]\d++)*+"#)
        self.phoneNANPRE = Self.mustCompile(
            #"(?<![\w.\-])\(?\d{3}\)?[ .\-]\d{3}[ .\-]\d{4}(?![\w\-]|\.\d)"#)
    }

    // MARK: - Public API

    /// Manifest `redaction_policy` body when redaction is enabled.
    func policy() -> [String: Any] {
        [
            "secrets": true,
            "hostnames": redactHostnames,
            "serials": redactSerials,
            "emails": redactEmails,
            "device_names_in_json": redactDeviceNames,
            "usernames": redactUsernames,
            "phones": true,
        ]
    }

    /// The app's and macOS's sentences that name a folder someone chose (reports, archive). The
    /// name can be an organization's, or the account's for a home folder, so it leaves the Mac
    /// without it; the screen and the run log keep it. A name may hold a quote or a colon, so
    /// each match ends at its sentence's own last words and takes too much rather than too little.
    private static let chosenFolderPatterns: [NSRegularExpression] = [
        // macOS calls the folder it could not make "the file"; the next pattern takes the other.
        #"([Tt]he file “)[^\n]+?(”(?: couldn’t be saved)? in the folder “)"#,
        #"(in the folder “)[^\n]+(”)"#,
        #"(The folder “)[^\n]+(” doesn’t exist)"#,
        #"((?:output_dir|archive_dir) ")[^\n]*(" is not used)"#,
        // The system's words after the name can name the folder too.
        #"(Could not create archive dir )[^\n]+()"#,
        // The names of a person's files in a replaced CSV folder (`Workbook.onlyItHolds`).
        #"(Files only it holds: )[^\n]+()"#,
        #"((?:Disallowed absolute path|World-readable folder|into a sensitive path): )[^\n]+()"#,
        #"(Path ')[^\n]*(' escapes workspace root)"#,
    ].map { mustCompile($0) }

    /// A file error's sentence is macOS's, in the Mac's language, and can name folders in any
    /// words. Shared text keeps the error's domain and code; the screen and the run log keep the
    /// sentence. The cut runs to the line's last codes, since a file name can spell one, and a
    /// line cut before its code loses the rest of itself. The space after the marker is required
    /// and not consumed: text is cut more than once, and the second time a code starts there.
    private static let systemSentence: NSRegularExpression = {
        let code = #" \((?:NSCocoaErrorDomain|NSPOSIXErrorDomain) -?\d+\)"#
        let marker = NSRegularExpression.escapedPattern(for: Localization.systemSentenceMarker)
        return mustCompile(
            "(\(marker))(?= )(?:[^\\n]*?((?:\(code))+)(?![^\\n]*\(code))|[^\\n]*$)",
            .anchorsMatchLines)
    }()

    /// The quoted names of the folder warnings, whose closing words a cut can take. The app's
    /// closers are read to the last one; macOS quotes in its sentences too, so a curly quote is
    /// read to the first.
    private static let quotedNames: [NSRegularExpression] = [
        #"(?:output_dir|archive_dir) "([^\n]*)" is not used"#,
        #"Path '([^\n]*)' escapes workspace root"#,
        #"in the folder “([^\n]*?)”"#,
        #"could not be written in the folder “([^\n]*?)”: "#,
        #"The folder “([^\n]*?)” doesn’t exist"#,
        #"[Tt]he file “([^\n“]*?)”(?: couldn’t be saved)? in the folder"#,
        #"“([^\n“]*?)” could not be written in the folder"#,
    ].map { mustCompile($0) }

    /// The folder warnings whose folder runs to the end of their line, from their opening words.
    private static let lineEndFolders = mustCompile(
        #"(?:Could not create archive dir |Files only it holds: |"#
            + #"(?:Disallowed absolute path|World-readable folder|"#
            + #"into a sensitive path): )[^\n]+"#)

    /// "(domain code)" of an error, one of which the cut can leave behind it.
    private static let errorCode = #"\((?:\w*ErrorDomain|com\.apple\.[\w.]+) -?\d+\)"#

    /// The system-sentence cut, run before any pass that hides names, which could rewrite the
    /// marker. Where it would split a chosen name or folder, the text ends there instead.
    /// `names` are further names the caller knows are in the text.
    func cutSystemSentences(_ text: String, names: [String] = []) -> String {
        let (cuts, unread) = RedactionScan.matches(of: Self.systemSentence, in: text)
        if let unread, unread.length > 0 {
            let read = (text as NSString).substring(to: unread.location)
            return cutSystemSentences(read, names: names) + RedactionScan.unreadMark
        }
        guard !cuts.isEmpty else { return text }
        func ranges(_ expression: NSRegularExpression, group: Int = 0) -> [NSRange] {
            let (found, unread) = RedactionScan.matches(of: expression, in: text)
            return found.map { $0.range(at: group) } + (unread.map { [$0] } ?? [])
        }
        var expressions = loginRules.flatMap(\.expressions)
        expressions += [
            workspaceNameRegex, scopeIDRegex, redactHostnames ? serverHostRegex : nil,
            Self.boundedLiteralRegex(names, minLength: 2),
        ].compactMap { $0 }
        for category in Self.seededCategories where piiEnabled(category) {
            expressions += seededRegexes[category] ?? []
        }
        var chosen = expressions.flatMap { ranges($0) }
        // These find a name by the words around it, which a cut would take.
        chosen += Self.quotedNames.flatMap { ranges($0, group: 1) }
        chosen += ranges(Self.planProfileRE, group: 2) + ranges(Self.planPlatformRE, group: 2)
        var sentences = IndexSet()
        for range in cuts.compactMap({ Range($0.range) }) { sentences.insert(integersIn: range) }
        // Such a folder counts only when a cut takes its opening words: a sentence after the
        // folder is the warning's own.
        chosen += ranges(Self.lineEndFolders).filter { sentences.contains($0.location) }
        // A synced folder's name runs on through capitalised and bracketed words, the marker
        // among them, so it counts only when a cut ends inside it and leaves some of the name.
        let string = text as NSString
        let ends = IndexSet(cuts.map { NSMaxRange($0.range) })
        chosen += ranges(syncFolderRE, group: 3).filter { name in
            guard let end = ends.integerGreaterThan(name.location), end < NSMaxRange(name)
            else { return false }
            return string.substring(with: NSRange(location: end, length: NSMaxRange(name) - end))
                .replacingOccurrences(of: Self.errorCode, with: "", options: .regularExpression)
                .contains { $0.isLetter || $0.isNumber }
        }
        return Self.replacing(cuts, over: sentences, in: text, splitting: chosen) {
            Self.secretPatterns.flatMap { ranges($0.0) }
        }
    }

    /// Replaces each sentence. Where that would split one of `chosen`, the text ends at that
    /// line, with its level, the marker and the codes: what follows may be the rest of the name,
    /// or a value a later rule finds only by what stood on the line. `secrets` are asked for
    /// only when the text ends early.
    private static func replacing(
        _ cuts: [NSTextCheckingResult], over sentences: IndexSet, in text: String,
        splitting chosen: [NSRange], secrets: () -> [NSRange]
    ) -> String {
        let string = text as NSString
        func kept(_ cut: NSTextCheckingResult) -> String {
            systemSentence.replacementString(for: cut, in: text, offset: 0, template: "$1$2")
        }
        let split = chosen.compactMap { Range($0) }.filter {
            sentences.intersects(integersIn: $0) && !sentences.contains(integersIn: $0)
        }.map(\.lowerBound).min()
        // Lines are the log's own, ended by "\n": a sentence can hold other kinds of break.
        func lineStart(_ from: Int) -> Int {
            let before = string.range(
                of: "\n", options: [.backwards, .literal],
                range: NSRange(location: 0, length: from))
            return before.location == NSNotFound ? 0 : NSMaxRange(before)
        }
        var start = split.map(lineStart) ?? string.length
        // A name or a secret that runs over a line break into the dropped text takes its own
        // line too: what is left of it would no longer be recognised.
        if split != nil {
            // From the last end up, each span is looked at once: past one that ends above
            // `start`, all do.
            for span in (chosen + secrets()).compactMap({ Range($0) })
                .sorted(by: { $0.upperBound > $1.upperBound })
            where span.lowerBound < start && span.upperBound > start {
                start = lineStart(span.lowerBound)
            }
        }
        // Built front to back: replacing in place moves the rest of the text at every cut.
        var out = ""
        var at = 0
        func copy(upTo end: Int) -> String {
            string.substring(with: NSRange(location: at, length: end - at))
        }
        for cut in cuts where cut.range.location < start {
            out += copy(upTo: cut.range.location) + kept(cut)
            at = NSMaxRange(cut.range)
        }
        out += copy(upTo: start)
        // The line's first cut runs to its last codes.
        if let first = cuts.first(where: { $0.range.location >= start }) {
            // The level on the codes' own line; a line that continues an entry has none, and
            // takes the one where the text ends.
            func level(at line: Int) -> String? {
                let found = string.range(
                    of: "^\\[(?:\(leadingMarkers))\\] ", options: .regularExpression,
                    range: NSRange(location: line, length: string.length - line))
                return found.location == NSNotFound ? nil : string.substring(with: found)
            }
            let lead = level(at: lineStart(first.range.location)) ?? level(at: start) ?? ""
            var rest = string.substring(from: NSMaxRange(first.range))
            if !rest.allSatisfy(\.isWhitespace) { rest = "\nREDACTED_REST" }
            out += lead + kept(first) + rest
        } else {
            out += string.substring(from: start)
        }
        return out
    }

    /// Redact free text: credential patterns (always), then the seeded scope IDs,
    /// then enabled PII regexes, then any literals seeded from `jamf-cli-data/`.
    func redactText(_ text: String) -> String {
        // First, so no other pattern breaks the marker or runs on into the sentence.
        var out = cutSystemSentences(Self.levellingKeys(in: text))
        for (index, (regex, template)) in Self.secretPatterns.enumerated() {
            out = RedactionScan.replacing(
                regex, in: out, withTemplate: template, rule: "secretPatterns \(index)")
        }
        for re in Self.chosenFolderPatterns {
            out = RedactionScan.replacing(re, in: out, withTemplate: "$1REDACTED_FOLDER$2")
        }
        // Before the serial pattern, which would otherwise cut a UUID's last segment out of it.
        out = redactScopeIDs(in: out)
        if redactHostnames {
            // The profile's own server, which the patterns below miss when it is on-prem and
            // written without a scheme (`jss.example.org:8443`). First, so a seeded literal
            // wins over the generic host patterns.
            if let serverHostRegex {
                out = replaceMatches(serverHostRegex, in: out) { g in
                    self.placeholder("host", (g[0] ?? "").lowercased())
                }
            }
            out = replaceMatches(hostnameURLRE, in: out) { g in
                (g[1] ?? "") + self.placeholder("host", g[2] ?? "")
            }
            out = replaceMatches(hostnameBareRE, in: out) { g in
                self.placeholder("host", g[0] ?? "")
            }
        }
        // `ip` has no keep-flag, like the key-based rule and the seeded literals.
        out = replaceMatches(ipv4RE, in: out) { g in self.placeholder("ip", g[0] ?? "") }
        for re in [phoneE164RE, phoneNANPRE] {
            out = replaceMatches(re, in: out) { g in self.placeholder("phone", g[0] ?? "") }
        }
        if redactEmails {
            out = replaceMatches(emailRE, in: out) { g in self.placeholder("email", g[0] ?? "") }
        }
        if redactSerials {
            out = replaceMatches(serialRE, in: out) { g in self.placeholder("serial", g[0] ?? "") }
        }
        out = replaceMatches(syncFolderRE, in: out) { g in
            (g[1] ?? "") + (g[2] ?? "") + self.placeholder("org", g[3] ?? "")
        }
        if redactUsernames {
            if let otherHomeRE {
                out = replaceMatches(otherHomeRE, in: out) { _ in "~" }
            }
            out = replaceMatches(homePathRE, in: out) { g in
                (g[1] ?? "") + self.placeholder("user", g[2] ?? "")
            }
        }
        for category in Self.seededCategories {
            guard piiEnabled(category), let chunks = seededRegexes[category] else { continue }
            for re in chunks {
                out = replaceMatches(re, in: out) { g in self.placeholder(category, g[0] ?? "") }
            }
        }
        // Last: a workspace or login name (some come from a peer-writable config.yaml) must not
        // split a host, an address or a seeded device or user name before its own rule ran. The
        // plan lines go first, so a name a seed also holds gets the one placeholder.
        out = redactPlanLogins(in: out)
        out = redactWorkspaceNames(in: out)
        // What the name seeds leave: a login too short to seed, or one that is a log word.
        out = loginRules.reduce(out) { $1.hiding(inText: $0) }
        // After every other rule, since a mark in place of a value can take the name one needs.
        // Only here and not in `LogRedactor.redact`, which writes to run logs: this rule can hide
        // too much, and text is redacted there before it comes here.
        return Self.hidingNamedCredentials(in: out)
    }

    /// `text` with the long lines of its private keys made one letter, but for their start. The
    /// rules between here and the last one can take part of such a line for a serial or a name,
    /// and then it is no key's line any more.
    private static func levellingKeys(in text: String) -> String {
        let keys = BackupDiffModel.privateKeys(in: text as NSString).parts
        guard !keys.isEmpty else { return text }
        var units = Array(text.utf16)
        for key in keys {
            // What stands behind a key is no part of its range, and is looked at.
            let scan = RedactionScan.matches(
                of: keyLine, in: text, options: .withTransparentBounds, range: key)
            for match in scan.found {
                let end = NSMaxRange(match.range)
                for place in match.range.location + 4..<end { units[place] = 0x78 }
            }
            // All of what was not read, line ends too.
            for place in scan.unread.flatMap({ Range($0) }) ?? 0..<0 { units[place] = 0x78 }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// A line of a key, for as long as nothing on it is a name that a later rule reads.
    static let keyLine = RedactionScan.compiled(
        #"(?:(?<=\\[nrt])|(?<![A-Za-z0-9+/\\]))[A-Za-z0-9+/]{40}(?>[A-Za-z0-9+/]*)"#
            + #"(?<!(?i:bearer|basic))(?![_.-]|</key>|[\\]*["']?[\s]*[:=])"#)

    /// A name and what stands before its value: `name=`, `name:` and a quoted key, a plist pair
    /// (the one that takes its value along), an option and a shell default. What stands behind
    /// the others is read by `NamedCredentials`.
    static let credentialNames: [NSRegularExpression?] = [
        #"(?<![\w.-])(?:--?)?([A-Za-z_](?>[\w.-]*))["']?[\s]*[:=][\s]*"#,
        #"(?<![\w.-])([A-Za-z_](?>[\w.-]*))</key>[\s]*<string>((?>[^<\r\n]+))"#,
        #"(?<!\S)--?([A-Za-z_](?>[\w.-]*))(?>[ \t]+)(?!-)"#,
        #"\$\{([A-Za-z_](?>[\w]*)):?[-=]"#
    ].map { RedactionScan.compiled($0) }

    /// Hides each value whose name says it is a credential, by the key rule of the backup
    /// comparison, and each private key as the comparison finds it. All read the same text, so
    /// that none takes a name from another; what one of them did not read is withheld.
    static func hidingNamedCredentials(
        in text: String, names: [NSRegularExpression?] = credentialNames
    ) -> String {
        var values = NamedCredentials(text)
        let whole = values.whole
        let keys = BackupDiffModel.privateKeys(in: whole)
        var found = (keys.parts + keys.lineEnds).filter {
            // A key that is hidden already keeps its mark.
            !["<redacted>", "REDACTED_CREDENTIAL"].contains(whole.substring(with: $0))
        }
        for (index, pattern) in names.enumerated() {
            found += values.found(by: pattern, rule: "credentialNames \(index)")
        }
        found.sort { $0.location < $1.location }
        let stop = values.unread ?? whole.length
        var out = ""
        var end = 0
        for value in found where NSMaxRange(value) > end && value.location < stop {
            if value.location >= end {
                out += whole.substring(with: NSRange(location: end, length: value.location - end))
                    + "REDACTED_CREDENTIAL"
            }
            end = NSMaxRange(value)
        }
        if end < stop { out += whole.substring(with: NSRange(location: end, length: stop - end)) }
        return values.unread == nil ? out : out + RedactionScan.unreadMark
    }

    /// The values behind the names of one text. They are looked at and not taken, since a
    /// harmless one can hold a name of its own, so many names can stand in one value: its end is
    /// kept, and looked for once.
    struct NamedCredentials {
        let text: String
        let whole: NSString
        /// Where the first part begins that an expression did not read.
        private(set) var unread: Int?
        private var run = NSRange(location: 0, length: 0)

        init(_ text: String) {
            self.text = text
            whole = text as NSString
        }

        /// One value in quotes, and one without. A mark is not hidden again.
        static let quoted = RedactionScan.compiled(
            #""(?!REDACTED_[A-Z_]+"|<redacted>")((?>(?:\\.|[^"\\\r\n]){1,500})++)""#
                + #"|'(?!REDACTED_[A-Z_]+'|<redacted>')((?>[^'\r\n]+))'"#)
        static let bare = RedactionScan.compiled(
            #"(?>(?:[^"'\s,}<]|<(?!/?[\w:.-]+>)){1,500})++"#)

        mutating func found(by pattern: NSRegularExpression?, rule: String) -> [NSRange] {
            let scan = RedactionScan.matches(of: pattern, in: text, rule: rule)
            note(scan.unread)
            return scan.found.compactMap { match in
                let name = whole.substring(with: match.range(at: 1))
                // The name first, with a value that is no yes or no.
                guard BackupDiffModel.isCredential(name, holding: "x"),
                      let value = match.numberOfRanges > 2
                        ? match.range(at: 2) : value(at: NSMaxRange(match.range)),
                      value.length >= 8 || name.lowercased().contains("passw"),
                      BackupDiffModel.isCredential(name, holding: start(of: value))
                else { return nil }
                return value
            }
        }

        private mutating func value(at start: Int) -> NSRange? {
            guard start < whole.length else { return nil }
            var from = start
            if [0x22, 0x27].contains(whole.character(at: start)) {
                if let match = read(Self.quoted, at: start) {
                    return match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
                }
                from += 1
            }
            let near = NSRange(location: from, length: min(10, whole.length - from))
            guard !["REDACTED", "<redacted>"].contains(where: {
                whole.range(of: $0, options: [.anchored, .literal], range: near).length > 0
            }) else { return nil }
            if from < run.location || from >= NSMaxRange(run) {
                guard let match = read(Self.bare, at: from) else { return nil }
                run = match.range
            }
            return NSRange(location: from, length: NSMaxRange(run) - from)
        }

        private mutating func read(
            _ pattern: NSRegularExpression?, at place: Int
        ) -> NSTextCheckingResult? {
            let scan = RedactionScan.matches(
                of: pattern, in: text, options: .anchored,
                range: NSRange(location: place, length: whole.length - place))
            note(scan.unread)
            return scan.found.first
        }

        private mutating func note(_ part: NSRange?) {
            if let part { unread = min(unread ?? part.location, part.location) }
        }

        /// Enough of a long value to tell that it is no yes or no.
        private func start(of value: NSRange) -> String {
            guard value.length > 1_000 else { return whole.substring(with: value) }
            return whole.substring(with: NSRange(location: value.location, length: 1_000)) + "…"
        }
    }

    /// The two run-log lines that print a login, whatever its length or whether anything seeds
    /// it: `[plan] profile <login> — collecting ...` and `[plan] Platform API kinds run as <login>`
    /// (`ReportEngine.collectPlanLines`, `platformRunsAsPlanPrefix`). The placeholder is the
    /// workspace one, so the same name reads the same wherever a seed hides it.
    private func redactPlanLogins(in text: String) -> String {
        var out = text
        for re in [Self.planProfileRE, Self.planPlatformRE] {
            out = replaceMatches(re, in: out) { g in
                (g[1] ?? "") + self.placeholder("workspace", (g[2] ?? "").lowercased()) + (g[3] ?? "")
            }
        }
        return out
    }

    // Greedy: the name ends at the line's last " — collecting", as a name may hold the words.
    private static let planProfileRE = mustCompile(#"(\[plan\] profile )(\S.*)( — collecting)"#)
    private static let planPlatformRE = mustCompile(
        "(" + NSRegularExpression.escapedPattern(for: ReportEngine.platformRunsAsPlanPrefix)
            + #")(\S[^\n]*?)([ \t]*$)"#, [.anchorsMatchLines])

    /// Recursively redact a JSON value (from `JSONSerialization`): sensitive keys
    /// become `REDACTED_<UPPER>`, PII keys become placeholders, strings are
    /// text-redacted, everything else recurses or passes through.
    func redactJSON(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, val) in dict {
                let keyLower = key.lowercased()
                if Self.sensitiveJSONKeys.contains(keyLower)
                    || !(val is NSNumber) && BackupDiffModel.isCredential(key, holding: val) {
                    out[key] = "REDACTED_\(keyLower.uppercased())"
                    continue
                }
                if let category = Self.piiJSONKeys[keyLower], piiEnabled(category) {
                    if let str = val as? String, !str.isEmpty {
                        out[key] = placeholder(category, str)
                        continue
                    }
                    if let names = val as? [String] {
                        out[key] = names.map { $0.isEmpty ? $0 : placeholder(category, $0) }
                        continue
                    }
                }
                if let category = Self.identifierKeyedJSONKeys[keyLower], piiEnabled(category),
                   let map = val as? [String: Any] {
                    out[key] = redactedKeys(of: map, category: category)
                    continue
                }
                out[key] = redactJSON(val)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map { redactJSON($0) }
        }
        if let str = value as? String {
            return redactText(str)
        }
        return value
    }

    /// A map keyed by an identifier: each key becomes its placeholder, each value is redacted.
    private func redactedKeys(of map: [String: Any], category: String) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, val) in map {
            out[key.isEmpty ? key : placeholder(category, key)] = redactJSON(val)
        }
        return out
    }

    /// Registers exact identifiers (a profile's tenant and environment IDs) to remove wherever
    /// they appear, in any case. jamf-cli echoes them in error text such as
    /// "Environment '<uuid>' not found", and they identify the organisation. Unlike a general
    /// UUID rule this leaves the other IDs readers match up, such as a host's hardware UUID.
    func seedScopeIDs(_ ids: [String]) {
        let literals = Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { $0.count >= Self.minSeedLen }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        scopeIDRegex = literals.isEmpty ? nil : Self.mustCompile(
            literals.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|"),
            [.caseInsensitive])
    }

    /// Registers the profile's configured Jamf server (`host:port` and `host`) to remove
    /// wherever it appears, with or without a scheme. Applied only while hostname redaction is on.
    func seedServerHosts(_ hosts: [String]) {
        // A host spelled like a log word ("partial") would mask that word and its markers.
        // A host spelled like a log word ("partial") would mask that word and its markers.
        serverHostRegex = Self.boundedLiteralRegex(hosts.filter {
            !LogRedactor.commonLogWords.contains(
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        })
    }

    /// The sync folder rule, plain or percent-encoded, after `/` or inside quotes. The name
    /// ends at a `/` or before a word that starts lowercase, which is the sentence's; a seeded
    /// name there is taken whole, lowercase words and all, and punctuation straight after it
    /// (`, Inc`, `&Partners`, `(Europe)`, `;Ltd`, `'s`, but not a colon) makes the rest of the
    /// path component part of it. A closing bracket that opens nothing in the name is the
    /// sentence's unless a capitalised word, the name going on, follows it.
    private static func syncFolderExpression(seeded: [String]) -> NSRegularExpression {
        let names = seeded.filter { $0.count >= 2 }.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
        // One character of a name: a balanced pair of brackets whole; an apostrophe inside a
        // word, or a plural's before the name goes on; a closing bracket when the name goes on.
        let pair = #"\([^()/"'\n]*\)|\[[^\[\]/"'\n]*\]|\{[^{}/"'\n]*\}"#
        let goesOn = #"(?=\s[A-Z0-9(&-])"#
        // A closing bracket with a letter, digit, `_`, `-`, `&` or `+` straight after it is
        // part of the name too.
        let inside = #"['’](?=\p{L})|(?<=[sS])['’]"# + goesOn
            + #"|[)\]}](?=[\p{L}\p{N}_&+-])|[)\]}]"# + goesOn
        let part = "(?:" + pair + "|" + inside + #"|[^)\]}/"'’\s])"#
        let rest = #"(?:\([^()/"':\n]*\)|\[[^\[\]/"':\n]*\]|\{[^{}/"':\n]*\}|"# + inside
            + #"|[^)\]}/"'’:\n])*"#
        let first = names.isEmpty
            ? part + "+"
            : "(?:(?i:" + names.joined(separator: "|") + ")"
                + #"(?:(?=[^\p{L}\p{N}_.\-\s/"':)\]\}]|"# + inside + "| [&+])" + rest
                + #"|(?![\p{L}\p{N}_.\-]))|"# + part + "+)"
        return mustCompile(
            #"(/Library/CloudStorage/[A-Za-z]+|/OneDrive|(?<=["'“‘])OneDrive)( - |-|%20-%20)("#
                + first + #"(?: (?:(?:of|and|for|the|de) )?(?:"# + pair + #"|[A-Z0-9(&-])"#
                + part + "*)*)")
    }

    /// The login rules a run record is written with, for text that did not pass through one.
    func seedLoginRules(_ rules: [RunRecordLogins]) {
        loginRules = rules
    }

    /// Registers the workspace's profile name, as typed and as the app writes it in folder,
    /// label and file names. It is often the organisation's name, so it is removed wherever it
    /// appears, file names included.
    func seedWorkspaceNames(_ names: [String]) {
        syncFolderRE = Self.syncFolderExpression(seeded: names)
        // A workspace name is often the organisation's, and short ones ("IT") are common.
        workspaceNameRegex = Self.boundedLiteralRegex(names, minLength: 2)
    }

    func redactWorkspaceNames(in text: String) -> String {
        guard let workspaceNameRegex else { return text }
        return replaceMatches(workspaceNameRegex, in: text) { g in
            self.placeholder("workspace", (g[0] ?? "").lowercased())
        }
    }

    /// Any of `literals` (`minLength` characters or more), in any case, not inside a longer name.
    private static func boundedLiteralRegex(
        _ literals: [String], minLength: Int = minSeedLen
    ) -> NSRegularExpression? {
        let kept = Set(literals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { $0.count >= minLength }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        // A name that is a log word is left in the `[marker]` a line starts with: Run History
        // and the failure explainer read it.
        return kept.isEmpty ? nil : mustCompile(
            "(?<![A-Za-z0-9-])(?!(?<=^\\[)(?:" + leadingMarkers + ")\\])(?:"
                + kept.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
                + ")(?![A-Za-z0-9-])",
            [.caseInsensitive, .anchorsMatchLines])
    }

    /// The `[marker]` words a run log line starts with.
    static let leadingMarkers = "info|ok|warn|error|fail|fatal|skip|plan|partial|debug"

    /// Harvest PII literals from `<dataDir>` JSON and compile per-category
    /// alternation regexes so the same identifiers are redacted from free text
    /// (e.g. inside log lines). Returns the count of distinct literals harvested
    /// (before the min-length filter), matching the Python seed count.
    @discardableResult
    func seedFromWorkspace(_ dataDir: URL) -> Int {
        let fm = FileManager.default
        guard ConfigLoader.isPresent(dataDir) else { return 0 }
        // A folder or snapshot that cannot be read holds names nobody adds: the bundle says so.
        guard let enumerator = fm.enumerator(
            at: dataDir, includingPropertiesForKeys: nil,
            errorHandler: { _, _ in
                LogRedactor.noteGap()
                return true
            }
        ) else {
            LogRedactor.noteGap()
            return 0
        }
        var jsonFiles: [URL] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "json" {
            jsonFiles.append(url)
        }
        jsonFiles.sort { $0.path < $1.path }
        var sets: [String: Set<String>] = [:]
        for url in jsonFiles {
            // Each file is parsed whole; release it before the next, or a workspace of large
            // snapshots holds them all until the loop ends.
            autoreleasepool {
                // Gone since the listing (a sweep mid-bundle) is no gap; there and unread is.
                guard let data = BoundedFile.readLogged(url, record: false) else {
                    if ConfigLoader.isPresent(url) { LogRedactor.noteGap() }
                    return
                }
                // jamf-cli writes `null` for an empty list, so a bare value is read too.
                guard let obj = try? JSONSerialization.jsonObject(
                    with: data, options: .fragmentsAllowed) else {
                    LogRedactor.noteGap()
                    return
                }
                harvest(obj, into: &sets)
            }
        }
        let total = sets.values.reduce(0) { $0 + $1.count }
        for (category, values) in sets { compileSeededRegex(category, from: values) }
        return total
    }

    // MARK: - Internals

    /// Compile one category's harvested literals into alternation regexes of
    /// `seedChunkSize` literals each and store them. Longest first across every
    /// chunk, so no alternation stops at a shorter literal that prefixes a longer
    /// one; ties sort by value, so the order is the same on every run. Extracted
    /// from `seedFromWorkspace` to keep that method's complexity within the
    /// project ceiling.
    private func compileSeededRegex(_ category: String, from values: Set<String>) {
        let literals = values.filter { $0.count >= Self.minSeedLen }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a < b
            }
        guard !literals.isEmpty else { return }
        var chunks: [NSRegularExpression] = []
        for start in stride(from: 0, to: literals.count, by: Self.seedChunkSize) {
            let chunk = literals[start..<min(start + Self.seedChunkSize, literals.count)]
            // Whole-word only: seeding "Main" must not cut into "Maintenance".
            let alternation = chunk.map { NSRegularExpression.escapedPattern(for: $0) }
                .joined(separator: "|")
            // A device named like a log word leaves the `[marker]` a line starts with.
            let pattern = "(?<![A-Za-z0-9])(?!(?<=^\\[)(?i:" + Self.leadingMarkers + ")\\])"
                + "(?:\(alternation))(?![A-Za-z0-9])"
            do {
                let regex = try NSRegularExpression(
                    pattern: pattern, options: .anchorsMatchLines)
                chunks.append(regex)
            } catch {
                // A chunk too long to compile hides none of its names: a gap, said where the
                // result is shared. Key-based and regex redaction are unaffected.
                LogRedactor.noteGap()
                AppLogger.collect.warning(
                    "DiagnosticRedactor: seed compile failed for \(category, privacy: .public)")
            }
        }
        if !chunks.isEmpty { seededRegexes[category] = chunks }
    }

    private func redactScopeIDs(in text: String) -> String {
        guard let scopeIDRegex else { return text }
        return replaceMatches(scopeIDRegex, in: text) { g in
            self.placeholder("org", (g[0] ?? "").lowercased())
        }
    }

    /// The placeholder for free text no pattern can find, such as a name or a justification an
    /// admin typed into config.yaml. `category` keeps its keep-flag; an empty value or a
    /// category the options keep comes back as written.
    func placeholderText(for value: String, category: String) -> String {
        guard !value.isEmpty, piiEnabled(category) else { return value }
        return placeholder(category, value)
    }

    private func placeholder(_ kind: String, _ value: String) -> String {
        let cacheKey = "\(kind)\u{0}\(value)"
        if let cached = cache[cacheKey] { return cached }
        let mac = HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: salt)
        let hex = mac.map { String(format: "%02x", $0) }.joined().prefix(8)
        let result = "\(kind)-\(hex)"
        cache[cacheKey] = result
        return result
    }

    /// `udid`, `ip`, `phone` and `org` have no keep-flag and are always redacted when
    /// redaction is enabled — matching Python `_pii_enabled`.
    private func piiEnabled(_ category: String) -> Bool {
        switch category {
        case "host": return redactHostnames
        case "serial": return redactSerials
        case "email": return redactEmails
        case "device": return redactDeviceNames
        case "user": return redactUsernames
        default: return true
        }
    }

    /// A bare `name` key is not a PII key (policies and profiles have one), but a computer
    /// record's `general.name` is the device name.
    private func harvestGeneralName(
        _ key: String, _ value: Any, into sets: inout [String: Set<String>]
    ) {
        guard key.lowercased() == "general", let general = value as? [String: Any],
              let name = (general["name"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return }
        sets["device", default: []].insert(name)
    }

    private func harvest(_ value: Any, into sets: inout [String: Set<String>]) {
        if let dict = value as? [String: Any] {
            for (key, val) in dict {
                if let category = Self.piiJSONKeys[key.lowercased()], let str = val as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { sets[category, default: []].insert(trimmed) }
                }
                harvestGeneralName(key, val, into: &sets)
                if let category = Self.identifierKeyedJSONKeys[key.lowercased()],
                   let map = val as? [String: Any] {
                    let keys = map.keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    sets[category, default: []].formUnion(keys.filter { !$0.isEmpty })
                }
                harvest(val, into: &sets)
            }
        } else if let array = value as? [Any] {
            for val in array { harvest(val, into: &sets) }
        }
    }

    /// Replace every match using a closure over the capture groups (group 0 is
    /// the whole match).
    private func replaceMatches(
        _ regex: NSRegularExpression, in text: String, rule: String = #function,
        _ transform: ([String?]) -> String
    ) -> String {
        RedactionScan.replacing(regex, in: text, rule: rule) { match, whole in
            transform((0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : whole.substring(with: range)
            })
        }
    }

    private static func buildSecretPatterns() -> [(NSRegularExpression, String)] {
        var patterns: [(NSRegularExpression, String)] = []
        func add(_ pattern: String, _ template: String, ci: Bool = true) {
            patterns.append((mustCompile(pattern, ci ? [.caseInsensitive] : []), template))
        }
        add(#"(client_secret["']?[\s]*[:=][\s]*["']?)([^"'\s,}]{8}[^"'\s,}]*)(["']?)"#,
            "$1REDACTED_CLIENT_SECRET$3")
        add(#"(client_id["']?[\s]*[:=][\s]*["']?)"#
            + #"([A-Fa-f0-9\-]{20}[A-Fa-f0-9\-]*|[A-Za-z0-9_\-]{16,64})(["']?)"#,
            "$1REDACTED_CLIENT_ID$3")
        add(#"(Bearer[\s]+)[A-Za-z0-9._\-+/=]{20}[A-Za-z0-9._\-+/=]*"#, "$1REDACTED_BEARER")
        add(#"\beyJ[A-Za-z0-9_\-]{10}[A-Za-z0-9_\-]*\."#
            + #"[A-Za-z0-9_\-]{10}[A-Za-z0-9_\-]*\.[A-Za-z0-9_\-]{10}[A-Za-z0-9_\-]*\b"#,
            "REDACTED_JWT", ci: false)
        add(#"("access_token"[\s]*:[\s]*")[^"]+(")"#, "$1REDACTED_ACCESS_TOKEN$2", ci: false)
        add(#"("refresh_token"[\s]*:[\s]*")[^"]+(")"#, "$1REDACTED_REFRESH_TOKEN$2", ci: false)
        add(#"(password["']?[\s]*[:=][\s]*["']?)([^"'\s,}]+)(["']?)"#, "$1REDACTED_PASSWORD$3")
        add(#"(api_?key["']?[\s]*[:=][\s]*["']?)"#
            + #"([^"'\s,}]{8}[^"'\s,}]*)(["']?)"#,
            "$1REDACTED_API_KEY$3")
        // Key name and separator, then the value; the lookahead skips an already-masked value.
        // A name is taken whole, from its first letter only: from each `token` in it, or with a
        // `\w*` before it, a long run of letters is read again and again (21 s for 8 KB).
        add(#"((?:(?<!\w)(?=\w*?(?:token|private_key))(?>[\w]+)|\bpat)["']?[\s]*[:=][\s]*["']?)"#
            + #"(?!REDACTED)([^"'\s,}]{8}[^"'\s,}]*)(["']?)"#,
            "$1REDACTED_TOKEN$3")
        add(#"(Authorization:[\s]*Basic[\s]+)[A-Za-z0-9+/=]{8}[A-Za-z0-9+/=]*"#,
            "$1REDACTED_BASIC_CREDENTIAL")
        add(#"(webhook_url[\s]*[:=][\s]*["']?)(https?://[^\s"',}]+)(["']?)"#,
            "$1REDACTED_WEBHOOK_URL$3")
        // An incoming-webhook URL is itself a posting credential, and the SECRET
        // IS THE PATH — the later hostname pass masks only scheme+host, which
        // leaves the token intact and the URL reconstructable from a well-known
        // host. This app stores it at `notify.url` (NotifyConfig), which the
        // `webhook_url` pattern above never matches, so match on the endpoint
        // shape and replace the whole value. These run before hostname masking.
        // The host list is LogRedactor's, so the two redactors stay in step.
        for pattern in LogRedactor.webhookURLPatterns { add(pattern, "REDACTED_WEBHOOK_URL") }
        add(LogRedactor.signatureQueryPattern, LogRedactor.signatureQueryTemplate)
        // Any other endpoint an operator configures: a bare `url` key holding an
        // https value. `\b` keeps this off `webhook_url`/`base_url` (no word
        // boundary after an underscore), so it lands on `notify.url` and peers.
        add(#"(\burl[\s]*[:=][\s]*["']?)(https?://[^\s"',}]+)(["']?)"#, "$1REDACTED_URL$3")
        // `output.timestamp_authority`, an address that can carry a token like the webhook's.
        add(#"(\btimestamp_authority[\s]*[:=][\s]*["']?)(https?://[^\s"',}]+)(["']?)"#,
            "$1REDACTED_URL$3")
        return patterns
    }

    static func mustCompile(
        _ pattern: String, _ options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            preconditionFailure("Invalid built-in redaction pattern: \(pattern)")
        }
        return regex
    }
}

/// Produces the redacted diagnostic zip natively, without executing the bundled
/// Python script (CLAUDE.md: "the app itself never executes the bundled
/// script"). Bundles recent logs, last-N summaries, redacted config, a workspace
/// tree listing, and version metadata. Writes under
/// `~/Jamf-Reports/<profile>/diagnostics/` so `SystemActions.reveal` accepts the
/// result without widening the path allow-list.
enum DiagnosticBundleService {
    static let schemaVersion = 1

    /// Resolved source locations for a bundle run. Passed explicitly so the core
    /// is testable against a temp workspace without touching the home directory.
    struct Sources {
        let workspaceName: String
        let workspaceRoot: URL
        let logsDir: URL
        let summariesDir: URL
        let configURL: URL
        let dataDir: URL
        /// jamf-cli profile to diagnose via `doctor`. Empty disables the live
        /// doctor capture (e.g. tests that don't want a network probe).
        var cliProfile: String = ""
        /// The profile's tenant and environment IDs, redacted wherever they appear.
        var scopeIDs: [String] = []
        /// The profile's configured Jamf server, as `host:port` and `host`.
        var serverHosts: [String] = []
        /// Folders `makeSources` did not collect because they are symlinks, as skipped entries.
        /// `stageFiles` reads neither `logsDir` nor `summariesDir` when its entry is here.
        var refused: [ManifestEntry] = []
        /// This Mac's `legacy-cleanup.log`; nil stages none.
        var legacyCleanupLog: URL?
        /// This Mac's last Source timing result for the profile; nil stages none.
        var sourceTiming: URL?
        /// Every profile jamf-cli lists, with what to hide for it in that per-Mac log.
        var macProfiles: [String: ProfileSeeds] = [:]
    }

    struct ProfileSeeds {
        var scopeIDs: [String] = []
        var serverHosts: [String] = []
    }

    struct ManifestEntry {
        let path: String
        var size: Int?
        var redacted: Bool?
        var skipped: Bool?
        var reason: String?

        static func file(path: String, size: Int?, redacted: Bool) -> ManifestEntry {
            ManifestEntry(path: path, size: size, redacted: redacted, skipped: nil, reason: nil)
        }

        static func skipped(path: String, reason: String) -> ManifestEntry {
            ManifestEntry(path: path, size: nil, redacted: nil, skipped: true, reason: reason)
        }

        func asDict() -> [String: Any] {
            var dict: [String: Any] = ["path": path]
            if let size { dict["size"] = size }
            if let redacted { dict["redacted"] = redacted }
            if let skipped { dict["skipped"] = skipped }
            if let reason { dict["reason"] = reason }
            return dict
        }
    }

    /// Generate a bundle for `profile`, returning the written `.zip` URL. The zip goes to
    /// `~/Library/Logs/JamfReports/diagnostics/<profile>`, not into the workspace, which may be a
    /// folder other Macs read.
    static func generate(
        profile: String, options: DiagnosticBundleOptions = .init(), now: Date = Date()
    ) throws -> URL {
        // `makeSources` lists the workspaces too: its failures belong to this bundle.
        try LogRedactor.noticingGaps {
            let sources = try makeSources(profile: profile, options: options)
            let outputDir = try WorkspacePaths.diagnosticsDir(for: profile)
            // The per-profile folder is made 0700 by `buildBundle`; its parent holds every
            // profile's.
            try makePrivateFolder(outputDir.deletingLastPathComponent())
            return try buildBundle(
                sources: sources, outputDir: outputDir,
                profileSlug: slug(profile), options: options, now: now)
        }.value
    }

    /// The folders a bundle for `profile` reads. A fixed workspace folder that is a symlink is
    /// left out and recorded as a skipped manifest entry, so the bundle still builds.
    static func makeSources(
        profile: String, options: DiagnosticBundleOptions,
        isSharedStorage: (URL) -> Bool = { CloudStorage.isSharedStorage($0) }
    ) throws -> Sources {
        guard let named = ProfileService.workspaceURL(for: profile) else {
            throw DiagnosticBundleError.invalidProfile(profile)
        }
        // Every folder below is read where a workspace link leads; on shared storage a peer can
        // plant that link, so no part of the bundle is built through one.
        do {
            try ConfigService.rejectLinkedWorkspaceFolder(
                named.appendingPathComponent("config.yaml"), isSharedStorage: isSharedStorage)
        } catch {
            throw DiagnosticBundleError.linkedWorkspaceFolder(profile)
        }
        let workspace = named.resolvingSymlinksInPath().standardizedFileURL
        var refused: [ManifestEntry] = []
        func folder(_ name: String, _ resolve: () throws -> URL) -> URL? {
            do { return try resolve() } catch {
                let reason = WorkspacePaths.refusal(of: error)
                let note = "DiagnosticBundle: \(name) not collected: \(reason)"
                AppLogger.collect.warning("\(note, privacy: .private)")
                refused.append(.skipped(path: name, reason: reason))
                return nil
            }
        }
        let logsDir = folder("automation/logs") { try WorkspacePaths.runHistoryDir(for: profile) }
        let summariesDir = folder("summaries") { try WorkspacePaths.summariesDir(for: profile) }
        // Before `refused` is read into `Sources`, so a refusal is in the manifest.
        let sourceTiming = folder("source-timing") {
            try SourceTimingService.fileURL(profile: profile)
        }
        // A refused folder keeps a nominal path that `stageFiles` never reads.
        return Sources(
            workspaceName: workspace.lastPathComponent,
            workspaceRoot: workspace,
            logsDir: logsDir ?? workspace.appendingPathComponent("automation/logs"),
            summariesDir: summariesDir ?? workspace.appendingPathComponent("summaries"),
            configURL: workspace.appendingPathComponent("config.yaml"),
            dataDir: try WorkspacePaths.dataDir(for: profile),
            cliProfile: profile,
            scopeIDs: options.redact
                ? LogRedactor.workspacesSharingFolder(with: profile)
                    .flatMap { scopeIDs(profile: $0) } : [],
            serverHosts: options.redact ? serverHosts(profile: profile) : [],
            refused: refused,
            legacyCleanupLog: LegacyResidueLog.logsDirectory()
                .appendingPathComponent(LegacyResidueLog.fileName),
            sourceTiming: sourceTiming,
            macProfiles: options.redact ? macProfileSeeds() : [:]
        )
    }

    private static func makePrivateFolder(_ url: URL) throws {
        try WorkspacePaths.makeOwnerOnlyFolder(url)
    }

    /// Every profile jamf-cli lists, with its scope IDs and server: `legacy-cleanup.log` is per
    /// Mac and can name any of them.
    static func macProfileSeeds() -> [String: ProfileSeeds] {
        let names = ProfileService.listJamfCLIProfiles(scheduleCounts: [:])?.map(\.name) ?? []
        var seeds: [String: ProfileSeeds] = [:]
        for name in names {
            seeds[name] = ProfileSeeds(
                scopeIDs: scopeIDs(profile: name), serverHosts: serverHosts(profile: name))
        }
        return seeds
    }

    private static let scopeIDKeys: Set<String> = ["tenant-id", "environment-id"]

    /// The tenant and environment IDs jamf-cli's config file holds for `profile`. The bundle runs
    /// no `config list`, so it reads the file the way `ProfileService.fallbackConfigProfiles`
    /// does. No file, or a profile without those keys (an instance profile), gives no IDs.
    ///
    /// The IDs of the profile's sibling environments (`ConnectionStore`, same credential) are
    /// added: they identify the same organisation. So are those of every login its workspace
    /// names (the Platform slot's environment ID is echoed in errors); the workspace's
    /// config.yaml is peer-writable, so it only ever adds IDs to redact. connections.json itself
    /// is never bundled.
    static func scopeIDs(
        profile: String,
        configURL: URL? = ProfileService.defaultConfigFileURL,
        connections: ConnectionStore = ConnectionStore(),
        connectedProfiles: [String]? = nil
    ) -> [String] {
        let names = [profile] + (connectedProfiles
            ?? EnvironmentProfiles.read(workspace: profile).seedLogins(workspace: profile))
        let siblings = names.flatMap { connections.scopeIDs(sharingConnectionWith: $0) }
        guard let configURL, ConfigLoader.isPresent(configURL)
        else { return siblings }
        guard let text = ProfileService.readConfigFileText(at: configURL) else {
            AppLogger.collect.warning(
                "DiagnosticBundle: could not read the jamf-cli config; scope IDs not redacted")
            return siblings
        }
        return names.flatMap { scopeIDs(profile: $0, inConfig: text) } + siblings
    }

    /// Every server in the user's own jamf-cli config file, as `host:port` and `host` (just
    /// `host` when no port is set), plus `profile`'s `output.timestamp_authority` host and the
    /// system HTTPS proxy a scheduled run hands jamf-cli, whose errors name it. The
    /// workspace's config.yaml is peer-writable on a shared folder, so it only ever adds a host
    /// to redact, never removes one, and over-redacting costs nothing. No file or no `url`
    /// gives none.
    static func serverHosts(
        profile: String,
        configURL: URL? = ProfileService.defaultConfigFileURL,
        proxy: SystemProxy.Reading = SystemProxy.current(),
        connections: ConnectionStore = ConnectionStore(),
        includingTimestampAuthority: Bool = true
    ) -> [String] {
        (ProfileService.readConfigFile(at: configURL) ?? []).flatMap { entry in
            entry.url.map(hostForms(ofURL:)) ?? []
        } + connections.load().flatMap(\.members).flatMap { member in
            // The Jamf Pro host a Platform profile reaches: a custom domain the jamfcloud
            // pattern misses.
            member.jamfProURL.map(hostForms(ofURL:)) ?? []
        } + (includingTimestampAuthority ? timestampAuthorityHosts(profile: profile) : [])
            + proxyHosts(proxy)
    }

    /// The path components of each URL `profile` reaches (its jamf-cli config entry and any
    /// connection member's Jamf Pro URL), non-empty only: a self-hosted server under `/acmecorp`
    /// puts `acmecorp` in front of every request jamf-cli logs.
    static func serverBasePaths(
        profile: String,
        configURL: URL? = ProfileService.defaultConfigFileURL,
        connections: ConnectionStore = ConnectionStore()
    ) -> [[String]] {
        let configured = (ProfileService.readConfigFile(at: configURL) ?? [])
            .filter { $0.name == profile }.compactMap(\.url)
        let members = connections.load().flatMap(\.members)
            .filter { $0.profile == profile }.compactMap(\.jamfProURL)
        return (configured + members).map(basePathSegments(ofURL:)).filter { !$0.isEmpty }
    }

    /// Pure: the path components of a configured server URL, query and fragment removed.
    static func basePathSegments(ofURL url: String) -> [String] {
        var rest = Substring(url.trimmingCharacters(in: .whitespacesAndNewlines))
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        rest = rest.prefix { !"?#".contains($0) }
        return rest.drop { $0 != "/" }.split(separator: "/").map(String.init)
    }

    /// `host:port` and `host` of a proxy jamf-cli is given; a skipped one never reaches it.
    static func proxyHosts(_ proxy: SystemProxy.Reading) -> [String] {
        guard case .use(let used) = proxy else { return [] }
        return ["\(used.host):\(used.port)", used.host]
    }

    /// `hostForms` of `profile`'s `output.timestamp_authority`, read bounded from its config.yaml.
    /// config.yaml is peer-writable, so only a dotted host or a bracketed IPv6 literal is used:
    /// a bare word there would mask that word in every shared log.
    static func timestampAuthorityHosts(profile: String) -> [String] {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return [] }
        let file = workspace.appendingPathComponent("config.yaml")
        guard let text = try? ConfigLoader.readText(at: file),
              let root = try? ConfigLoader.rawMapping(fromYAML: text) else {
            if ConfigLoader.isPresent(file) { LogRedactor.noteGap() }
            return []
        }
        guard let url = ConfigLoader.rawValue(
            at: ["output", "timestamp_authority"], in: root) as? String
        else { return [] }
        return seedableHostForms(ofURL: url)
    }

    /// Pure: the `hostForms` of a peer-writable URL that are a dotted host or a bracketed IPv6
    /// literal, each with or without its port.
    static func seedableHostForms(ofURL url: String) -> [String] {
        hostForms(ofURL: url).filter {
            $0.hasPrefix("[") || $0.split(separator: ":").first?.contains(".") == true
        }
    }

    /// Pure: `host:port` and `host` of a configured server URL, scheme, credentials and path
    /// removed.
    static func hostForms(ofURL url: String) -> [String] {
        var rest = Substring(url.trimmingCharacters(in: .whitespacesAndNewlines))
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        rest = rest.prefix { !"/?#".contains($0) }
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        let hostPort = String(rest)
        if hostPort.isEmpty { return [] }
        // A bracketed IPv6 literal is kept whole; the IPv4 and hostname rules do not cover it.
        guard !hostPort.hasPrefix("["), let colon = hostPort.lastIndex(of: ":")
        else { return [hostPort] }
        return [hostPort, String(hostPort[..<colon])]
    }

    /// Pure: the `tenant-id` and `environment-id` values under `profile` in config text.
    static func scopeIDs(profile: String, inConfig text: String) -> [String] {
        scopeValues(profile: profile, inConfig: text).map(\.value)
    }

    /// Pure: the profile's environment ID (preferred) or tenant ID, with the level it names.
    static func platformScope(
        profile: String, inConfig text: String
    ) -> (id: String, level: Connection.Level)? {
        let values = scopeValues(profile: profile, inConfig: text)
        if let environment = values.first(where: { $0.key == "environment-id" }) {
            return (environment.value, .environment)
        }
        return values.first.map { ($0.value, .tenant) }
    }

    private static func scopeValues(
        profile: String, inConfig text: String
    ) -> [(key: String, value: String)] {
        let rows: [(indent: Int, text: String)] = text.components(separatedBy: .newlines)
            .compactMap { raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
                return (raw.prefix { $0 == " " }.count, line)
            }
        guard let start = rows.firstIndex(where: { $0.indent == 0 && $0.text == "profiles:" })
        else { return [] }
        let body = rows[(start + 1)...].prefix { $0.indent > 0 }
        guard let nameIndent = body.first?.indent else { return [] }
        var inProfile = false
        var found: [(key: String, value: String)] = []
        for row in body {
            if row.indent == nameIndent, row.text.hasSuffix(":") {
                inProfile = ProfileService.unquotedYAMLKey(String(row.text.dropLast())) == profile
            } else if inProfile, let (key, value) = yamlPair(row.text),
                      scopeIDKeys.contains(key), !value.isEmpty {
                found.append((key, value))
            }
        }
        return found
    }

    /// `key: value` with the value's quotes or trailing ` # comment` removed.
    private static func yamlPair(_ line: String) -> (key: String, value: String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces)
        var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if let quote = value.first, quote == "\"" || quote == "'" {
            value = String(value.dropFirst().prefix { $0 != quote })
        } else if let comment = value.range(of: " #") {
            value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        return (key, value)
    }

    /// Core builder: stage files into a temp dir, write the manifest, archive to
    /// `<outputDir>/jamf-reports-diagnostic-<slug>-<ts>.zip`, return the zip URL.
    static func buildBundle(
        sources: Sources, outputDir: URL, profileSlug: String,
        options: DiagnosticBundleOptions, now: Date
    ) throws -> URL {
        // The manifest says when a workspaces folder could not be listed while redacting.
        try LogRedactor.noticingGaps {
            try writeBundle(
                sources: sources, outputDir: outputDir, profileSlug: profileSlug,
                options: options, now: now)
        }.value
    }

    private static func writeBundle(
        sources: Sources, outputDir: URL, profileSlug: String,
        options: DiagnosticBundleOptions, now: Date
    ) throws -> URL {
        let fm = FileManager.default
        // Diagnostic output is per-user sensitive; one made 0o755 by an earlier build is tightened.
        try makePrivateFolder(outputDir)
        let stamp = timestamp(now)
        // Random suffix so a second app instance's defer-cleanup can't wipe this
        // run's staging mid-write if two bundles start in the same clock second.
        let token = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
        let staging = outputDir.appendingPathComponent(
            ".staging-\(stamp)-\(token)", isDirectory: true)
        try? fm.removeItem(at: staging)
        // 0o700: staging dir holds unzipped sensitive content.
        try fm.createDirectory(
            at: staging, withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
        )
        defer { try? fm.removeItem(at: staging) }

        let redactor: DiagnosticRedactor? = options.redact ? makeRedactor(options) : nil
        redactor?.seedFromWorkspace(sources.dataDir)
        redactor?.seedScopeIDs(sources.scopeIDs)
        redactor?.seedServerHosts(sources.serverHosts)
        if !sources.cliProfile.isEmpty {
            let profiles = LogRedactor.workspacesSharingFolder(with: sources.cliProfile)
            redactor?.seedWorkspaceNames(
                [sources.workspaceName, profileSlug]
                    + LogRedactor.workspaceNameSeeds(profiles: profiles))
            redactor?.seedLoginRules(profiles.map(RunRecordLogins.init(profile:)))
        }

        let entries = try stageFiles(
            sources: sources, into: staging, redactor: redactor, options: options, now: now)
        let manifest = buildManifest(
            entries: entries, sources: sources, options: options, redactor: redactor, now: now)
        let manifestData = try JSONSerialization.checkedData(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try manifestData.write(to: staging.appendingPathComponent("manifest.json"))

        let zipSlug = redactor?.redactWorkspaceNames(in: profileSlug) ?? profileSlug
        let zipURL = outputDir.appendingPathComponent(
            "jamf-reports-diagnostic-\(zipSlug)-\(stamp).zip")
        try? fm.removeItem(at: zipURL)
        try archive(staging: staging, to: zipURL)
        // 0o600: zip holds potentially sensitive diagnostic content; restrict to
        // owner-read/write only. Best-effort: a failure to chmod is not fatal
        // (the zip was written and is still usable), but is logged.
        do {
            try fm.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: zipURL.path
            )
        } catch {
            let msg = error.englishDescription
            AppLogger.collect.warning(
                "DiagnosticBundle: chmod zip failed: \(msg, privacy: .private)"
            )
        }
        return zipURL
    }

    /// Stage every bundle entry (except `manifest.json`) into `staging` and
    /// return their manifest entries. Exposed for tests to inspect the staged
    /// tree directly without round-tripping a zip.
    static func stageFiles(
        sources: Sources, into staging: URL, redactor: DiagnosticRedactor?,
        options: DiagnosticBundleOptions, now: Date
    ) throws -> [ManifestEntry] {
        var entries: [ManifestEntry] = sources.refused
        let refused = Set(sources.refused.map(\.path))
        if !refused.contains("automation/logs") {
            entries += collectLogs(
                from: sources.logsDir, into: staging, redactor: redactor,
                days: options.logLookbackDays, now: now)
        }
        if !refused.contains("summaries") {
            entries += collectSummaries(
                from: sources.summariesDir, into: staging, redactor: redactor,
                limit: options.summaryLimit)
        }
        entries += try collectConfig(from: sources.configURL, into: staging, redactor: redactor)
        entries += try collectWorkspaceTree(
            root: sources.workspaceRoot, name: sources.workspaceName,
            into: staging, redactor: redactor)
        entries += try collectVersions(into: staging, redactor: redactor)
        entries += collectDoctor(
            cliProfile: sources.cliProfile, into: staging, redactor: redactor)
        entries += collectLegacyCleanupLog(sources: sources, into: staging, redact: redactor != nil)
        entries += collectSourceTiming(from: sources.sourceTiming, into: staging, redactor: redactor)
        return entries
    }

    /// The last Source timing result (`source-timing.json`), read through `BoundedFile` at its
    /// 1 MB cap. The run already reduced it to templated paths and numbers; the bundle's redactor
    /// runs again to add the workspace-literal seeds that pass lacks. No file is no entry, as with
    /// `doctor.json`; a link, an oversize or an unreadable file is a skipped entry saying so.
    static func collectSourceTiming(
        from url: URL?, into staging: URL, redactor: DiagnosticRedactor?
    ) -> [ManifestEntry] {
        guard let url else { return [] }
        let arcname = SourceTimingService.fileName
        let data: Data
        switch BoundedFile.readLoggedResult(url, limit: BoundedFile.documentLimit) {
        case .failure(let failure):
            switch failure {
            case .unreadable(ENOENT): return []
            // The read refuses a link (ELOOP) or anything but a regular file.
            case .unreadable(ELOOP), .notRegular:
                return [.skipped(path: arcname, reason: "symlink or not a regular file — skipped")]
            default:
                return [.skipped(path: arcname, reason: "\(failure.englishDescription) — skipped")]
            }
        case .success(let bytes):
            data = bytes
        }
        // Decoded and encoded again, so what is staged is the record's own fields and nothing
        // else, redacted or not.
        guard var record = SourceTiming.validated(from: data) else {
            return [.skipped(path: arcname, reason: "could not parse source timing")]
        }
        // A login is a jamf-cli profile name, often the organisation's and not always a
        // workspace name: the field gets its own placeholder, and the name is also a seed for
        // the run logs (`SourceTimingService.loginForms`).
        if let redactor {
            for index in record.commands.indices {
                record.commands[index].login = record.commands[index].login.map {
                    redactor.placeholderText(for: $0, category: "login")
                }
            }
        }
        guard let obj = try? JSONSerialization.jsonObject(
            with: SourceTiming.encoder().encode(record)) else {
            return [.skipped(path: arcname, reason: "could not parse source timing")]
        }
        let redacted = redactor?.redactJSON(obj) ?? obj
        guard let out = try? JSONSerialization.checkedData(
            withJSONObject: redacted,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
            (try? writeData(out, to: staging.appendingPathComponent(arcname))) != nil else {
            return [.skipped(path: arcname, reason: "could not stage source timing")]
        }
        return [.file(path: arcname, size: out.count, redacted: redactor != nil)]
    }

    /// The per-Mac `legacy-cleanup.log`, when there is one, through the same chain as a shared
    /// log (`LogRedactor.redactedForSharing`), seeded with every profile jamf-cli lists and this
    /// bundle's own, each with its IDs and hosts, and so every local workspace name.
    private static func collectLegacyCleanupLog(
        sources: Sources, into staging: URL, redact: Bool
    ) -> [ManifestEntry] {
        guard let url = sources.legacyCleanupLog,
              FileManager.default.fileExists(atPath: url.path) else { return [] }
        let arcname = LegacyResidueLog.fileName
        let seeded: ((Data) -> String)? = redact ? { read in
            var seeds = sources.macProfiles
            if !sources.cliProfile.isEmpty {
                seeds[sources.cliProfile] = ProfileSeeds(
                    scopeIDs: sources.scopeIDs, serverHosts: sources.serverHosts)
            }
            return LogRedactor.redactedForSharing(
                hidingLegacyLabelProfiles(in: String(decoding: read, as: UTF8.self)),
                profiles: seeds.keys.sorted(),
                scopeIDs: { seeds[$0]?.scopeIDs ?? [] },
                serverHosts: { seeds[$0]?.serverHosts ?? [] })
        } : nil
        guard let tail = try? BoundedFile.redactedTail(
            url, limit: 5 * 1024 * 1024, redact: seeded)
        else { return [.skipped(path: arcname, reason: "could not read log")] }
        var content = String(decoding: tail.data, as: UTF8.self)
        if tail.truncated { content = BoundedFile.cutNotice + "\n" + content }
        guard (try? writeText(content, to: staging.appendingPathComponent(arcname))) != nil else {
            return [.skipped(path: arcname, reason: "could not stage log")]
        }
        return [.file(path: arcname, size: content.utf8.count, redacted: redact)]
    }

    /// The pre-2.8 labels the cleanup log names (`<prefix>.<profile>.<slug>`) embed the profile
    /// name, which no seed covers for a profile jamf-cli no longer lists or one under 4
    /// characters. `multi` and `tick` are the labels with no profile part.
    static func hidingLegacyLabelProfiles(in text: String) -> String {
        let prefix = NSRegularExpression.escapedPattern(for: LaunchAgentWriter.labelPrefix)
        let pattern = RedactionScan.compiled(
            "(\(prefix)\\.)(?!(?:multi|tick)(?![A-Za-z0-9_%-]))[A-Za-z0-9_%-]+")
        return RedactionScan.replacing(pattern, in: text, withTemplate: "$1workspace-redacted")
    }

    // MARK: - Collectors

    static func collectLogs(
        from logsDir: URL, into staging: URL, redactor: DiagnosticRedactor?,
        days: Int, now: Date
    ) -> [ManifestEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] =
            [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: logsDir, includingPropertiesForKeys: keys) else {
            return []
        }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var urls: [URL] = []
        for case let url as URL in enumerator { urls.append(url) }
        urls.sort { $0.path < $1.path }
        var entries: [ManifestEntry] = []
        var taken = TakenNames()
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }
            guard values?.isRegularFile == true else { continue }
            if let mtime = values?.contentModificationDate, mtime < cutoff { continue }
            let relative = relativePath(of: url, under: logsDir)
            let arcname = unused("logs/" + relative.split(separator: "/")
                .map { entryName(String($0), redactor: redactor) }.joined(separator: "/"),
                in: &taken)
            // The tail of a log past the limit, as Run History reads it, not a skipped file.
            // Same chain as LogRedactor.redactedForSharing, so shared and bundled logs match.
            let chain: ((Data) -> String)? = redactor.map { redactor in
                { read in
                    redactor.redactText(LogRedactor.redact(String(decoding: read, as: UTF8.self)))
                }
            }
            guard let tail = try? BoundedFile.redactedTail(
                url, limit: 5 * 1024 * 1024, redact: chain)
            else {
                entries.append(.skipped(path: arcname, reason: "could not read log"))
                continue
            }
            var content = String(decoding: tail.data, as: UTF8.self)
            if tail.truncated { content = BoundedFile.cutNotice + "\n" + content }
            if (try? writeText(content, to: staging.appendingPathComponent(arcname))) == nil {
                entries.append(.skipped(path: arcname, reason: "could not stage log"))
                continue
            }
            entries.append(
                .file(path: arcname, size: content.utf8.count, redacted: redactor != nil))
        }
        return entries
    }

    private static func collectSummaries(
        from summariesDir: URL, into staging: URL, redactor: DiagnosticRedactor?, limit: Int
    ) -> [ManifestEntry] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let contents = try? fm.contentsOfDirectory(
            at: summariesDir, includingPropertiesForKeys: keys) else { return [] }
        let selectable = contents
            .filter { $0.lastPathComponent.hasPrefix("summary_")
                && $0.pathExtension.lowercased() == "json" }
            .filter(FileManager.isSelectableSnapshot)
        let summaries = FileManager.sortedBySnapshotAge(selectable, newestFirst: true) { $0 }
            .prefix(limit)
        var entries: [ManifestEntry] = []
        var taken = TakenNames()
        for url in summaries {
            let arcname = unused(
                "summaries/" + entryName(url.lastPathComponent, redactor: redactor), in: &taken)
            if isSymlink(url) {
                entries.append(.skipped(path: arcname, reason: "symlink — skipped"))
                continue
            }
            guard let data = BoundedFile.readLogged(
                    url, limit: SummaryJSONParser.maxSummaryFileBytes, record: false),
                  let obj = try? JSONSerialization.jsonObject(with: data) else {
                entries.append(.skipped(path: arcname, reason: "could not parse summary"))
                continue
            }
            let redacted = redactor?.redactJSON(obj) ?? obj
            guard let out = try? JSONSerialization.checkedData(
                withJSONObject: redacted, options: [.prettyPrinted, .sortedKeys]),
                (try? writeData(out, to: staging.appendingPathComponent(arcname))) != nil else {
                entries.append(.skipped(path: arcname, reason: "could not stage summary"))
                continue
            }
            // size omitted to match the Python summaries manifest entry, which
            // records only path + redacted.
            entries.append(ManifestEntry(
                path: arcname, size: nil, redacted: redactor != nil, skipped: nil, reason: nil))
        }
        return entries
    }

    private static func collectConfig(
        from configURL: URL, into staging: URL, redactor: DiagnosticRedactor?
    ) throws -> [ManifestEntry] {
        // `isPresent` is an `lstat`: a dangling link is listed as skipped, not left out.
        guard ConfigLoader.isPresent(configURL) else { return [] }
        if isSymlink(configURL) {
            return [.skipped(path: "config.yaml", reason: "symlink — skipped")]
        }
        // No-follow as well: the check above and this read are two steps, and a second hard link
        // is a way to another file's text that `isSymlink` does not see. These bytes go in a
        // bundle.
        guard let data = try? ConfigLoader.readData(at: configURL, followSymlinks: false) else {
            return [.skipped(path: "config.yaml", reason: "could not read config")]
        }
        var content = String(decoding: data, as: UTF8.self)
        if let redactor {
            // Comments are free text no pattern can find, so none are staged.
            content = YAMLCodec.removingComments(from: content)
            content = try redactingExceptionText(in: content, with: redactor)
            content = redactor.redactText(reducingFreeText(in: content))
        }
        try writeText(content, to: staging.appendingPathComponent("config.yaml"))
        return [.file(path: "config.yaml", size: content.utf8.count, redacted: redactor != nil)]
    }

    /// The `exceptions[]` fields an admin types as free text, with the category whose
    /// placeholder replaces each: a person's name, a justification and the two labels an admin
    /// invents (the entry's id and the finding it links to).
    private static let exceptionTextFields = [
        ("signed_off_by", "user"), ("description", "org"), ("id", "org"), ("linked_finding", "org"),
    ]

    /// Replaces those fields in each entry of every `exceptions` block with the redactor's
    /// placeholders: an earlier copy of a repeated key too, which the app does not read but the
    /// file still holds. Parsed with `YAMLCodec`, as the app reads the file, so a flow mapping or
    /// a block value is covered too. Only a block with something to replace is re-emitted (its
    /// quoting is normalized); every other line stays as written, and a file with nothing to
    /// replace comes back unchanged.
    static func redactingExceptionText(
        in yaml: String, with redactor: DiagnosticRedactor
    ) throws -> String {
        guard let document = try? YAMLCodec.decode(yaml) else {
            AppLogger.collect.warning(
                "DiagnosticBundle: config.yaml is not a mapping; exception text not replaced")
            return yaml
        }
        let lines = document.originalText.components(separatedBy: .newlines)
        // One forward pass: the ranges are in line order and do not overlap, and a
        // `replaceSubrange` per copy would shift the rest of the file each time.
        var out: [String] = []
        var next = 0
        var changed = false
        for range in YAMLCodec.topLevelBlockRanges(
            of: "exceptions", in: lines, endingAtNames: true) {
            let block = lines[range].joined(separator: "\n")
            guard let edited = try redactingExceptionBlock(block, with: redactor) else { continue }
            out += lines[next..<range.lowerBound]
            out += edited
            next = range.upperBound
            changed = true
        }
        out += lines[next...]
        return changed ? out.joined(separator: "\n") : yaml
    }

    /// Keys whose text is a fixed vocabulary (a provider, a level, a mode, a kind), kept as
    /// written; so are the values under `security_policy.controls`.
    static let vocabularyKeys: Set<String> = [
        "provider", "detail", "mode", "type", "tier", "level", "when", "metric", "factor",
        "stale_basis", "collect_skip", "collect_opt_in", "filevault_off_hardware_encrypted",
    ]

    /// config.yaml as the app reads it, with every string replaced by `<string N chars>` except
    /// numbers, `yyyy-MM-dd` dates, yes/no/on/off and short vocabulary values (`vocabularyKeys`): sheet, EA,
    /// agent, profile and folder names are free text no pattern can find. Keys, booleans and
    /// numbers stay. Written afresh from the parse, so every copy of a repeated key is covered
    /// and a line the reader skipped is not staged; a file that does not parse is not staged.
    static func reducingFreeText(in yaml: String) -> String {
        guard let document = try? YAMLCodec.decode(yaml),
              case .mapping(let root) = document.root else {
            return "# config.yaml could not be read as a mapping; not included\n"
        }
        let reduced = YAMLCodec.YAMLMapping(entries: root.entries.map {
            .init(key: $0.key, value: reducing($0.value, key: $0.key, parent: nil))
        })
        var fresh = YAMLCodec.emptyDocument()
        fresh.root = .mapping(reduced)
        let keys = Set(reduced.entries.map(\.key))
        return (try? YAMLCodec.encode(fresh, replacingTopLevelKeys: keys)) ?? ""
    }

    private static func reducing(
        _ value: YAMLCodec.YAMLValue, key: String, parent: String?
    ) -> YAMLCodec.YAMLValue {
        switch value {
        case .mapping(let mapping):
            return .mapping(.init(entries: mapping.entries.map {
                .init(key: $0.key, value: reducing($0.value, key: $0.key, parent: key))
            }))
        case .sequence(let items):
            return .sequence(items.map { reducing($0, key: key, parent: parent) })
        case .scalar(let scalar) where parent == "exceptions"
            && exceptionTextFields.contains(where: { $0.0 == key }):
            // Hidden here as well as in `redactingExceptionText`.
            guard let text = scalarText(scalar), !text.isEmpty else { return value }
            return .scalar(.string("<string \(text.count) chars>"))
        case .scalar(.string(let text)):
            let vocabulary = vocabularyKeys.contains(key) || parent == "controls"
            return .scalar(.string(keepsText(text, vocabulary: vocabulary)
                ? text : "<string \(text.count) chars>"))
        case .scalar:
            return value
        }
    }

    private static func keepsText(_ text: String, vocabulary: Bool) -> Bool {
        // `yes`, `on` and the rest reach here as text; `allow_absolute_paths` reads them as on.
        if text.isEmpty || ["yes", "no", "on", "off"].contains(text.lowercased()) { return true }
        if text.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
            || text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil {
            return true
        }
        return vocabulary
            && text.range(of: #"^[A-Za-z0-9_.-][A-Za-z0-9 _.-]{0,31}$"#, options: .regularExpression)
                != nil
    }

    /// The lines of one `exceptions:` block with its free text replaced, nil when it has none.
    private static func redactingExceptionBlock(
        _ block: String, with redactor: DiagnosticRedactor
    ) throws -> [String]? {
        guard let document = try? YAMLCodec.decode(block),
              case .mapping(var root) = document.root,
              case .sequence(let entries)? = root.value(for: "exceptions") else { return nil }
        var replaced = false
        let redacted = entries.map { entry -> YAMLCodec.YAMLValue in
            guard case .mapping(var fields) = entry else { return entry }
            for (key, category) in exceptionTextFields {
                guard case .scalar(let scalar)? = fields.value(for: key),
                      let text = scalarText(scalar) else { continue }
                let placeholder = redactor.placeholderText(for: text, category: category)
                if placeholder != text {
                    fields.set(key, value: .scalar(.string(placeholder)))
                    replaced = true
                }
            }
            return .mapping(fields)
        }
        guard replaced else { return nil }
        root.set("exceptions", value: .sequence(redacted))
        var edited = document
        edited.root = .mapping(root)
        let text = try YAMLCodec.encode(edited, replacingTopLevelKeys: ["exceptions"])
        return String(text.dropLast(text.hasSuffix("\n") ? 1 : 0)).components(separatedBy: "\n")
    }

    private static func scalarText(_ scalar: YAMLCodec.YAMLScalar) -> String? {
        switch scalar {
        case .string(let text): text
        case .int(let value): String(value)
        case .bool(let value): String(value)
        case .null: nil
        }
    }

    private static func collectWorkspaceTree(
        root: URL, name: String, into staging: URL, redactor: DiagnosticRedactor?
    ) throws -> [ManifestEntry] {
        var content = buildWorkspaceTree(root: root, name: name, maxDepth: 3, redactor: redactor)
        if let redactor { content = redactor.redactText(content) }
        try writeText(content, to: staging.appendingPathComponent("workspace_tree.txt"))
        return [.file(
            path: "workspace_tree.txt", size: content.utf8.count, redacted: redactor != nil)]
    }

    private static func collectVersions(
        into staging: URL, redactor: DiagnosticRedactor?
    ) throws -> [ManifestEntry] {
        // Swift-native version keys: the Python keys `python_version`/`platform`
        // have no meaning here (no bundled interpreter), so they're replaced
        // with honest `app_version`/`os_version` rather than phantom fields.
        let versions: [String: Any] = [
            "jamf_cli_version": jamfCLIVersion(),
            "app_version": appVersion(),
            "os_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "bundle_schema_version": schemaVersion,
        ]
        let redacted = redactor?.redactJSON(versions) ?? versions
        let data = try JSONSerialization.checkedData(
            withJSONObject: redacted, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: staging.appendingPathComponent("versions.json"))
        return [ManifestEntry(
            path: "versions.json", size: data.count, redacted: nil, skipped: nil, reason: nil)]
    }

    /// Run `jamf-cli doctor` for `cliProfile` and stage the redacted JSON as
    /// `doctor.json`. Mirrors `collectVersions`' no-injection live-run pattern:
    /// jamf-cli already fingerprints secrets and reports env state, so the only
    /// PII is the server hostname — stripped by the redactor (it walks the
    /// decoded JSON's string values through `redactText`). Returns `[]` (no
    /// entry) when no profile is configured, the binary is absent, or the run
    /// fails — a diagnostic bundle should never fail on its own optional probe.
    static func collectDoctor(
        cliProfile: String, into staging: URL, redactor: DiagnosticRedactor?,
        binary: URL? = ExecutableLocator.locate("jamf-cli")
    ) -> [ManifestEntry] {
        guard !cliProfile.isEmpty, ProfileService.isValid(cliProfile) else { return [] }
        guard let binary else { return [] }
        if CLIBridge.codesignGate(executable: binary, onLine: CLIBridge.noOpOnLine) != nil {
            return []
        }
        // The probe drains both pipes while the child runs; nil is a launch failure or timeout.
        guard let result = JamfCLIProbe.run(
            executable: binary, arguments: CLICommand.proDoctor(profile: cliProfile).argv,
            timeout: 15), result.exitCode == 0 else { return [] }
        return stageDoctorJSON(result.stdout, into: staging, redactor: redactor)
    }

    /// Pure: parse `doctor` JSON, redact it, and write `doctor.json`. Split from
    /// the live run so redaction is unit-testable with a fixture. Returns a
    /// `.skipped` entry when the bytes aren't valid JSON.
    static func stageDoctorJSON(
        _ data: Data, into staging: URL, redactor: DiagnosticRedactor?
    ) -> [ManifestEntry] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            return [.skipped(path: "doctor.json", reason: "could not parse doctor output")]
        }
        let redacted = redactor?.redactJSON(obj) ?? obj
        guard let out = try? JSONSerialization.checkedData(
            withJSONObject: redacted, options: [.prettyPrinted, .sortedKeys]),
            (try? writeData(out, to: staging.appendingPathComponent("doctor.json"))) != nil else {
            return [.skipped(path: "doctor.json", reason: "could not stage doctor output")]
        }
        return [.file(path: "doctor.json", size: out.count, redacted: redactor != nil)]
    }

    // MARK: - Manifest + archive

    private static func buildManifest(
        entries: [ManifestEntry], sources: Sources, options: DiagnosticBundleOptions,
        redactor: DiagnosticRedactor?, now: Date
    ) -> [String: Any] {
        var policy: [String: Any] = ["enabled": redactor != nil]
        if let redactor {
            policy.merge(redactor.policy()) { _, new in new }
        }
        var manifest: [String: Any] = [
            "schema_version": schemaVersion,
            "generated_at": iso8601(now),
            "workspace": redactor?.redactWorkspaceNames(in: sources.workspaceName)
                ?? sources.workspaceName,
            "log_lookback_days": options.logLookbackDays,
            "summary_limit": options.summaryLimit,
            "redaction_policy": policy,
            "files": entries.map { $0.asDict() },
        ]
        if redactor != nil, LogRedactor.gapSoFar {
            manifest["notes"] = [LogRedactor.gapWarning]
        }
        return manifest
    }

    private static func archive(staging: URL, to zipURL: URL) throws {
        // `ditto -c -k` makes a PKZip; without `--keepParent` the staging dir's
        // *contents* land at the archive root (logs/, summaries/, …). --norsrc
        // /--noextattr suppress AppleDouble (`._*`) and `__MACOSX` entries.
        let result = JamfCLIInstaller.runProcessSync(
            executable: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: ["-c", "-k", "--norsrc", "--noextattr", staging.path, zipURL.path],
            // Scrubbed like every other spawn: no DYLD_INSERT_LIBRARIES et al. inherited.
            environment: CLIBridge.environmentForJamfCLI(),
            timeout: 30)
        if result.timedOut {
            throw DiagnosticBundleError.archiveFailed("ditto did not finish within 30 s")
        }
        guard result.exitCode == 0 else {
            throw DiagnosticBundleError.archiveFailed(
                result.stderr.isEmpty ? "ditto exit \(result.exitCode)" : result.stderr)
        }
    }

    // MARK: - Helpers

    private static func makeRedactor(_ options: DiagnosticBundleOptions) -> DiagnosticRedactor {
        DiagnosticRedactor(
            redactHostnames: options.redactHostnames,
            redactSerials: options.redactSerials,
            redactEmails: options.redactEmails,
            redactDeviceNames: options.redactDeviceNames,
            redactUsernames: options.redactUsernames)
    }

    private static func writeText(_ content: String, to url: URL) throws {
        try writeData(Data(content.utf8), to: url)
    }

    /// Write `data`, creating intermediate directories first. `Data.write(to:)`
    /// does not create parents, so staged subdirs (logs/, summaries/) must be
    /// made here or the write fails.
    private static func writeData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// `name`, or `name-2`, `name-3`, ... when an entry already has it (the staging volume may
    /// ignore case): two names whose secrets redact to one word must not overwrite each other.
    private static func unused(_ name: String, in taken: inout TakenNames) -> String {
        let parts = name.split(separator: "/").map(String.init)
        var path = ""
        for (index, part) in parts.enumerated() {
            let leaf = index == parts.count - 1
            var candidate = path + part
            var number = 1
            while taken.files.contains(candidate.lowercased())
                || (leaf && taken.folders.contains(candidate.lowercased()))
            {
                number += 1
                candidate = "\(path)\(part)-\(number)"
            }
            if leaf {
                taken.files.insert(candidate.lowercased())
            } else {
                taken.folders.insert(candidate.lowercased())
            }
            path = candidate + "/"
        }
        return String(path.dropLast())
    }

    /// The entry names a bundle holds so far, files and the folders above them, case-folded: two
    /// raw names that redact alike must not take one place as a file and as a folder.
    private struct TakenNames {
        var files: Set<String> = []
        var folders: Set<String> = []
    }

    /// A data-folder name as a redacted bundle's entry and manifest carry it: one placeholder for
    /// a name with a hidden character (see `treeName`), else the name through the text rules.
    private static func entryName(_ name: String, redactor: DiagnosticRedactor?) -> String {
        guard let redactor else { return name }
        if ConfigSchema.hasHiddenCharacters(name) {
            return redactor.placeholderText(for: name, category: "file")
        }
        return redactor.redactText(name)
    }

    private static func relativePath(of url: URL, under base: URL) -> String {
        let basePath = base.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        if fullPath.hasPrefix(basePath + "/") {
            return String(fullPath.dropFirst(basePath.count + 1))
        }
        return url.lastPathComponent
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }

    /// True when `url` is itself a symlink. Collectors skip symlinks so a planted
    /// link cannot pull an out-of-workspace file into the shared bundle. Uses
    /// `attributesOfItem` (lstat — never follows) so it is reliable on a freshly
    /// constructed URL; `URL.resourceValues(.isSymbolicLinkKey)` follows the link
    /// unless the value was pre-fetched by a directory enumerator.
    private static func isSymlink(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// Build a depth-capped indented tree. Line 1 is the workspace basename
    /// only — never an absolute path. Files are sorted; dirs sorted for
    /// determinism. Mirrors the Python `_bundle_collect_workspace_tree` shape.
    static func buildWorkspaceTree(
        root: URL, name: String, maxDepth: Int, redactor: DiagnosticRedactor? = nil
    ) -> String {
        var lines = ["\(name)/"]
        walkTree(root, depth: 0, maxDepth: maxDepth, lines: &lines, redactor: redactor)
        return lines.joined(separator: "\n")
    }

    /// A name from the data folder, which another Mac writes, as one line: a break in it would
    /// otherwise start a forged line in the tree. A name with a break, or another character
    /// `fullDisplayText` removes, is one placeholder when the bundle is redacted: a rule run on the
    /// name as written takes the character for a boundary and redacts part of a token, and
    /// dropping the character then joins the rest back on (`token=abcdefgh\nijklmnop`). Any
    /// other name is left for the pass over the whole tree.
    private static func treeName(_ name: String, redactor: DiagnosticRedactor?) -> String {
        if let redactor, ConfigSchema.hasHiddenCharacters(name) {
            return redactor.placeholderText(for: name, category: "file")
        }
        return ConfigSchema.fullDisplayText(name).text
    }

    private static func walkTree(
        _ dir: URL, depth: Int, maxDepth: Int, lines: inout [String],
        redactor: DiagnosticRedactor?
    ) {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        // lstat, so a symlinked folder is listed by name and never walked.
        let isDir: (URL) -> Bool = {
            var info = stat()
            return lstat($0.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
        }
        let dirs = contents.filter(isDir).sorted { $0.lastPathComponent < $1.lastPathComponent }
        let files = contents.filter { !isDir($0) }
            .map { $0.lastPathComponent }.sorted()
        for file in files {
            lines.append(
                String(repeating: "  ", count: depth + 1) + treeName(file, redactor: redactor))
        }
        for child in dirs {
            let childDepth = depth + 1
            if childDepth > maxDepth { continue }
            lines.append(String(repeating: "  ", count: childDepth)
                + treeName(child.lastPathComponent, redactor: redactor) + "/")
            // A CSV folder's file names are EA names, which the config reduction removes.
            if ReportLibrary.isCSVFolder(child) {
                let count = (try? FileManager.default.contentsOfDirectory(atPath: child.path).count) ?? 0
                lines.append(String(repeating: "  ", count: childDepth + 1) + "\(count) files")
                continue
            }
            walkTree(
                child, depth: childDepth, maxDepth: maxDepth, lines: &lines, redactor: redactor)
        }
    }

    // The default is the locator every CLIBridge spawn uses, so the canonical binary is
    // found (Homebrew cellar symlinks, custom PATH installs) rather than a hard-coded path.
    static func jamfCLIVersion(
        binary: URL? = ExecutableLocator.locate("jamf-cli")
    ) -> String {
        guard let binary else {
            return "not installed"
        }
        // Apply the codesign gate before running the binary, mirroring
        // JamfCLIInstaller.installedVersion(at:). On gate failure, omit the
        // version — running an untrusted binary for a diagnostic bundle is not
        // worth the security risk.
        if CLIBridge.codesignGate(executable: binary, onLine: CLIBridge.noOpOnLine) != nil {
            return "unavailable (codesign gate rejected binary)"
        }
        guard let result = JamfCLIProbe.run(
            executable: binary, arguments: JamfCLIProbe.versionArguments, timeout: 10) else {
            return "unavailable (did not run)"
        }
        guard result.exitCode == 0 else { return "unavailable (exit \(result.exitCode))" }
        let out = String(decoding: result.stdout, as: UTF8.self)
        let text = out.isEmpty ? String(decoding: result.stderr, as: UTF8.self) : out
        if let first = text.split(separator: "\n").first {
            return first.trimmingCharacters(in: .whitespaces)
        }
        return "unavailable"
    }

    private static func appVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] == nil
            ? "unknown" : AppVersionState.displayVersion
    }

    private static func slug(_ profile: String) -> String {
        let lower = profile.lowercased()
        guard !lower.isEmpty else { return "default" }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        var result = ""
        var lastDash = false
        for char in lower {
            if allowed.contains(char) {
                result.append(char)
                lastDash = false
            } else if !lastDash {
                result.append("-")
                lastDash = true
            }
        }
        return result.isEmpty ? "default" : result
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.string(from: date)
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601Time.string(date)
    }
}
