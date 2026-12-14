import Synchronization
import XCTest
@testable import JamfReports

/// The part of a collect that no test could reach before: what
/// happens to the workspace claim once the collect body actually runs.
///
/// Reachable now because `collect` takes a `locateJamfCLI` seam. The stub is
/// deliberately NOT named `jamf-cli` — `CLIBridge.codesignGate` keys on exactly
/// that filename and refuses to launch an unsigned one, which is why stubbing
/// on PATH was never an option here.
final class CollectClaimLifecycleTests: XCTestCase {

    private var root: URL!
    private var binDir: URL!
    private let profile = "claimtest"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Claim-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true
        )
        binDir = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        try "shared_workspace:\n  enabled: true\n".write(
            to: workspacesRoot.appendingPathComponent(profile)
                .appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// A stub standing in for jamf-cli. `exitCode` drives whether the collect
    /// succeeds or dies, which is how the throwing path gets exercised.
    private func makeStub(exitCode: Int, stdout: String = "[]") throws -> URL {
        let url = binDir.appendingPathComponent("stub-cli")
        let script = """
        #!/bin/sh
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        printf '%s' '\(stdout)'
        exit \(exitCode)
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path
        )
        return url
    }

    /// The run goes through the router, which now takes and releases the claim.
    private func routedCollect(locate: @escaping @Sendable () -> URL?) async throws {
        let config = try ConfigLoader.loadFromString("shared_workspace:\n  enabled: true\n")
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), force: true, config: config,
            workspacePaths: WorkspacePaths.self,
            proEngine: { workspace, profile, paths, tiers, skip, force, now, onLine in
                try await ReportEngine.collect(
                    workspace: workspace, profile: profile, workspacePaths: paths, tiers: tiers,
                    skipExpensive: skip, force: force, locateJamfCLI: locate, now: now,
                    onLine: onLine)
            },
            resolved: { _ in nil }, onLine: { _ in })
    }

    private func hostFiles() -> [String] {
        let dir = ProfileService.workspaceURL(for: profile)!.appendingPathComponent("automation/hosts")
        return (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    }

    private func claimFile() -> URL {
        ProfileService.workspaceURL(for: profile)!
            .appendingPathComponent("automation/.workspace-claim.json")
    }

    /// A collect that holds the claim renews it while it runs, and releases it when the run
    /// returns or throws; a run that does not hold it never writes one.
    private func collectWhileWatchingTheClaim(
        holdsClaim: Bool = true, throwing: Bool
    ) async throws -> Bool {
        let config = try ConfigLoader.loadFromString("shared_workspace:\n  enabled: true\n")
        let renewed = Flag()
        let profile = self.profile
        let gate: CollectRouter.Gate
        if holdsClaim {
            gate = CollectRouter.realGate
        } else {
            gate = { _, _, _, _, _, _ in .proceed(holdsClaim: false, coordinating: false) }
        }
        do {
            try await CollectRouter.run(
                workspace: WorkspaceID(validating: profile), force: true, config: config,
                proCollect: { _, _, _, _, _, _, _ in
                    let first = SharedWorkspace.readClaim(profile: profile)?.startedAt
                    let deadline = Date().addingTimeInterval(holdsClaim ? 5 : 0.2)
                    while Date() < deadline {
                        if let now = SharedWorkspace.readClaim(profile: profile)?.startedAt,
                           let first, now > first {
                            renewed.set()
                            break
                        }
                        try await Task.sleep(nanoseconds: 10_000_000)
                    }
                    if throwing { throw StubFailure() }
                    return .collected
                },
                resolved: { _ in nil }, gate: gate, claimRenewal: 0.01, onLine: { _ in })
            XCTAssertFalse(throwing, "a throwing collect must rethrow")
        } catch is StubFailure {
            XCTAssertTrue(throwing)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimFile().path),
                       "no claim is left after the run (throwing: \(throwing))")
        return renewed.value
    }

    func testTheClaimIsRenewedDuringTheCollectAndReleasedAfterIt() async throws {
        let returned = try await collectWhileWatchingTheClaim(throwing: false)
        XCTAssertTrue(returned, "renewed while the collect ran")
        let thrown = try await collectWhileWatchingTheClaim(throwing: true)
        XCTAssertTrue(thrown, "renewed while the collect ran")
        let notHeld = try await collectWhileWatchingTheClaim(holdsClaim: false, throwing: false)
        XCTAssertFalse(notHeld, "a run that does not hold the claim never writes one")
    }

    /// The scheduled generate takes the claim (here over a peer's expired one) and leaves none
    /// behind, also when the report fails, as it does with no snapshots.
    func testTheScheduledGenerateTakesTheClaimAndReleasesIt() async throws {
        let stale = SharedWorkspace.Claim(
            host: SharedWorkspace.Host(id: "PEER-OLD", name: "old-mac"), operation: "collect",
            startedAt: Date().addingTimeInterval(-7200),
            expiresAt: Date().addingTimeInterval(-3600), pid: 1, appVersion: "x")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
            at: claimFile().deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(stale).write(to: claimFile())
        let schedule = Schedule(
            name: "gen", profile: profile, schedule: "Mon 07:00", cadence: "custom",
            mode: .jamfCLIOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.\(profile).gen",
            multiTarget: nil, tiers: nil, excludedProfiles: nil)

        _ = await runSchedule(schedule, verbose: false)

        XCTAssertFalse(FileManager.default.fileExists(atPath: claimFile().path),
                       "the generate took the expired claim and released it")
    }

    /// A scheduled generate that stood down for a peer did not render: it never retires a plist.
    func testAGenerateThatStoodDownForAPeerDidNotFinish() async throws {
        let peer = SharedWorkspace.Claim(
            host: SharedWorkspace.Host(id: "PEER-LIVE", name: "peer-mac"), operation: "collect",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(3600), pid: 1,
            appVersion: "x")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
            at: claimFile().deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(peer).write(to: claimFile())
        let schedule = Schedule(
            name: "gen", profile: profile, schedule: "Mon 07:00", cadence: "custom",
            mode: .jamfCLIOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.\(profile).gen",
            multiTarget: nil, tiers: nil, excludedProfiles: nil)

        let outcome = await runSchedule(schedule, verbose: false)

        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertFalse(outcome.ranToEnd)
        XCTAssertTrue(outcome.notRetiredReason?.contains("refused or skipped") == true,
                      outcome.notRetiredReason ?? "nil")
    }

    /// A scheduled snapshot that stood down for a peer collected nothing: skipped on purpose.
    func testASnapshotThatStoodDownForAPeerIsSkippedOnPurpose() async throws {
        let peer = SharedWorkspace.Claim(
            host: SharedWorkspace.Host(id: "PEER-LIVE", name: "peer-mac"), operation: "collect",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(3600), pid: 1,
            appVersion: "x")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
            at: claimFile().deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(peer).write(to: claimFile())
        let schedule = Schedule(
            name: "snap", profile: profile, schedule: "Mon 07:00", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.\(profile).snap",
            multiTarget: nil, tiers: nil, excludedProfiles: nil)

        let outcome = await runSchedule(schedule, verbose: false)

        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertFalse(outcome.ranToEnd)
        XCTAssertTrue(outcome.notRetiredReason?.contains("refused or skipped") == true,
                      outcome.notRetiredReason ?? "nil")
    }

    /// The whole point of the `defer`: a collect that dies partway through must
    /// still release its claim, or one crashed run wedges the shared folder for
    /// every other Mac until the lease expires.
    func testClaimIsReleasedWhenCollectThrows() async throws {
        let stub = try makeStub(exitCode: 1, stdout: "")

        do {
            try await routedCollect(locate: { stub })
            XCTFail("a stub that fails every call should end the collect")
        } catch {
            // Expected — every live call failed.
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: claimFile().path),
            "the claim must be released even when the collect throws"
        )
        XCTAssertTrue(hostFiles().isEmpty, "a thrown collect is not recorded for peers")
    }

    /// And on the ordinary path: claim released, activity recorded, so other
    /// Macs can see this one collected.
    func testSuccessfulCollectReleasesClaimAndRecordsActivity() async throws {
        let stub = try makeStub(exitCode: 0, stdout: "[]")

        try await routedCollect(locate: { stub })

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: claimFile().path),
            "a finished collect leaves no claim behind"
        )
        XCTAssertEqual(hostFiles().count, 1, "this machine's collect must be recorded for peers")
    }

    /// A missing binary must still be a clean failure, and must not leave a
    /// claim behind — the gate takes one before the binary check now.
    func testMissingBinaryLeavesNoClaim() async {
        do {
            try await routedCollect(locate: { nil })
            XCTFail("expected jamfCLINotFound")
        } catch ReportEngineError.jamfCLINotFound {
            // Expected.
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: claimFile().path),
            "a run that could not start must not hold the folder"
        )
    }

    /// R1: a School run on shared storage takes the claim for its collect and is recorded.
    func testSchoolRunTakesTheClaimAndRecordsActivity() async throws {
        let config = try ConfigLoader.loadFromString(
            "school_cli:\n  enabled: true\nshared_workspace:\n  enabled: true\n")
        let claimFile = claimFile()
        let heldDuringRun = LockedFlag()
        try await CollectRouter.run(
            workspace: WorkspaceID(validating: profile), force: true, config: config,
            workspacePaths: WorkspacePaths.self,
            schoolCollect: { _, _, _, _, _, _, _ in
                heldDuringRun.set(FileManager.default.fileExists(atPath: claimFile.path))
            },
            resolved: { _ in nil }, onLine: { _ in })

        XCTAssertTrue(heldDuringRun.value, "School collects behind the claim")
        XCTAssertFalse(FileManager.default.fileExists(atPath: claimFile.path))
        XCTAssertEqual(hostFiles().count, 1)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set(_ v: Bool) { lock.withLock { flag = v } }
}

private struct StubFailure: Error {}

private final class Flag: Sendable {
    private let state = Mutex(false)
    var value: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
}
