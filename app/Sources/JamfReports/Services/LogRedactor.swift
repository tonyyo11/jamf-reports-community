import Foundation
import os

/// Redacts credential patterns from free-text log lines before they leave the host
/// (clipboard exports, on-disk exports, UI display).
///
/// `redact` is the secret-only tier used for display — PII patterns (hostnames/serials/emails)
/// are out of scope there because jamf-cli output rarely contains raw PII and the
/// false-positive cost on log noise is high. Text that leaves the host goes through
/// `redactedForSharing`, which adds the diagnostic bundle's PII and scope-ID pass.
///
/// Patterns (always on):
/// - OAuth `client_secret` in YAML or JSON form
/// - OAuth `client_id` (long-form values: UUID or 16+ char opaque)
/// - Bearer tokens in HTTP-like contexts
/// - JWTs (three base64url segments separated by dots, starting with `eyJ`)
/// - `access_token` / `refresh_token` JSON shapes
/// - Generic `password` field values
/// - HTTP Basic auth headers (`Authorization: Basic <base64>`)
/// - Webhook URLs in `webhook_url` config keys (Teams / Slack / generic)
/// - Generic `api_key` / `apikey` field values
///
/// Replacement templates preserve surrounding quotes/markers so the redacted
/// output stays valid YAML/JSON for downstream tooling.
enum LogRedactor {

    // MARK: - Patterns

    /// Hosts a Teams, Power Automate or Slack incoming webhook is served from, as host regexes
    /// (no scheme, port or path), paired with the path the secret follows. One list: the
    /// redaction patterns below and Config Doctor's known-host check both read it.
    static let notifyWebhookHosts: [(host: String, path: String)] = [
        (#"hooks\.slack\.com"#, "/services"),
        // The retired Teams connector: outlook.office.com/webhook/<tenant>@<tenant>/... .
        (#"outlook\.office(?:365)?\.com"#, "/webhook"),
        (#"[A-Za-z0-9.\-]+\.webhook\.office\.com"#, "/"),
        (#"[A-Za-z0-9.\-]+\.logic\.azure\.(?:com|us)"#, "/"),
        // Power Platform trigger hosts: commercial, GCC (`api.gov.powerplatform.microsoft.us`),
        // GCC High (`api.high.…`) and DoD (`api.appsplatform.us`).
        (#"[A-Za-z0-9.\-]+\.api\.powerplatform\.(?:com|us)"#, "/"),
        (#"[A-Za-z0-9.\-]+\.api\.(?:gov|high)\.powerplatform\.microsoft\.us"#, "/"),
        (#"[A-Za-z0-9.\-]+\.api\.appsplatform\.us"#, "/"),
    ]

    /// True when `host` (no port) is one of `notifyWebhookHosts`.
    static func isKnownNotifyWebhookHost(_ host: String) -> Bool {
        notifyWebhookHosts.contains {
            host.range(of: "^" + $0.host + "$", options: [.regularExpression, .caseInsensitive])
                != nil
        }
    }

    /// Incoming-webhook endpoints, as `https?://` URL patterns: `notifyWebhookHosts` and Discord.
    /// Shared with `DiagnosticRedactor`; a host added there reaches both, so the two cannot drift.
    static let webhookURLPatterns: [String] = (
        notifyWebhookHosts.map { $0.host + #"(?::\d+)?"# + $0.path }
            + [#"(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks"#]
    ).map { #"https?://"# + $0 + #"[^\s"',}]*"# }

    /// A `sig=` query value: the signature a Workflows trigger or an Azure SAS URL is signed with.
    static let signatureQueryPattern = #"([?&]sig=)[^\s&"',}]+"#
    static let signatureQueryTemplate = "$1REDACTED_SIG"

    private struct Pattern {
        let regex: NSRegularExpression
        let template: String
    }

    /// Build the compiled pattern table once at first use. Crashes on regex syntax
    /// error are caught up-front during XCTest and surfaced as test failures.
    private static let patterns: [Pattern] = {
        var built: [Pattern] = []

        // OAuth client_secret in YAML or JSON form. The optional `["']?` after the
        // key name catches the JSON shape `"client_secret": "value"`. Min 8 chars
        // on the value to avoid matching example placeholders like `client_secret: x`.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(client_secret["']?[\s]*[:=][\s]*["']?)"#
                    + #"([^"'\s,\}]{8}[^"'\s,\}]*)(["']?)"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_CLIENT_SECRET$3"
        ))

        // OAuth client_id — UUID (36 chars) or 16+ char opaque token. Shorter
        // values are not redacted to avoid eating example values like `client_id: dev`.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(client_id["']?[\s]*[:=][\s]*["']?)"#
                    + #"([A-Fa-f0-9\-]{20}[A-Fa-f0-9\-]*|[A-Za-z0-9_\-]{16,64})(["']?)"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_CLIENT_ID$3"
        ))

        // Bearer tokens in HTTP-like contexts (Authorization headers, log echoes).
        // 20-char floor mirrors the Python pattern.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(Bearer[\s]+)[A-Za-z0-9._\-+/=]{20}[A-Za-z0-9._\-+/=]*"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_BEARER"
        ))

        // JWTs — three base64url segments separated by dots, starting with `eyJ`.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"\beyJ[A-Za-z0-9_\-]{10}[A-Za-z0-9_\-]*\."#
                    + #"[A-Za-z0-9_\-]{10}[A-Za-z0-9_\-]*\.[A-Za-z0-9_\-]{10}[A-Za-z0-9_\-]*\b"#,
                options: []
            ),
            template: "REDACTED_JWT"
        ))

        // OAuth token-response JSON shapes.
        // YAML form intentionally excluded — jamf-cli emits tokens only in JSON
        // API responses, not in YAML config echoes.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"("access_token"[\s]*:[\s]*")[^"]+(")"#,
                options: []
            ),
            template: "$1REDACTED_ACCESS_TOKEN$2"
        ))
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"("refresh_token"[\s]*:[\s]*")[^"]+(")"#,
                options: []
            ),
            template: "$1REDACTED_REFRESH_TOKEN$2"
        ))

        // HTTP Basic auth headers (mirrors Python LogRedactor S-1 pattern).
        // 16-char floor on the base64 payload guards against eating
        // example values like `Authorization: Basic short`.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(Authorization:[\s]+Basic[\s]+)[A-Za-z0-9+/=]{16}[A-Za-z0-9+/=]*"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_BASIC"
        ))

        // Webhook URLs in YAML/JSON — Microsoft Teams / Slack / generic
        // webhook_url config keys. Tenant identifiers travel in the path.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(webhook_url[\s]*[:=][\s]*["']?)(https?://[^\s"',}]+)(["']?)"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_WEBHOOK_URL$3"
        ))

        // A command line echoed whole (a log line, a `zsh -c` string) carries the URL after
        // `--notify` or `--notify=`, on any host the app is told to post to; the host
        // patterns below only know the usual ones.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(--notify(?:=|[\s]+)["']?)[^\s"']+"#, options: []),
            template: "$1REDACTED_WEBHOOK_URL"
        ))

        // The key-based rule above misses this app's own webhook: NotifyConfig
        // stores it at `notify.url`, i.e. a bare `url:`, not `webhook_url:`. An
        // incoming-webhook URL is a posting credential whose SECRET IS THE PATH,
        // so match the endpoint shape and drop the whole value.
        for pattern in webhookURLPatterns {
            built.append(Pattern(
                regex: try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                template: "REDACTED_WEBHOOK_URL"
            ))
        }

        // A signature query value survives where the host is not a known webhook host, such
        // as a URL cut short or echoed by a proxy.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: signatureQueryPattern, options: [.caseInsensitive]),
            template: signatureQueryTemplate
        ))

        // Password fields (generic; redact the value, keep the key). The optional
        // `["']?` after the key name catches the JSON shape `"password": "value"`.
        // One-char floor catches "password: x" as well as long values.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(password["']?[\s]*[:=][\s]*["']?)([^"'\s,\}]+)(["']?)"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_PASSWORD$3"
        ))

        // Generic API keys — covers both `api_key` and `apikey` spellings.
        // The Python `_SENSITIVE_JSON_KEYS` set already redacts these in JSON
        // walks; this pattern catches free-text occurrences in log lines that
        // echo a YAML config or HTTP header. 8-char floor mirrors client_secret.
        built.append(Pattern(
            regex: try! NSRegularExpression(
                pattern: #"(api_?key["']?[\s]*[:=][\s]*["']?)([^"'\s,\}]{8}[^"'\s,\}]*)(["']?)"#,
                options: [.caseInsensitive]
            ),
            template: "$1REDACTED_API_KEY$3"
        ))

        return built
    }()

    // MARK: - Public API

    /// The text for a clipboard copy or a saved export: `redact`, then the diagnostic bundle's
    /// `DiagnosticRedactor` seeded with `profile`'s tenant and environment IDs and its
    /// configured server, so the Jamf host (an on-prem one too) and the IDs jamf-cli echoes in
    /// its error lines ("Environment '<uuid>' not found") leave as placeholders. A nil `profile`
    /// seeds nothing (demo mode never reads a real config).
    static func redactedForSharing(
        _ text: String,
        profile: String?,
        scopeIDs: (String) -> [String] = { DiagnosticBundleService.scopeIDs(profile: $0) },
        serverHosts: (String) -> [String] = { DiagnosticBundleService.serverHosts(profile: $0) },
        localWorkspaces: () -> [String] = { localWorkspaceNameForms() },
        savedLogins: (String) -> [String] = { SourceTimingService.loginForms(profile: $0) }
    ) -> String {
        redactedForSharing(
            text, profiles: profile.map { [$0] } ?? [],
            scopeIDs: scopeIDs, serverHosts: serverHosts, localWorkspaces: localWorkspaces,
            savedLogins: savedLogins)
    }

    /// As above for a log that mixes several profiles' lines (the in-app buffer): every
    /// profile's IDs and server are seeded. A caller that masks many lines of one output hands
    /// the same `redactor`, so a name reads as one placeholder throughout (each redactor draws
    /// its own); `otherNames` and `otherHosts` are further names and hosts to hide, such as the
    /// other Macs of a shared workspace that a Config Doctor row prints, or the Jamf hosts of a
    /// run that seeds no profile. `extraScopeIDs` and `loginRules` are what such a run holds of
    /// the profile it prints, which it cannot pass as a profile without hiding the profile's own
    /// name: further scope IDs to hide, and further login rules to apply.
    static func redactedForSharing(
        _ text: String,
        profiles: [String],
        redactor: DiagnosticRedactor = DiagnosticRedactor(),
        otherNames: [String] = [],
        otherHosts: [String] = [],
        namesFirst: [String] = [],
        extraScopeIDs: [String] = [],
        scopeIDs: (String) -> [String] = { DiagnosticBundleService.scopeIDs(profile: $0) },
        serverHosts: (String) -> [String] = { DiagnosticBundleService.serverHosts(profile: $0) },
        localWorkspaces: () -> [String] = { localWorkspaceNameForms() },
        savedLogins: (String) -> [String] = { SourceTimingService.loginForms(profile: $0) },
        loginRules: [RunRecordLogins] = []
    ) -> String {
        // A workspace linked to another's folder shows that folder's logs: hide what either wrote.
        var seen = Set<String>()
        let profiles = profiles.flatMap(workspacesSharingFolder(with:))
            .filter { seen.insert($0).inserted }
        // Each seed call replaces the last, so hand over every profile's values at once.
        redactor.seedScopeIDs(profiles.flatMap(scopeIDs) + extraScopeIDs)
        redactor.seedServerHosts(profiles.flatMap(serverHosts) + otherHosts)
        redactor.seedWorkspaceNames(
            workspaceNameSeeds(
                profiles: profiles, localWorkspaces: localWorkspaces, savedLogins: savedLogins)
                + otherNames)
        redactor.seedLoginRules(profiles.map(RunRecordLogins.init(profile:)) + loginRules)
        // Names the caller knows are in the text go before the generic patterns, which would
        // otherwise cut one (a Mac named after its serial) in two; the pass after this one
        // keeps its place for every other name, so a workspace name still never splits a host.
        var staged = redact(redactor.cutSystemSentences(text, names: namesFirst))
        if !namesFirst.isEmpty {
            redactor.seedWorkspaceNames(namesFirst)
            staged = redactor.redactWorkspaceNames(in: staged)
            redactor.seedWorkspaceNames(
                workspaceNameSeeds(
                    profiles: profiles, localWorkspaces: localWorkspaces, savedLogins: savedLogins)
                    + otherNames)
        }
        return redactor.redactText(staged)
    }

    /// `profile` and every other workspace whose folder is the same folder on disk: a link makes
    /// one workspace read another's logs, so a share carries what either wrote.
    static func workspacesSharingFolder(with profile: String) -> [String] {
        guard let own = ProfileService.workspaceURL(for: profile)?.resolvingSymlinksInPath().path
        else { return [profile] }
        var seen: Set<String> = [profile]
        var sharing = [profile]
        for root in ProfileService.workspaceSearchRoots() {
            sharing += (listedEntries(of: root) ?? []).compactMap { entry -> String? in
                guard let name = ProfileName.name(fromPathComponent: entry.lastPathComponent),
                      ProfileService.isValid(name), entry.resolvingSymlinksInPath().path == own,
                      seen.insert(name).inserted else { return nil }
                return name
            }
        }
        return sharing
    }

    /// Set by `listedEntries` while a `noticingGaps` call runs.
    @TaskLocal private static var gapFound: OSAllocatedUnfairLock<Bool>?

    /// `work`'s value, and whether every workspaces folder and file that names something to hide
    /// could be read inside it. A publisher redacts inside this and says when one failed: Copy and Export (`SystemActions.warnOfSharingGap`), the
    /// bundle (manifest notes, Settings, the command line) and the webhook failure card.
    static func noticingGaps<T>(_ work: () throws -> T) rethrows -> (value: T, listed: Bool) {
        let outer = gapFound
        let found = OSAllocatedUnfairLock(initialState: outer?.withLock { $0 } ?? false)
        let value = try $gapFound.withValue(found) { try work() }
        let failed = found.withLock { $0 }
        if failed { outer?.withLock { $0 = true } }
        return (value, !failed)
    }

    /// Whether something has gone unread inside the enclosing `noticingGaps` so far.
    static var gapSoFar: Bool { gapFound?.withLock { $0 } ?? false }

    /// Something that names what to hide is there and could not be read, or was not all read.
    static func noteGap() { gapFound?.withLock { $0 = true } }

    private static let overNameLimit = OSAllocatedUnfairLock(initialState: false)

    /// Whether the last listing found more workspaces than have their names hidden: a gap with
    /// every folder read, so the note in place of the text says which it was.
    static var tooManyWorkspaces: Bool { overNameLimit.withLock { $0 } }

    /// Why names went unhidden, as the words after a colon. English, as what is stored and
    /// printed is.
    static var gapCause: String {
        tooManyWorkspaces ? "there are more than 200 workspaces"
            : "something that lists names to hide could not be read"
    }

    /// The warning beside output that may still name something.
    static var gapWarning: String {
        let cause = gapCause
        return cause.prefix(1).uppercased() + cause.dropFirst()
            + ", so some names may not be hidden."
    }

    /// `root`'s entries, nil when it cannot be listed.
    private static func listedEntries(
        of root: URL, options: FileManager.DirectoryEnumerationOptions = []
    ) -> [URL]? {
        do {
            return try ProfileService.rootEntries(of: root, options: options)
        } catch {
            // The default folder not made yet (a fresh install, no second folder) has no names
            // to hide. A chosen folder that is missing, a link to nothing, a file in its place
            // or a locked folder is a gap.
            if !ConfigLoader.isPresent(root), WorkspaceRootStore.isDefault(root) { return [] }
            noteGap()
            AppLogger.collect.warning(
                """
                redaction: workspaces folder not listed; other workspaces' names not added: \
                \(error.englishDescription, privacy: .private)
                """)
            return nil
        }
    }

    /// Every name a run log can carry for `profiles`, for `DiagnosticRedactor.seedWorkspaceNames`:
    /// each profile's name and logins (`profileNameForms`, a config.yaml the full decode rejects
    /// included), the logins its last Source timing result names (a login config.yaml no longer
    /// holds, or a short one) and every local workspace, since Config Doctor names another one in
    /// a run log.
    /// The bundle and `redactedForSharing` seed this list; a caller that redacts a run log's text
    /// any other way asks for it here, with no bundle state. No profile, no seeds.
    static func workspaceNameSeeds(
        profiles: [String], localWorkspaces: () -> [String] = { localWorkspaceNameForms() },
        savedLogins: (String) -> [String] = { SourceTimingService.loginForms(profile: $0) }
    ) -> [String] {
        profiles.flatMap { profileNameForms(of: $0) + savedLogins($0) }
            + (profiles.isEmpty ? [] : localWorkspaces())
    }

    /// Words run logs and their markers are made of; a workspace or host named one is not masked.
    static let commonLogWords: Set<String> = [
        "test", "demo", "dummy", "prod", "partial", "warn", "error", "info", "skip", "plan",
        "fail", "fatal", "debug", "ok",
        // The words most `[info]`, `[warn]` and `[partial]` lines are made of.
        "report", "reports", "failed", "failure", "collect", "collecting", "backup", "snapshot",
        // `config` ends its line: CLIHelpContractTests reads a line with a jamf-cli command word
        // and another quoted word after it as an argv.
        "snapshots", "skipped", "skipping", "profile", "workspace", "config",
        "output", "complete", "saved", "written",
    ]

    /// A name in each form text carries it: as typed, as a folder and a label write it, and as a
    /// message writes each of them, cut when long (`ConfigSchema.displayText`). Cleaning can
    /// leave a word the logs use, or too little to hide: that form is left out.
    static func writtenForms(of name: String) -> [String] {
        let forms = [name, ProfileName.pathComponent(name), ProfileName.labelComponent(name)]
        return forms + forms.map(ConfigSchema.displayText).filter {
            // Judged trimmed, as the pattern that hides it holds it.
            let word = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !forms.contains($0) && word.count >= 4
                && !commonLogWords.contains(word.lowercased())
        }
    }

    /// Every workspace folder under the workspaces roots, the current one and the default a
    /// moved one leaves behind, in its written forms.
    static func localWorkspaceNameForms() -> [String] {
        let folders = ProfileService.workspaceSearchRoots().flatMap {
            listedEntries(of: $0, options: [.skipsHiddenFiles]) ?? []
        }
        // Only a folder with a config.yaml is a workspace; a data folder is not a name to hide.
        // Other workspaces' names are hidden only from 4 characters, and never a word the logs
        // use themselves (`test`, `partial`, `warn`, ...), so such a workspace name does not mask
        // that word or a `[partial]` marker in every shared log; the run's own name keeps the
        // bundle's two-character rule. The scan is capped like the other folder listings.
        // `isPresent`: a folder that cannot be searched still counts, and its name hides.
        let workspaces = folders.filter {
            ConfigLoader.isPresent($0.appendingPathComponent("config.yaml"))
        }
        var seen = Set<String>()
        let names = workspaces
            .compactMap { ProfileName.name(fromPathComponent: $0.lastPathComponent) }
            .filter { seen.insert($0).inserted }  // one under both roots counts once
        let tooMany = names.count > 200
        overNameLimit.withLock { $0 = tooMany }
        if tooMany { noteGap() }
        return names.prefix(200)
            .filter { $0.count >= 4 && !commonLogWords.contains($0.lowercased()) }
            .flatMap(writtenForms(of:))
    }

    /// A profile's name and the logins its workspace names (`Acme-Protect`), each in its written
    /// forms: run logs and config.yaml carry all of them. A login name comes
    /// from a peer-writable file, so it gets the other-workspace rule: 4 characters, no log word.
    static func profileNameForms(
        of profile: String,
        environment: EnvironmentProfiles? = nil
    ) -> [String] {
        let environment = environment ?? EnvironmentProfiles.read(workspace: profile)
        // The MDM slot adds a seed only when it is not the workspace's own name
        // (`seedLogins`); `isValid` caps a login's length.
        let logins = environment.seedLogins(workspace: profile).filter {
            $0.count >= 4 && !commonLogWords.contains($0.lowercased()) && ProfileService.isValid($0)
        }
        // `output.file_prefix` is usually the organisation's name and starts every report name.
        // A shared workspace keeps the one this Mac pinned in the seed as well, while
        // config.yaml holds another or none.
        let pinned = SharedConfigPin.load(
            profile: profile,
            appSupport: AppSupport.resolved(home: FileManager.default.homeDirectoryForCurrentUser)
        )?.filePrefix ?? ""
        let prefixSeed = [ExportNaming.filePrefix(profile: profile), pinned]
            .filter(isSeedablePrefix)
        return ([profile] + logins).flatMap(writtenForms(of:)) + prefixSeed
    }

    /// The seed matches whole words in any case, so a prefix is kept out when it would mask
    /// ordinary text: under 4 characters, the default in any case (`JAMF` and "Jamf Pro"), one
    /// with no letter (a year or a date) or a word the logs are made of.
    private static func isSeedablePrefix(_ prefix: String) -> Bool {
        prefix.count >= 4 && prefix.contains(where: \.isLetter)
            && !commonLogWords.contains(prefix.lowercased())
            && prefix.lowercased() != ExportNaming.defaultFilePrefix
    }

    /// Where each rule of `redactedForSharing` for credentials finds a value in `text`, for a
    /// caller that hides other parts first: a line that has changed can lack the name a rule needs.
    /// `unread` is what a rule did not read.
    static func credentialParts(in text: String) -> (parts: [[NSRange]], unread: [NSRange]) {
        var unread: [NSRange] = []
        let rules = patterns.map(\.regex) + DiagnosticRedactor.secretPatterns.map(\.0)
            + [secondTokenPattern]
        let parts = rules.enumerated().map { index, regex in
            let scan = RedactionScan.matches(of: regex, in: text, rule: "credentialParts \(index)")
            if let part = scan.unread { unread.append(part) }
            return scan.found.map { match in
                // A rule keeps its first group if it has one, and its last where it has more.
                let last = match.numberOfRanges - 1
                let start = last > 0 ? NSMaxRange(match.range(at: 1)) : match.range.location
                let end = last > 1 ? match.range(at: last).location : NSMaxRange(match.range)
                return NSRange(location: start, length: end - start)
            }
        }
        return (parts, unread)
    }

    /// What the second set of rules takes behind the mark of the first one's bearer token.
    static let secondTokenPattern = RedactionScan.compiled(
        #"(Bearer[\s]+[A-Za-z0-9._\-+/=]{20}[A-Za-z0-9._\-+/=]*[\s]+)"#
            + #"[A-Za-z0-9._\-+/=]{20}[A-Za-z0-9._\-+/=]*"#,
        [.caseInsensitive])

    /// Apply all credential patterns to a single line of text. Returns the
    /// redacted line; preserves input if no pattern matches.
    static func redact(_ text: String) -> String {
        var out = text
        for (index, pattern) in patterns.enumerated() {
            out = RedactionScan.replacing(
                pattern.regex, in: out, withTemplate: pattern.template,
                rule: "LogRedactor.patterns \(index)")
        }
        return out
    }
}
