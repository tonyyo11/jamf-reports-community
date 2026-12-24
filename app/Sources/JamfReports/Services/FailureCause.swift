import Foundation
import Synchronization

/// jamf-cli's JSON error envelope. With `--output json` a failing command writes it to stdout
/// (`formatErrorTo`); `--no-hints` does not remove `hint`. It always writes `error`, so JSON
/// without that field is output, not a report.
struct JamfCLIErrorEnvelope: Decodable, Equatable, Sendable {
    let error: String
    let message: String?
    let hint: String?

    static func parse(_ data: Data) -> JamfCLIErrorEnvelope? {
        // On a failing exit the envelope comes after any data jamf-cli printed first.
        guard let payload = ReportEngine.jsonValues(in: data)?.last else { return nil }
        return try? JSONDecoder().decode(JamfCLIErrorEnvelope.self, from: payload)
    }
}

/// What jamf-cli's text says about one call, and the one precedence between the two signals it
/// can carry at once: a refused sign-in beats a network line, since a refusal proves the server
/// answered. Every place that reads either signal reads it here.
struct ConnectionSignals: Sendable, Equatable {
    /// jamf-cli itself reports that the server refused the sign-in. Other lines carry tenant
    /// names, so only the lines it starts as its own report and its error envelope count, and
    /// only in a form a refusal takes.
    private(set) var rejectedSignIn = false
    private var networkLine = false
    private var noAnswerLine = false

    /// The server could not be reached, and nothing says it refused the sign-in.
    var isOutage: Bool { networkLine && !rejectedSignIn }

    /// The same, or it took the connection and never answered. For a backup's second try alone: a
    /// collect keeps its timeout as the cause, which the hold after two in a row counts.
    var isOutageOrNoAnswer: Bool { (networkLine || noAnswerLine) && !rejectedSignIn }

    /// The starts of jamf-cli's own reports. Its fatal error has no `Error:` (1.40.0,
    /// commands/root.go), so the three a sign-in fails with are listed.
    private static let reportStarts = [
        "Error:", "WARNING:", "getting auth token:", "obtaining access token:",
        "authentication failed (HTTP 401):",
    ]

    /// One line jamf-cli printed.
    mutating func read(_ line: String) {
        note(line, ownReport: Self.reportStarts.contains { line.hasPrefix($0) })
    }

    /// Captured output, line by line.
    func reading(_ text: String) -> ConnectionSignals {
        var signals = self
        for line in text.split(whereSeparator: \.isNewline) { signals.read(String(line)) }
        return signals
    }

    /// jamf-cli's own error message: its envelope's, or the one error line a screen holds.
    func reading(message: String) -> ConnectionSignals {
        var signals = self
        signals.note(message, ownReport: true)
        return signals
    }

    /// A call's captured stdout: the error envelope's message when it is one, else its lines.
    func reading(_ output: Data) -> ConnectionSignals {
        guard let message = JamfCLIErrorEnvelope.parse(output)?.message else {
            return reading(String(decoding: output, as: UTF8.self))
        }
        return reading(message: message)
    }

    private mutating func note(_ text: String, ownReport: Bool) {
        if ownReport, FailureCause.mentionsRefusedCredentials(text) { rejectedSignIn = true }
        if FailureCause.mentionsUnreachableServer(text) { networkLine = true }
        if text.contains(FailureCause.noAnswerMarker) { noAnswerLine = true }
    }
}

/// Why one jamf-cli call failed (spec 2026-09-12 §9.2; first matching rule wins).
struct FailureCause: Codable, Equatable, Sendable {

    enum Kind: String, Codable, Sendable {
        /// Rule 1: the integration's scope level or ID does not match what was sent, no scope
        /// ID was sent, or the endpoint accepts another level than the one sent
        /// (`INVALID_REQUEST_CONTEXT_TYPE`).
        case scopeRejected
        /// Rule 2: the gateway does not know the environment ID.
        case unknownEnvironment
        /// Rule 3: blocked at the Jamf gateway edge; jamf-cli advises one cold retry.
        case edgeBlocked
        /// Rule 4: the command is outside what this connection's API serves.
        case notServed
        /// Rules 5–7: a missing permission or privilege.
        case missingPermission
        /// `pro report ddm-status` found no declaration data. jamf-cli skips refused device
        /// reports silently, so the environment has none or the permission is missing.
        case noDeclarationData
        /// `pro report update-status` found Managed Software Update Plans turned off in Jamf
        /// Pro: the plans endpoint answers 503 and jamf-cli exits 0 with no data.
        case softwareUpdatePlansOff
        /// `platform.compliance_benchmarks` lists titles and none of them can be collected: the
        /// tenant lists none of them, or each one is shared by two benchmarks or starts with
        /// "-". `names` holds the configured titles. Recorded by collect, never classified.
        case noConfiguredBenchmark
        /// The profile's URL is the retired `apigw.jamf.com` gateway, which jamf-cli refuses by
        /// name (exit 2) before sending a request.
        case retiredGateway
        /// The login keychain is locked (or unreachable in this session, such as over SSH or
        /// before login), so jamf-cli could not read the profile's `keychain:` credentials.
        case keychainLocked
        /// A server-health command exited 4: the feature (SSO, volume purchasing) is not set up on
        /// this Jamf Pro server, which is no failure and no missing privilege.
        case notConfiguredOnServer
        /// jamf-cli exited 0 with output this app cannot read (not JSON, or not the shape it
        /// reduces). Recorded by collect, never classified; a retry gets the same output.
        case unexpectedOutput
        /// jamf-cli could not reach the server: a DNS, connection or TLS error before any HTTP
        /// answer. jamf-cli exits 3 when that happens during the token exchange, so it is told
        /// apart from a rejected credential by its text.
        case serverUnreachable
        /// Rule 8: anything else; the exit-code handling that existed before applies.
        case other
    }

    /// Exit 0 with output this app cannot read; see `Kind.unexpectedOutput`.
    static let unexpectedOutput = FailureCause(kind: .unexpectedOutput, names: [], hint: nil, exitCode: 0)

    /// jamf-cli answered, but the Mac that collected could not write the snapshot (disk full, a folder
    /// it refuses). `.other` with a fixed hint, so the stored record has no new kind; the error's own
    /// text names a file, so it stays in the run log line and out of the record. A peer Mac on a
    /// shared workspace reads this record too, so the text names the collecting Mac, not "this Mac".
    static func snapshotNotWritten(exitCode: Int32) -> FailureCause {
        FailureCause(kind: .other, names: [], hint: snapshotNotWrittenHint, exitCode: exitCode)
    }

    static let snapshotNotWrittenHint =
        "The snapshot could not be written; the run log of the Mac that collected it has the reason."

    /// The one definition of "a snapshot write failed": the label and the banners read it.
    var isSnapshotNotWritten: Bool { kind == .other && hint == Self.snapshotNotWrittenHint }

    let kind: Kind
    /// Permission or privilege names parsed from the hint; empty when it names none.
    let names: [String]
    /// jamf-cli's hint, capped at `hintByteLimit`.
    let hint: String?
    let exitCode: Int32
    /// When the failure was recorded; set by `StateFileStore`.
    var recordedAt: Date? = nil
    /// True when jamf-cli gave up because the server never answered (`serverTimeoutMarker`).
    /// Optional so a record written by an earlier build still decodes.
    var serverTimedOut: Bool? = nil

    /// The call ended on a timeout: the app's own limit, or jamf-cli's wait for the server.
    var isTimeout: Bool { exitCode == CLIBridge.exitCodeTimedOut || serverTimedOut == true }

    static let hintByteLimit = 4_096
    /// jamf-cli's wording (1.32+) when a request got no response headers within its own limit,
    /// after it had shrunk the page size as far as it goes. It exits 1.
    static let serverTimeoutMarker = "the server did not answer in time"
    static var serverTimeoutHint: String {
        L("The server did not answer in time. Collect now tries again at once; after two timeouts in a row, automatic runs leave this source to the next day, and to the next week if it keeps timing out. To stop collecting it, turn it off in Data Sources.")
    }

    /// True for a failed call whose error envelope says the server never answered. Another try
    /// in the same run waits out the same limit, so `invokeWithRetry` skips it.
    /// `exit`, or the app's timeout code when jamf-cli gave up on a server that never answered:
    /// jamf-cli's own limit ends first, with exit 1, so a walk that counts only the app's
    /// timeout would wait out every item on a hung server.
    static func exitCountingServerTimeout(_ exit: Int32, stdout: Data) -> Int32 {
        exit != 0 && isServerTimeout(stdout: stdout) ? CLIBridge.exitCodeTimedOut : exit
    }

    static func isServerTimeout(stdout: Data) -> Bool {
        JamfCLIErrorEnvelope.parse(stdout)?.message?.contains(serverTimeoutMarker) == true
    }
    /// What jamf-cli prints on stderr when a command swallows a 403 and exits 0.
    static let forbiddenStderrMarker = "permission denied (HTTP 403)"
    /// `pro report blueprint-status` prints this and exits 0 when the environment has none.
    static let noBlueprintsStderrMarker = "No blueprints found."
    /// `pro audit` prints this ("All checks passed — no findings.") and exits 0 with nothing on
    /// stdout when no check found anything.
    static let noAuditFindingsStderrMarker = "All checks passed"
    /// `pro audit` prints this per check it could not run, and still ends "All checks passed".
    static let auditCheckFailedStderrPrefix = "WARNING: check "
    /// `pro report update-status` prints this and exits 0 when Jamf Pro returned no update
    /// statuses and no plans: a real empty answer unless a fetch warning came first.
    static let noUpdateDataStderrMarker = "No managed software update data found."
    /// What `pro report update-status` prints when one of its two fetches fails.
    static let updateFetchWarningStderrMarker = "WARNING: failed to fetch"
    /// `pro report ddm-status` prints this and exits 0 when no declaration report came back.
    static let noDeclarationDataStderrMarker = "No DDM declaration data found."
    /// Jamf Pro's 503 body, which `pro report update-status` prints in a warning before it
    /// exits 0 with no data.
    static let softwareUpdatePlansOffStderrMarker = "Managed Software Update Plans toggle is off"
    /// jamf-cli's refusal of `apigw.jamf.com` (`refuseRetiredGatewayURL`, exit 2), which it makes
    /// before any request: "<url> is the retired Jamf Platform gateway and does not serve ...".
    static let retiredGatewayMarker = "is the retired Jamf Platform gateway"
    static var retiredGatewayHint: String {
        L("Re-run setup with the us, eu or apac api.jamfcloud.com host (jamf-cli platform setup --profile-name <profile>), or set url: in the profile.")
    }
    /// The gateway's 400 when a command is sent at a scope level it does not accept; its message
    /// names both levels.
    static let invalidContextTypeMarker = "INVALID_REQUEST_CONTEXT_TYPE"
    static var invalidContextTypeHint: String {
        L("This command accepts a different scope level than this profile's integration; the error names both. An environment-level integration is the level Jamf recommends, and a tenant-level one cannot reach every command.")
    }

    /// Go's network error text, which jamf-cli passes through when no HTTP answer came back
    /// ("dial tcp: lookup <host>: no such host"). `BackupRetryTests` pins it to lines captured
    /// from jamf-cli 1.40.0; "x509:" is Go's certificate error, pinned by the captures in
    /// `RejectedSignInPrecedenceTests` and `BackupRetryTests`. jamf-cli says "token exchange
    /// request failed" only when no HTTP answer came back (auth.go; a refusal says "token
    /// exchange failed"), and Protect's SDK "requesting token:" for the same (auth.go).
    static let unreachableServerMarkers = [
        "dial tcp", "no such host", "connection refused", "network is unreachable",
        "no route to host", "TLS handshake timeout", "x509:", "token exchange request failed",
        "jamfprotect: authentication failed: requesting token:",
    ]

    /// Go's text for a request that got no answer, in jamf-cli's lines for a list that gave up and
    /// for a token exchange. Not its "page of 2000 timed out; continuing at page size 1000", which
    /// a smaller page can get past.
    static let noAnswerMarker = "timeout awaiting response headers"

    /// True for jamf-cli text that says the server could not be reached at all.
    static func mentionsUnreachableServer(_ text: String) -> Bool {
        unreachableServerMarkers.contains { text.contains($0) }
    }

    /// True for a jamf-cli line that says a request ran out of time: its own wording, or Go's
    /// ("i/o timeout", "request timed out").
    static func mentionsTimeout(_ text: String) -> Bool {
        text.contains(serverTimeoutMarker) || text.lowercased().contains(/\b(timed out|timeout)\b/)
    }

    /// The forms only a refusal takes (HTTP 401, an invalid client). The bare word
    /// "unauthorized" is in tenant names and server bodies.
    static func mentionsRefusedCredentials(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("invalid client") || lower.contains("invalid_client")
            || lower.contains(/\b(http|status)[ :]*401\b/)
            || lower.contains(/\b401 unauthorized\b/)  // Go's status text, x/oauth2's too
    }

    /// `exit`, or 1 when exit 3 came from a server that could not be reached: jamf-cli also
    /// exits 3 when the token exchange cannot connect, and a bare 3 reads as a refused sign-in.
    static func exitCountingOutage(_ exit: Int32, _ signals: ConnectionSignals) -> Int32 {
        exit == CLIBridge.exitCodeUnauthorized && signals.isOutage ? 1 : exit
    }

    /// Exit 3 that is not a network failure: jamf-cli exits 3 when the token exchange cannot
    /// reach the server at all, which says nothing about the credentials. The one place that
    /// reads a recorded or live exit code as a rejected sign-in.
    static func isRejectedSignIn(exitCode: Int32?, cause: Kind?) -> Bool {
        exitCode == CLIBridge.exitCodeUnauthorized && cause != .serverUnreachable
    }

    /// jamf-cli reports an unreadable `keychain:` credential as
    /// "reading keychain item <service>/<account>: <error>".
    /// errSecInteractionNotAllowed, which a locked keychain gives when nothing can prompt: the
    /// Security framework's text, or the `security` exit status go-keyring reports (jamf-cli
    /// 1.31 and earlier).
    static let keychainInteractionMarkers = ["User interaction is not allowed", "exit status 36"]
    /// jamf-cli's own wording when the login keychain refuses a write.
    static let keychainRejectedWriteMarker = "login keychain rejected"
    static var keychainLockedHint: String {
        L("Unlock the login keychain (open Keychain Access, or run `security unlock-keychain`), then try again")
    }

    /// True for jamf-cli text that says it could not read credentials because the login
    /// keychain is locked. A missing item ("keychain item not found") is not a lock.
    static func mentionsLockedKeychain(_ text: String) -> Bool {
        if text.contains(keychainRejectedWriteMarker) { return true }
        guard text.contains("keychain") else { return false }
        return keychainInteractionMarkers.contains { text.contains($0) }
    }

    /// Retrying within the hour cannot help (spec §9.5): the credential, its scope ID, its
    /// permissions, the environment's data or the config has to change first. Edge blocks stay
    /// retryable.
    var isPermanent: Bool {
        switch kind {
        case .scopeRejected, .unknownEnvironment, .notServed, .missingPermission,
             .noDeclarationData, .softwareUpdatePlansOff, .noConfiguredBenchmark,
             .retiredGateway, .notConfiguredOnServer, .unexpectedOutput: true
        case .edgeBlocked, .keychainLocked, .serverUnreachable, .other: false
        }
    }

    static var unreachableLabel: String { L("could not reach the server (network, VPN or DNS)") }

    /// Plain-language cause for log lines and the health banner.
    var label: String {
        switch kind {
        case .scopeRejected: L("the gateway rejected the integration's scope level or ID")
        case .unknownEnvironment: L("the gateway does not recognise the environment ID")
        case .edgeBlocked: L("blocked at the Jamf gateway edge")
        case .retiredGateway: L("the profile uses the retired apigw.jamf.com gateway host")
        case .notServed: L("not served through this connection")
        case .keychainLocked:
            L("the login keychain is locked, so jamf-cli could not read this profile's stored credentials")
        case .missingPermission:
            names.isEmpty
                ? L("missing permission")
                : L("missing permission: ") + names.joined(separator: "; ")
        case .notConfiguredOnServer: L("not set up on this Jamf Pro server")
        case .serverUnreachable: Self.unreachableLabel
        case .noDeclarationData:
            L("no DDM declaration data: the environment has none, or each device's report was refused (Deployment > Declarations reporting)")
        case .softwareUpdatePlansOff:
            L("Managed Software Update Plans is turned off in Jamf Pro; turn it on, or turn this source off in Data Sources")
        case .noConfiguredBenchmark:
            names.isEmpty
                ? L("no benchmark in platform.compliance_benchmarks can be collected")
                : L("no benchmark in platform.compliance_benchmarks can be collected: ")
                    + names.joined(separator: "; ")
        case .unexpectedOutput:
            L("jamf-cli's output was not in the form this app reads; update jamf-cli or the app")
        case .other:
            // The banners show the label, not the hint: "exit 0" would read as a success.
            serverTimedOut == true
                ? L("jamf-cli gave up waiting for the server, which did not answer in time")
                : exitCode == CLIBridge.exitCodeTimedOut ? L("timed out")
                : isSnapshotNotWritten
                ? L("the snapshot could not be written") : L("exit \(exitCode)")
        }
    }

    static func classify(
        exitCode: Int32, stdout: Data, sawForbiddenOnStderr: Bool = false,
        sawNoDeclarationDataOnStderr: Bool = false, sawSoftwareUpdatePlansOffOnStderr: Bool = false,
        sawKeychainLockedOnStderr: Bool = false,
        stderrSignals: ConnectionSignals = ConnectionSignals()
    ) -> FailureCause {
        let envelope = JamfCLIErrorEnvelope.parse(stdout)
        let message = envelope?.message ?? ""
        let hint = envelope?.hint ?? ""
        let cappedHint = hint.isEmpty
            ? nil
            : String(decoding: hint.utf8.prefix(hintByteLimit), as: UTF8.self)
        func cause(
            _ kind: Kind, _ names: [String] = [], hintOverride: String? = nil
        ) -> FailureCause {
            FailureCause(
                kind: kind, names: names, hint: cappedHint ?? hintOverride, exitCode: exitCode)
        }
        // First: this failure comes before any request, so its text carries no HTTP code for the
        // rules below; checked last it would fall through to `.other`.
        if sawKeychainLockedOnStderr || mentionsLockedKeychain(message + "\n" + hint) {
            // Our hint, not jamf-cli's: the fix is the same whatever it suggested.
            return FailureCause(kind: .keychainLocked, names: [], hint: keychainLockedHint,
                                exitCode: exitCode)
        }
        // Also before the exit-code rules: jamf-cli exits 3 when the token exchange cannot connect.
        // A successful call's own data is not an error message, so it is read on failure only.
        let signals = exitCode == 0
            ? stderrSignals : stderrSignals.reading(message: message)
        if signals.isOutage { return cause(.serverUnreachable) }
        if message.contains(retiredGatewayMarker) {
            return cause(.retiredGateway, hintOverride: retiredGatewayHint)
        }
        if message.contains(invalidContextTypeMarker) {
            return cause(.scopeRejected, hintOverride: invalidContextTypeHint)
        }
        if message.contains("OWNERSHIP_FORBIDDEN")
            || message.contains("REQUEST_CONTEXT_NOT_PROVIDED")
            || hint.hasPrefix("The credential's scope level does not match") {
            return cause(.scopeRejected)
        }
        if message.contains("ENVIRONMENT_NOT_FOUND") { return cause(.unknownEnvironment) }
        if message.hasPrefix("request blocked at the Jamf gateway edge") {
            return cause(.edgeBlocked)
        }
        if hint.contains("does not serve this endpoint")
            || hint.contains("not part of the Jamf Platform gateway's published API")
            || exitCode == CLIBridge.exitCodeRefusedByPolicy {
            return cause(.notServed)
        }
        if exitCode == CLIBridge.exitCodePermissionDenied {
            if hint.contains("Jamf Platform API integration") {
                return cause(.missingPermission, gatewayPermissionNames(in: hint))
            }
            if hint.contains("Required privilege(s):") {
                return cause(.missingPermission, privilegeNames(in: hint))
            }
            return cause(.missingPermission)
        }
        guard exitCode == 0 else {
            guard message.contains(serverTimeoutMarker) else { return cause(.other) }
            // Our hint, not jamf-cli's: its advice names flags, and the app chooses the flags.
            var other = FailureCause(
                kind: .other, names: [], hint: serverTimeoutHint, exitCode: exitCode)
            other.serverTimedOut = true
            return other
        }
        if sawForbiddenOnStderr { return cause(.missingPermission) }
        if sawSoftwareUpdatePlansOffOnStderr { return cause(.softwareUpdatePlansOff) }
        return cause(sawNoDeclarationDataOnStderr ? .noDeclarationData : .other)
    }

    /// A section jamf-cli 1.29 could not fetch (`fetch_error`) in a document it exited 0 on.
    static func fetchError(_ text: String, exitCode: Int32) -> FailureCause {
        FailureCause(
            kind: text.contains(forbiddenStderrMarker) ? .missingPermission : .other,
            names: [], hint: String(decoding: text.utf8.prefix(hintByteLimit), as: UTF8.self),
            exitCode: exitCode)
    }

    /// Gateway hints name permissions between `in Jamf Account: ` and `. Names are`,
    /// separated by `; ` (jamf-cli `privileges.Hint`).
    static func gatewayPermissionNames(in hint: String) -> [String] {
        guard let start = hint.range(of: "in Jamf Account: "),
              let end = hint.range(of: ". Names are", range: start.upperBound..<hint.endIndex)
        else { return [] }
        return hint[start.upperBound..<end.lowerBound]
            .components(separatedBy: "; ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Jamf Pro hints name privileges after `Required privilege(s): `, separated by `, `,
    /// to the end of that line (jamf-cli `EnrichPrivilegeError`).
    static func privilegeNames(in hint: String) -> [String] {
        guard let start = hint.range(of: "Required privilege(s): ") else { return [] }
        return hint[start.upperBound...]
            .prefix { $0 != "\n" }
            .components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .")) }
            .filter { !$0.isEmpty }
    }
}

/// Watches one kind's streamed stderr for the jamf-cli lines that explain an exit 0 without
/// data (spec §9.1): a swallowed 403, an empty blueprint listing, no declaration data,
/// Managed Software Update Plans turned off, or no managed software update data.
final class StderrSignalWatcher: Sendable {
    private struct Flags {
        var forbidden = false
        var noBlueprints = false
        var noAuditFindings = false
        var noDeclarationData = false
        var softwareUpdatePlansOff = false
        var noUpdateData = false
        var updateFetchWarning = false
        var keychainLocked = false
        var auditCheckFailed = false
        var connection = ConnectionSignals()
    }
    private let flags = Mutex(Flags())

    var sawKeychainLocked: Bool { flags.withLock { $0.keychainLocked } }
    var sawForbidden: Bool { flags.withLock { $0.forbidden } }
    var sawNoBlueprints: Bool { flags.withLock { $0.noBlueprints } }
    /// "All checks passed" with no check that failed to run.
    var sawNoAuditFindings: Bool { flags.withLock { $0.noAuditFindings && !$0.auditCheckFailed } }
    var connection: ConnectionSignals { flags.withLock { $0.connection } }
    var sawNoDeclarationData: Bool { flags.withLock { $0.noDeclarationData } }
    var sawSoftwareUpdatePlansOff: Bool { flags.withLock { $0.softwareUpdatePlansOff } }
    /// jamf-cli's "no update data" line with no fetch warning before or after it.
    var sawNoUpdateData: Bool { flags.withLock { $0.noUpdateData && !$0.updateFetchWarning } }

    /// A retried attempt is classified on its own stderr, not the first attempt's.
    func reset() {
        flags.withLock { $0 = Flags() }
    }

    func forwarding(
        to onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) -> @Sendable (CLIBridge.LogLine) -> Void {
        { line in
            let text = line.text
            self.flags.withLock { flags in
                if text.contains(FailureCause.forbiddenStderrMarker) { flags.forbidden = true }
                if text.contains(FailureCause.noBlueprintsStderrMarker) {
                    flags.noBlueprints = true
                }
                if text.contains(FailureCause.noDeclarationDataStderrMarker) {
                    flags.noDeclarationData = true
                }
                if text.contains(FailureCause.softwareUpdatePlansOffStderrMarker) {
                    flags.softwareUpdatePlansOff = true
                }
                if text.contains(FailureCause.noUpdateDataStderrMarker) {
                    flags.noUpdateData = true
                }
                if text.contains(FailureCause.noAuditFindingsStderrMarker) {
                    flags.noAuditFindings = true
                }
                if text.contains(FailureCause.updateFetchWarningStderrMarker) {
                    flags.updateFetchWarning = true
                }
                if FailureCause.mentionsLockedKeychain(text) { flags.keychainLocked = true }
                if text.hasPrefix(FailureCause.auditCheckFailedStderrPrefix),
                   text.contains("failed:") { flags.auditCheckFailed = true }
                flags.connection.read(text)
            }
            onLine(line)
        }
    }
}
