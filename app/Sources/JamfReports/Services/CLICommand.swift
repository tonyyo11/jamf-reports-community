import Foundation
import Synchronization

/// Typed representation of a single jamf-cli invocation.
///
/// Used for new W22+ commands that need argv-shape testing, mock-friendly
/// execution, and a single source of truth for command construction.
/// Existing CLIBridge methods (generate, collect, audit, deviceDetail, etc.)
/// are intentionally not migrated — see ADR-W21-clicommand-enum.md for the
/// Hybrid scope. New CLI commands should be added here as enum cases and
/// invoked through `CLIExecutor`.
///
/// Note: cases do not share a uniform flag set — each one is independent.
/// `proAuthToken` includes `--no-input` to fail fast on credential prompts
/// because it is used as a probe; the list commands omit it because they
/// run after auth has been established. When adding a new case, audit
/// whether it should include `--no-input`, `--output json`, or other flags
/// based on whether the call is interactive-friendly or pure-automation.
enum CLICommand: Sendable, Equatable {

    /// `jamf-cli -p <profile> pro auth token --output json --no-input` (v1.9+).
    case proAuthToken(profile: String)

    /// `jamf-cli config list --output json --no-input`.
    ///
    /// Profile-less by design — the command enumerates every configured
    /// profile, which is where each profile's `auth-method` comes from
    /// (`JamfCLIConfigList`).
    case configList

    /// `jamf-cli pro --help`.
    ///
    /// Profile-less — used by `CapabilityService` to parse the `Available Commands:`
    /// block and derive which `pro` subcommands the installed binary supports.
    /// Exits 0 with help text to stdout on cobra-based CLIs; treated as empty
    /// capability set if the executor throws.
    case proHelp

    /// `jamf-cli -p <profile> doctor --output json` (v1.18+).
    ///
    /// Read-only local diagnostic: resolved profile, env-var state (secrets
    /// fingerprinted by jamf-cli), and a HEAD connectivity probe of the
    /// configured URL. Exits 0 even when the probe returns 401/403/404 — the
    /// command succeeds at *diagnosing*, so the JSON is always available.
    case proDoctor(profile: String)

    /// `jamf-cli -p <profile> school dep-devices list --output json` (v1.14+).
    case schoolDepDevicesList(profile: String)

    /// `jamf-cli -p <profile> school ibeacons list --output json` (v1.14+).
    case schoolIBeaconsList(profile: String)

    /// `jamf-cli -v <the kind's collect argv> --no-hints --no-version-check` (v1.38+): one
    /// Data Sources row run alone so its per-call timing lines on stderr can be read
    /// (`SourceTimingService`). The argv is the row's own collect argv, so the timing is of the
    /// call collect makes. Empty for a kind with no such row or one the timing leaves out.
    case timing(kind: String, profile: String, staleDays: Int, at: Date = Date())

    /// Argv passed to `jamf-cli`; the executor prepends the resolved binary path.
    ///
    /// Returns an empty array when the profile slug fails validation. All construction
    /// sites should already validate, so this is a defense-in-depth guard against
    /// path traversal via an unvalidated profile name reaching `Process.arguments`.
    /// `.configList` is exempt — it carries no profile and does not pass `-p`.
    var argv: [String] {
        switch self {
        case .configList:
            return ["config", "list", "--output", "json", "--no-input"]
        case .proHelp:
            return ["pro", "--help"]
        default:
            break
        }
        guard ProfileService.isValid(profile) else {
            assertionFailure(
                "CLICommand.argv called with invalid profile "
                    + "'\(ConfigSchema.displayText(profile))' " +
                "— caller should validate before constructing CLICommand"
            )
            return []
        }
        switch self {
        case .proAuthToken(let profile):
            return ["-p", profile, "pro", "auth", "token", "--output", "json", "--no-input"]
        case .proDoctor(let profile):
            return ["-p", profile, "doctor", "--output", "json"]
        case .schoolDepDevicesList(let profile):
            return ["-p", profile, "school", "dep-devices", "list", "--output", "json"]
        case .schoolIBeaconsList(let profile):
            return ["-p", profile, "school", "ibeacons", "list", "--output", "json"]
        case .timing(let kind, let profile, let staleDays, let runTime):
            return Self.timingArgs(
                kind: kind, profile: profile, staleDays: staleDays, now: runTime) ?? []
        case .configList:
            // Unreachable — handled by the early switch above. Returning the
            // canonical argv here keeps the switch exhaustive without forcing
            // a fatalError that would punish a future regression with a crash.
            return ["config", "list", "--output", "json", "--no-input"]
        case .proHelp:
            // Unreachable — handled by the early switch above.
            return ["pro", "--help"]
        }
    }

    /// Kinds the timing never runs: the Platform group and School blueprints reach the Platform
    /// API through another login, and `dashboard` and `ade-devices` are not matrix rows.
    private static let untimedKinds: Set<String> = ReportEngine.platformOnlyKinds.union([
        ReportEngine.dashboardKind, ReportEngine.adeDevicesKind, ReportEngine.schoolBlueprintsKind,
    ])

    /// The argv for timing `kind`: `-v`, the row's collect argv from the first matrix that
    /// holds it, then the quiet flags collect appends. Nil for an excluded or unknown kind, and
    /// for a row whose argv already carries a verbose flag, since `-v` is a count flag and a
    /// second one would raise the level past what the parser reads. The check reads the row built
    /// for a placeholder login, so a login named `-vault` is not taken for a verbose flag.
    static func timingArgs(
        kind: String, profile: String, staleDays: Int, now: Date = Date()
    ) -> [String]? {
        guard !untimedKinds.contains(kind),
              let args = matrixArgs(kind: kind, profile: profile, staleDays: staleDays),
              let probe = matrixArgs(kind: kind, profile: "probe", staleDays: staleDays),
              !probe.contains(where: Self.isVerboseFlag)
        else { return nil }
        return ["-v"] + ReportEngine.runArguments(kind: kind, args, now: now)
            + ["--no-hints", "--no-version-check"]
    }

    private static func isVerboseFlag(_ argument: String) -> Bool {
        argument == "--verbose" || (argument.hasPrefix("-v") && !argument.hasPrefix("--"))
    }

    private static func matrixArgs(kind: String, profile: String, staleDays: Int) -> [String]? {
        let rows = ReportEngine.collectCommandMatrix(profile: profile, staleDays: staleDays)
            + ReportEngine.schoolCommandMatrix(profile: profile)
            + ReportEngine.protectCommandMatrix(profile: profile)
            + ReportEngine.securityCommandMatrix(profile: profile)
        return rows.first(where: { $0.kind == kind })?.args
    }

    /// The kinds with a row the timing can run, built once: Data Sources asks per row on every
    /// body pass, and each ask would otherwise rebuild all four command matrices.
    private static let timeableKinds: Set<String> = {
        let rows = ReportEngine.collectCommandMatrix(profile: "probe", staleDays: 30)
            + ReportEngine.schoolCommandMatrix(profile: "probe")
            + ReportEngine.protectCommandMatrix(profile: "probe")
            + ReportEngine.securityCommandMatrix(profile: "probe")
        return Set(rows.map(\.kind).filter {
            timingArgs(kind: $0, profile: "probe", staleDays: 30) != nil
        })
    }()

    /// Whether `kind` has a row the timing can run.
    static func isTimeable(kind: String) -> Bool { timeableKinds.contains(kind) }

    /// Cache key under which JSON results should be persisted, when applicable.
    /// Returns `nil` for commands whose output is transient (e.g. token status).
    var snapshotKind: SnapshotKind? {
        switch self {
        case .proAuthToken, .configList, .proHelp, .proDoctor, .timing:
            return nil
        case .schoolDepDevicesList:
            return .schoolDepDevices
        case .schoolIBeaconsList:
            return .schoolIBeacons
        }
    }
}

/// Stable identifiers for on-disk JSON snapshots produced by `CLICommand` runs.
///
/// String values double as filename stems under `<workspace>/jamf-cli-data/`.
enum SnapshotKind: String, Sendable, Equatable {
    case schoolDepDevices = "school-dep-devices"
    case schoolIBeacons = "school-ibeacons"
}

/// Execution surface for `CLICommand`. Mock-friendly for ViewModel tests.
protocol CLIExecutor: Sendable {
    /// Executes `command` and returns the captured stdout.
    /// Throws if the command exits non-zero or the binary cannot be located.
    func execute(_ command: CLICommand) async throws -> Data

    /// Runs `command` to its end, or to `timeout` seconds, and returns the exit code and every
    /// stderr line, whatever the exit code (a timeout comes back as `CLIBridge.exitCodeTimedOut`
    /// with the lines read so far). Throws only when the command cannot start: an invalid
    /// profile, no binary, or a launch the bridge refuses.
    func executeCapturingStderr(_ command: CLICommand, timeout: TimeInterval) async throws
        -> CLICapture
}

/// What `CLIExecutor.executeCapturingStderr` returns. stdout is not kept: the timing reads
/// stderr only, and the payload is the tenant's data.
struct CLICapture: Sendable, Equatable {
    let exitCode: Int32
    let stderr: [String]
    /// Lines past `DefaultCLIExecutor.stderrLineCap`, counted and not kept.
    let droppedLines: Int
}

/// Errors surfaced by `DefaultCLIExecutor`.
enum CLIExecutorError: Error, Equatable {
    case binaryNotFound(String)
    case invalidProfile(String)
    case nonZeroExit(code: Int32, stderr: String)
    /// jamf-cli never ran to an exit code: it could not be launched, or its output broke off.
    /// `shown` is for a screen, in the app's language; `logged` is English, for a log line.
    case didNotRun(shown: String, logged: String)
}

extension CLIExecutorError: LocalizedError {
    /// Only `didNotRun` carries text for a reader; the other cases keep Foundation's generic
    /// line. A log line reads `englishDescription`, which runs this under `Localization.english`,
    /// so it gets `logged` while a screen reading `localizedDescription` gets `shown`.
    var errorDescription: String? {
        guard case let .didNotRun(shown, logged) = self else { return nil }
        return Localization.isEnglishOnly ? logged : shown
    }
}

/// Default `CLIExecutor` that delegates to `CLIBridge.runAndCapture` for the
/// `jamf-cli` binary located on `PATH`.
///
/// This is additive — it does not change how existing `CLIBridge` helpers
/// (generate, collect, audit, …) build their argv or run their processes.
struct DefaultCLIExecutor: CLIExecutor {
    /// Limit for one command. jamf-cli leaves body transfer unbounded, so a server that stalls
    /// mid-response would hang a doctor, config-list or help probe. A command that legitimately
    /// runs longer passes its own limit to `execute(_:timeout:)`.
    static let defaultTimeout: TimeInterval = 60

    let bridge: CLIBridge
    let timeout: TimeInterval
    /// Test seam: runs this binary instead of the located jamf-cli.
    private let executableOverride: URL?
    /// Test seam: the stderr limits, small enough to reach with a few lines.
    private let stderrLimits: (lines: Int, bytes: Int)

    init(
        bridge: CLIBridge,
        timeout: TimeInterval = DefaultCLIExecutor.defaultTimeout,
        _testExecutable: URL? = nil,
        _testStderrLimits: (lines: Int, bytes: Int)? = nil
    ) {
        self.bridge = bridge
        self.timeout = timeout
        self.executableOverride = _testExecutable
        self.stderrLimits = _testStderrLimits ?? (Self.stderrLineCap, Self.stderrByteCap)
    }

    func execute(_ command: CLICommand) async throws -> Data {
        try await execute(command, timeout: timeout)
    }

    /// The binary and argv to launch for `command`, after the profile and binary checks.
    private func launch(for command: CLICommand) throws -> (bin: URL, argv: [String]) {
        let profile = command.profile
        // `.configList` is profile-less and must skip slug validation. Every
        // other case carries a slug and must validate it before reaching argv.
        let requiresProfile: Bool
        switch command {
        case .configList, .proHelp: requiresProfile = false
        default:                    requiresProfile = true
        }
        if requiresProfile, !ProfileService.isValid(profile) {
            throw CLIExecutorError.invalidProfile(profile)
        }
        let argv = command.argv
        guard !argv.isEmpty else {
            throw CLIExecutorError.invalidProfile(profile)
        }
        guard let bin = executableOverride ?? ExecutableLocator.locate("jamf-cli") else {
            throw CLIExecutorError.binaryNotFound("jamf-cli")
        }
        return (bin, argv)
    }

    /// stderr lines `executeCapturingStderr` keeps. A call prints two to four lines, so this
    /// is far more than the 1,000 calls the timing keeps; the rest are counted.
    static let stderrLineCap = 200_000
    /// The same limit in bytes: a line may be a megabyte, so the line count alone bounds nothing.
    /// The lines past either limit are counted, not kept.
    static let stderrByteCap = 32 * 1024 * 1024

    func executeCapturingStderr(_ command: CLICommand, timeout: TimeInterval) async throws
        -> CLICapture {
        let (bin, argv) = try launch(for: command)
        let buffer = StderrAccumulator(cap: stderrLimits.lines, byteCap: stderrLimits.bytes)
        do {
            // Only stderr is read, so stdout is not buffered at all.
            let (exitCode, _) = try await bridge.runAndCapture(
                executable: bin, arguments: argv, timeout: timeout, keepStdout: false,
                onLine: { line in buffer.append(line.text) }
            )
            let kept = buffer.capture()
            return CLICapture(exitCode: exitCode, stderr: kept.lines, droppedLines: kept.dropped)
        } catch {
            throw CLIExecutorError.didNotRun(
                shown: error.localizedDescription, logged: error.englishDescription)
        }
    }

    /// Executes `command`, stopping it after `timeout` seconds. A timeout throws
    /// `nonZeroExit(code: CLIBridge.exitCodeTimedOut, ...)` with the limit named in `stderr`.
    func execute(_ command: CLICommand, timeout: TimeInterval) async throws -> Data {
        let (bin, argv) = try launch(for: command)
        // `runAndCapture` captures stdout into `data` and streams stderr via `onLine`.
        // We need stderr to classify auth/HTTP/network errors thrown by jamf-cli,
        // so accumulate it here rather than discarding it.
        let stderrBuffer = StderrAccumulator(byteCap: Self.stderrByteCap)
        let exitCode: Int32
        let data: Data
        do {
            (exitCode, data) = try await bridge.runAndCapture(
                executable: bin,
                arguments: argv,
                timeout: timeout,
                onLine: { line in stderrBuffer.append(line.text) }
            )
        } catch {
            // Any error `runAndCapture` throws (a `CLIBridgeError` today) becomes one shape, with
            // what jamf-cli had printed before it broke off.
            let accumulated = stderrBuffer.snapshot()
            func withStderr(_ text: String) -> String {
                accumulated.isEmpty ? text : text + "\n" + accumulated
            }
            throw CLIExecutorError.didNotRun(
                shown: withStderr(error.localizedDescription),
                logged: withStderr(error.englishDescription))
        }
        if exitCode == CLIBridge.exitCodeTimedOut {
            let accumulated = stderrBuffer.snapshot()
            let named = "jamf-cli did not answer within \(Int(timeout.rounded(.up))) s and was stopped"
            throw CLIExecutorError.nonZeroExit(
                code: exitCode, stderr: accumulated.isEmpty ? named : named + "\n" + accumulated
            )
        }
        guard exitCode == 0 else {
            throw CLIExecutorError.nonZeroExit(code: exitCode, stderr: stderrBuffer.snapshot())
        }
        return data
    }
}

/// Thread-safe stderr line collector used by `DefaultCLIExecutor`. `runAndCapture`
/// invokes `onLine` from a background `readabilityHandler` queue, so the buffer
/// is locked on append. `snapshot()` joins lines back with newlines for pattern
/// matching by the typed-error classifiers. A line past `cap` lines, or past `byteCap` bytes in
/// all, is counted, not kept.
final class StderrAccumulator: Sendable {
    private struct State {
        var lines: [String] = []
        var bytes = 0
        var dropped = 0
    }

    private let state = Mutex(State())
    private let cap: Int
    private let byteCap: Int

    init(cap: Int = .max, byteCap: Int = .max) {
        self.cap = cap
        self.byteCap = byteCap
    }

    func append(_ line: String) {
        let size = line.utf8.count
        state.withLock {
            if $0.lines.count < cap, size <= byteCap - $0.bytes {
                $0.lines.append(line)
                $0.bytes += size
            } else {
                $0.dropped += 1
            }
        }
    }

    func snapshot() -> String { state.withLock { $0.lines.joined(separator: "\n") } }

    func capture() -> (lines: [String], dropped: Int) { state.withLock { ($0.lines, $0.dropped) } }
}

extension CLICommand {
    /// Profile slug embedded in the command. Returns `""` for `.configList`,
    /// which is profile-less by design — callers that branch on profile must
    /// special-case it (see `DefaultCLIExecutor.execute`).
    var profile: String {
        switch self {
        case .proAuthToken(let profile),
             .proDoctor(let profile),
             .schoolDepDevicesList(let profile),
             .schoolIBeaconsList(let profile),
             .timing(_, let profile, _, _):
            return profile
        case .configList, .proHelp:
            return ""
        }
    }
}
