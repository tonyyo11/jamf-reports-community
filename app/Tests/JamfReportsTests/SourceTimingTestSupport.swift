import Foundation
import XCTest
@testable import JamfReports

/// A `CLIExecutor` that answers a `-v` timing run from canned stderr and records what it was
/// asked and which hold was running when it was. It never starts a process.
final class StubTimingExecutor: CLIExecutor, @unchecked Sendable {
    struct Ask: Equatable {
        let kind: String
        let profile: String
        /// The command itself: its `argv` traps on a profile name the app would refuse.
        let command: CLICommand
        let timeout: TimeInterval
        let holdPurpose: CLIBridge.HoldPurpose?
    }

    private let lock = NSLock()
    private var recorded: [Ask] = []
    private let captures: [String: CLICapture]
    private let failing: Set<String>
    private let beforeAnswer: (@Sendable (String) async -> Void)?

    init(
        captures: [String: CLICapture] = [:], failing: Set<String> = [],
        beforeAnswer: (@Sendable (String) async -> Void)? = nil
    ) {
        self.captures = captures
        self.failing = failing
        self.beforeAnswer = beforeAnswer
    }

    var asks: [Ask] { lock.withLock { recorded } }

    func execute(_ command: CLICommand) async throws -> Data {
        throw CLIExecutorError.binaryNotFound("jamf-cli")
    }

    func executeCapturingStderr(_ command: CLICommand, timeout: TimeInterval) async throws
        -> CLICapture {
        guard case .timing(let kind, let profile, _, _) = command else {
            throw CLIExecutorError.invalidProfile(command.profile)
        }
        let purpose = await MainActor.run { CLIBridge.holdPurpose }
        lock.withLock {
            recorded.append(Ask(
                kind: kind, profile: profile, command: command, timeout: timeout,
                holdPurpose: purpose))
        }
        await beforeAnswer?(kind)
        if failing.contains(kind) { throw CLIExecutorError.binaryNotFound("jamf-cli") }
        return captures[kind] ?? CLICapture(exitCode: 0, stderr: [], droppedLines: 0)
    }
}

/// One serial call as `-v` prints it: a request line, then its response.
func timingCall(
    _ path: String, host: String = "h.example", status: String = "200 OK", ms: Int = 20
) -> [String] {
    ["--> GET https://\(host)\(path)", "<-- HTTP/2.0 \(status) (\(ms)ms)"]
}

func timingCapture(_ lines: [String], exit: Int32 = 0) -> CLICapture {
    CLICapture(exitCode: exit, stderr: lines, droppedLines: 0)
}

/// The plan Data Sources would draw for a Jamf Pro workspace named `lab`, with the logins given.
func timingPlan(
    protect: String? = nil, securityCloud: String? = nil, skip: [String] = []
) -> CollectSourcesPlan {
    var inputs = CollectSourcesPlan.Inputs(product: .jamfPro, profile: "lab")
    inputs.installedVersion = "1.38.0"
    inputs.protectProfile = protect
    inputs.securityCloudProfile = securityCloud
    inputs.collectSkipList = skip
    return CollectSourcesPlan.build(inputs)
}

/// The service's reads, replaced: the version, the plan and refusal, and a diagnostics folder
/// under `directory`.
func timingDependencies(
    version: String? = "1.38.0", refusal: String? = nil, plan: CollectSourcesPlan = timingPlan(),
    protect: String? = nil, securityCloud: String? = nil, directory: URL,
    scopeIDs: @escaping @Sendable (String) -> [String] = { _ in [] },
    serverHosts: @escaping @Sendable (String) -> [String] = { _ in [] },
    basePaths: @escaping @Sendable (String) -> [[String]] = { _ in [] },
    loginAllowed: @escaping @Sendable (String, CollectSourcesPlan.Product, String) -> Bool = {
        _, _, _ in true
    }
) -> SourceTimingService.Dependencies {
    let current = SourceTimingService.Current(
        plan: plan, protectLogin: protect, securityCloudLogin: securityCloud, staleDays: 30)
    return SourceTimingService.Dependencies(
        installedVersion: { version },
        current: { _, _ in (refusal, current) },
        directory: { _ in directory },
        scopeIDs: scopeIDs, serverHosts: serverHosts, basePaths: basePaths,
        localWorkspaces: { [] }, loginAllowed: loginAllowed)
}

extension XCTestCase {
    /// A folder removed at teardown.
    func timingTempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-timing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
