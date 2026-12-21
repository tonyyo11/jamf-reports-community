import XCTest
@testable import JamfReports

/// A Compliance Benchmarks read that did not happen (a refused data folder, a linked kind
/// folder, a damaged file) is not "no snapshots yet" and not "Platform API profile required":
/// the loader says so in `loadError` and the screen's state machine routes it to the error card
/// (review checklist class 16; the DDM Blueprints card is the model).
@MainActor
final class ComplianceBenchmarksUnreadableTests: XCTestCase {
    private let profile = "unreadablebenchprof"

    private struct Fixture {
        let dataDir: URL
        var rulesDir: URL { dataDir.appendingPathComponent("compliance-rules", isDirectory: true) }
        var devicesDir: URL {
            dataDir.appendingPathComponent("compliance-devices", isDirectory: true)
        }
        let rules: URL
        let devices: URL
    }

    private func fixture(dataDir: String = "jamf-cli-data") throws -> Fixture {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-UnreadableBench-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  data_dir: \"\(dataDir)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let at = Date().addingTimeInterval(-3600)
        let rules = try GoldenFleetWorkspace.writeSnapshot(
            kind: "compliance-rules", dataDir: data, at: at,
            rows: [["rule": "FileVault", "passed": 9, "failed": 1, "unknown": 0,
                    "devices": 10, "passRate": "90%"]])
        let devices = try GoldenFleetWorkspace.writeSnapshot(
            kind: "compliance-devices", dataDir: data, at: at,
            rows: [["device": "MacA", "deviceId": "1", "rulesPassed": 9, "rulesFailed": 1,
                    "compliance": "90%"]])
        return Fixture(dataDir: data, rules: rules, devices: devices)
    }

    private func state(_ snapshot: ComplianceBenchmarksService.Snapshot, platform: Bool = true)
        -> ComplianceBenchmarksView.LockState {
        ComplianceBenchmarksView.decideLockState(
            isDemoMode: false, platformAvailable: platform,
            hasData: snapshot.totalRules > 0 || snapshot.totalDevices > 0,
            unreadable: snapshot.loadError != nil)
    }

    func testAFolderThatReadsIsNotAFailure() throws {
        _ = try fixture()
        let snapshot = ComplianceBenchmarksService.load(profile: profile)
        XCTAssertNil(snapshot.loadError)
        XCTAssertEqual(snapshot.totalRules, 1)
        XCTAssertEqual(snapshot.totalDevices, 1)
        XCTAssertEqual(state(snapshot), .unlockedWithData)
    }

    func testNothingCollectedIsStillNoSnapshotsYet() throws {
        let made = try fixture()
        try FileManager.default.removeItem(at: made.rulesDir)
        try FileManager.default.removeItem(at: made.devicesDir)
        let snapshot = ComplianceBenchmarksService.load(profile: profile)
        XCTAssertEqual(snapshot, .empty)
        XCTAssertEqual(state(snapshot), .unlockedNoData)
        XCTAssertEqual(ComplianceBenchmarksService.load(profile: "noworkspacebench"), .empty)
    }

    func testARefusedDataFolderIsAFailureNotNoSnapshotsYet() throws {
        _ = try fixture(dataDir: "/etc")
        let snapshot = ComplianceBenchmarksService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .folderNotUsed)
        XCTAssertEqual(state(snapshot), .unreadable)
    }

    func testALinkedKindFolderIsAFailureNotNoSnapshotsYet() throws {
        let made = try fixture()
        let real = made.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: made.rulesDir, to: real)
        try FileManager.default.createSymbolicLink(at: made.rulesDir, withDestinationURL: real)
        XCTAssertEqual(ComplianceBenchmarksService.load(profile: profile).loadError, .folderNotUsed)
    }

    /// A file that is there and does not decode names itself; the other file's rows still show.
    func testADamagedFileNamesItselfAndKeepsTheOtherFilesRows() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.rules)
        let snapshot = ComplianceBenchmarksService.load(profile: profile)
        XCTAssertEqual(snapshot.loadError, .damaged(made.rules.lastPathComponent))
        XCTAssertTrue(snapshot.rules.isEmpty)
        XCTAssertEqual(snapshot.totalDevices, 1)
        XCTAssertEqual(state(snapshot), .unlockedWithData, "what was read still shows")
        XCTAssertTrue(ComplianceBenchmarksService.text(for: snapshot.loadError ?? .unreadable)
            .contains(made.rules.lastPathComponent))
    }

    func testBothFilesDamagedLeavesTheErrorCardNotAnEmptyOne() throws {
        let made = try fixture()
        try Data("{ not json".utf8).write(to: made.rules)
        try Data("{ not json".utf8).write(to: made.devices)
        XCTAssertEqual(state(ComplianceBenchmarksService.load(profile: profile)), .unreadable)
    }

    func testTheFailureSurvivesPickingOneBenchmark() throws {
        let failed = ComplianceBenchmarksService.Snapshot.failed(.folderNotUsed)
        XCTAssertEqual(failed.filtered(to: "CIS").loadError, .folderNotUsed)
    }

    // MARK: State machine

    private func decide(
        platform: Bool = true, hasData: Bool = false, tenant: Bool = false, unreadable: Bool
    ) -> ComplianceBenchmarksView.LockState {
        ComplianceBenchmarksView.decideLockState(
            isDemoMode: false, platformAvailable: platform, hasData: hasData, tenantLevel: tenant,
            unreadable: unreadable)
    }

    func testAnUnreadableReadIsNeitherNoSnapshotsNorTheEnvironmentCard() {
        XCTAssertEqual(decide(unreadable: true), .unreadable)
        XCTAssertEqual(decide(tenant: true, unreadable: true), .unreadable)
        XCTAssertEqual(decide(unreadable: false), .unlockedNoData)
        XCTAssertEqual(decide(tenant: true, unreadable: false), .needsEnvironmentLevel)
    }

    /// Benchmarks are Platform-only: without a Platform profile the gate is the true answer.
    func testWithoutAPlatformProfileTheGateStandsAndDataThatReadStillShows() {
        XCTAssertEqual(decide(platform: false, unreadable: true), .locked)
        XCTAssertEqual(decide(hasData: true, unreadable: true), .unlockedWithData)
    }

    func testDemoModeIsNeverUnreadable() {
        XCTAssertEqual(
            ComplianceBenchmarksView.decideLockState(
                isDemoMode: true, platformAvailable: false, hasData: false, unreadable: true),
            .unlockedNoData)
    }

    func testEveryFailureHasASentenceThatNamesTheBenchmarksSnapshot() {
        let cases: [PostureReadFailure] = [
            .configUnreadable, .folderNotUsed, .damaged("compliance-rules_1.json"), .unreadable,
        ]
        for failure in cases {
            let text = ComplianceBenchmarksService.text(for: failure)
            XCTAssertTrue(text.contains("compliance benchmarks snapshot"), text)
        }
    }

    // MARK: Overview

    /// The Overview's failing-rules card read `.rules` only, so a failed read said "collect
    /// Compliance Benchmarks with a Platform API profile".
    func testTheOverviewCardSaysTheReadFailedWhenNoFailuresListIsMapped() {
        var data = OverviewLiveData()
        OverviewLiveDataLoader.loadFailingRules(
            into: &data, benchmarks: .failed(.damaged("compliance-rules_1.json")),
            baseline: nil, eaRows: nil)
        let reason = data.unavailable[.topFailingRules]?.reason ?? ""
        XCTAssertTrue(reason.contains("compliance-rules_1.json"), reason)
        XCTAssertFalse(reason.contains("Platform API profile"), reason)
        XCTAssertEqual(data.unavailable[.topFailingRules]?.remedy, .sources)
    }
}
