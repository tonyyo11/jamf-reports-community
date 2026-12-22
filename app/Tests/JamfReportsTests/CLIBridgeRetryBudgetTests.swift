import XCTest
@testable import JamfReports

/// jamf-cli 1.40 sends a read again after 120 s without an answer, so one request can wait 375 s.
/// A call the app stops sooner (the four 180 s limits) would be killed mid-retry and lose the
/// error jamf-cli prints at 120 s. Every child launched under such a limit gets
/// `JAMF_CLI_TIMEOUT_RETRIES=0`; a collect kind (60 minutes) and a backup (2 hours) keep the
/// default, so a read that recovers on its second attempt still counts.
final class CLIBridgeRetryBudgetTests: XCTestCase {
    private static let key = "JAMF_CLI_TIMEOUT_RETRIES"

    /// The four limits the ruling names.
    private static let shortLimits: [(String, TimeInterval)] = [
        ("serverHealthTimeout", ReportEngine.serverHealthTimeout),
        ("deviceCallTimeout", ReportEngine.deviceCallTimeout),
        ("patchDefinitionTimeout", ReportEngine.patchDefinitionTimeout),
        ("deviceDetailTimeout", deviceDetailTimeout),
    ]

    private static let longLimits: [(String, TimeInterval)] = [
        ("collectKindTimeout", ReportEngine.collectKindTimeout),
        ("backupTimeout", CLIBridge.backupTimeout),
    ]

    private func childEnvironment(timeout: TimeInterval?) async throws -> [String: String] {
        let (exit, data) = try await CLIBridge().runAndCapture(
            executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [], timeout: timeout,
            onLine: { _ in })
        XCTAssertEqual(exit, 0)
        return Self.parse(String(decoding: data, as: UTF8.self))
    }

    private static func parse(_ text: String) -> [String: String] {
        var env: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return env
    }

    func testEachShortLimitChildGetsRetriesOff() async throws {
        for (name, limit) in Self.shortLimits {
            let env = try await childEnvironment(timeout: limit)
            XCTAssertEqual(env[Self.key], "0", "\(name) child must not retry")
        }
    }

    func testCollectAndBackupChildrenKeepTheDefault() async throws {
        for (name, limit) in Self.longLimits {
            let env = try await childEnvironment(timeout: limit)
            XCTAssertNil(env[Self.key], "\(name) child keeps jamf-cli's retries")
        }
        let unlimited = try await childEnvironment(timeout: nil)
        XCTAssertNil(unlimited[Self.key])
    }

    func testStreamingRunGivesTheSameAnswer() async throws {
        let collector = RetryBudgetLines()
        let code = try await CLIBridge().run(
            executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
            timeout: ReportEngine.serverHealthTimeout, onLine: { collector.append($0.text) })
        XCTAssertEqual(code, 0)
        XCTAssertTrue(collector.all.contains("\(Self.key)=0"))
    }

    func testDeviceDetailProcessGetsRetriesOff() async throws {
        let outcome = await JamfCLIProbe.runOutcomeAsync(
            executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
            timeout: deviceDetailTimeout)
        guard case .completed(let output) = outcome else { return XCTFail("env did not run") }
        let env = Self.parse(String(decoding: output.stdout, as: UTF8.self))
        XCTAssertEqual(env[Self.key], "0")
    }

    func testTheLimitDecidesNotTheKindName() {
        let ceiling = CLIBridge.jamfCLIRetryWaitCeiling
        XCTAssertEqual(ceiling, 375)
        XCTAssertEqual(CLIBridge.limiting(retriesFor: ceiling - 1, in: [:])[Self.key], "0")
        XCTAssertNil(CLIBridge.limiting(retriesFor: ceiling, in: [:])[Self.key])
        XCTAssertNil(CLIBridge.limiting(retriesFor: nil, in: [:])[Self.key])
    }

    func testALongLimitDropsAValuePassedIn() {
        let passed = [Self.key: "5", "HOME": "/tmp/x"]
        XCTAssertNil(CLIBridge.limiting(retriesFor: 3600, in: passed)[Self.key])
        XCTAssertNil(CLIBridge.limiting(retriesFor: nil, in: passed)[Self.key])
        XCTAssertEqual(CLIBridge.limiting(retriesFor: 3600, in: passed)["HOME"], "/tmp/x")
    }

    func testAZeroOrNegativeLimitTurnsRetriesOff() {
        XCTAssertEqual(CLIBridge.limiting(retriesFor: 0, in: [:])[Self.key], "0")
        XCTAssertEqual(CLIBridge.limiting(retriesFor: -1, in: [:])[Self.key], "0")
    }

    func testTheSynchronousProbeGetsRetriesOff() throws {
        let outcome = JamfCLIProbe.runOutcome(
            executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
            timeout: ReportEngine.deviceCallTimeout)
        guard case .completed(let output) = outcome else { return XCTFail("env did not run") }
        XCTAssertEqual(Self.parse(String(decoding: output.stdout, as: UTF8.self))[Self.key], "0")
    }

    func testTheDeviceDetailHelperPassesItsLimitThrough() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("retry-budget-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("detail.out")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let code = await runDeviceDetailProcess(
            executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
            outputDirectory: dir, stdoutFallbackFile: out)
        XCTAssertEqual(code, 0)
        let env = Self.parse(try String(contentsOf: out, encoding: .utf8))
        XCTAssertEqual(env[Self.key], "0", "the default limit is deviceDetailTimeout")
    }

    func testTheUsersOwnTimeoutVariablesNeverReachAChild() {
        let parent = ["JAMF_CLI_TIMEOUT": "10s", Self.key: "5", "HOME": "/tmp/x"]
        let env = CLIBridge.environmentForJamfCLI(parent: parent, proxy: nil, noProxy: nil)
        XCTAssertNil(env["JAMF_CLI_TIMEOUT"])
        XCTAssertNil(env[Self.key])
        // A short limit still ends at "0", whatever the parent had.
        XCTAssertEqual(CLIBridge.limiting(retriesFor: 180, in: env)[Self.key], "0")
        XCTAssertNil(CLIBridge.limiting(retriesFor: 3600, in: env)[Self.key])
    }
}

private final class RetryBudgetLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ line: String) { lock.lock(); storage.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return storage }
}
