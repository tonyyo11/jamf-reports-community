import XCTest

@testable import JamfReports

final class ConnectedProfileRefusalTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("jrc-conn-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    private func workspace(_ name: String, _ yaml: String) throws {
        let dir = root.appendingPathComponent(name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try yaml.write(to: dir.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    func testMergedAwayProfileIsRefusedAndNothingIsCreated() throws {
        try workspace("OnPrem", "profiles:\n  jamf_pro: \"OnPrem\"\n  platform: \"Cloud\"\n")
        let refusal = try XCTUnwrap(ProfileService.connectedProfileRefusal(of: "Cloud", under: root))
        XCTAssertTrue(refusal.contains("environment 'OnPrem'"), refusal)
        XCTAssertNil(ProfileService.connectedProfileRefusal(of: "OnPrem", under: root))
        XCTAssertNil(ProfileService.connectedProfileRefusal(of: "Other", under: root))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Cloud").path))
    }

    func testProfileWithItsOwnWorkspaceIsNotRefused() throws {
        try workspace("OnPrem", "profiles:\n  jamf_pro: \"OnPrem\"\n  platform: \"Cloud\"\n")
        try workspace("Cloud", "jamf_cli:\n  profile: \"Cloud\"\n")
        XCTAssertNil(ProfileService.connectedProfileRefusal(of: "Cloud", under: root))
    }

    func testScheduledRunSkipsAndCreatesNoFolder() async throws {
        try workspace("OnPrem", "profiles:\n  jamf_pro: \"OnPrem\"\n  platform: \"Cloud\"\n")
        let schedule = Schedule(
            name: "t", profile: "Cloud", schedule: "manual", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: "t.cloud", multiTarget: nil, tiers: nil,
            excludedProfiles: nil)
        let code = await runSchedule(schedule, verbose: false).exitCode
        XCTAssertEqual(code, 0)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Cloud").path))
    }

    private func cloudSchedule(_ mode: Schedule.RunMode) -> Schedule {
        Schedule(
            name: "t", profile: "Cloud", schedule: "manual", cadence: "custom",
            mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: "t.cloud", multiTarget: nil, tiers: nil,
            excludedProfiles: nil)
    }

    /// The seams every entry point shares: refused before any folder exists, so nothing made one.
    func testRunBackupAndScheduleRefusalsNameTheEnvironmentOfAFolderlessLogin() throws {
        try workspace("OnPrem", "profiles:\n  jamf_pro: \"OnPrem\"\n  platform: \"Cloud\"\n")
        let support = root.appendingPathComponent(".support", isDirectory: true)
        let run = try XCTUnwrap(CollectRouter.runRefusal(
            profile: "Cloud", operation: "Collect", config: nil, appSupport: support,
            resolved: { _ in nil }))
        XCTAssertTrue(run.contains("environment 'OnPrem'"), run)
        XCTAssertEqual(CollectRouter.backupRefusal(profile: "Cloud", config: nil), run)
        for mode in [Schedule.RunMode.snapshotOnly, .jamfCLIOnly] {
            let reason = try XCTUnwrap(CollectRouter.scheduleRunRefusal(cloudSchedule(mode)), "\(mode)")
            XCTAssertTrue(reason.contains("environment 'OnPrem'"), reason)
        }
        try workspace("Cloud", "jamf_cli:\n  profile: \"Cloud\"\n")
        XCTAssertNil(CollectRouter.runRefusal(
            profile: "Cloud", operation: "Collect", config: nil, appSupport: support,
            resolved: { _ in nil }))
        XCTAssertNil(CollectRouter.scheduleRunRefusal(cloudSchedule(.jamfCLIOnly)))
    }

    /// The default refusal is the run's own: a schedule it refuses is not counted as set up.
    func testAScheduleTheRunRefusesIsNotCountedAsSetUp() throws {
        try workspace("OnPrem", "profiles:\n  jamf_pro: \"OnPrem\"\n  platform: \"Cloud\"\n")
        let records = try ["Cloud", "OnPrem"].map { profile in
            try XCTUnwrap(ScheduleRecord(schedule: Schedule(
                name: "t", profile: profile, schedule: "Daily 06:00", cadence: "custom",
                mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true)))
        }
        XCTAssertTrue(hasRunnableSchedule(records, profile: "OnPrem"))
        XCTAssertFalse(hasRunnableSchedule(records, profile: "Cloud"))
    }
}
