import XCTest
@testable import JamfReports

/// A scheduled run while the shared folder that holds the workspaces is not mounted. The place it
/// would be mounted at is not this account's to write (`/Volumes`), so nothing can be kept in it.
final class UnmountedFolderRunTests: XCTestCase {
    private var mounts: URL!
    private var root: URL!

    override func setUpWithError() throws {
        let mounts = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-unmounted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mounts, withIntermediateDirectories: true)
        self.mounts = mounts
        root = mounts.appendingPathComponent("Team", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        chmod(mounts.path, 0o500)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            chmod(mounts.path, 0o700)
            try? FileManager.default.removeItem(at: mounts)
        }
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: mounts.path), "the folder stayed writable")
    }

    private func schedule(_ mode: Schedule.RunMode, all: Bool) -> Schedule {
        var made = Schedule(
            name: "daily", profile: "acme", schedule: "Daily 06:00", cadence: "daily", mode: mode,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: LaunchAgentWriter.labelPrefix + ".acme.daily")
        if all { made.multiTarget = MultiTarget(scope: .all) }
        return made
    }

    /// The run fails and leaves nothing at the mount point: no folder in the share's place, no log
    /// and no record.
    func testTheRunFailsAndLeavesNothingBehind() async throws {
        for mode in [Schedule.RunMode.jamfCLIFull, .snapshotOnly, .jamfCLIOnly, .backup] {
            for all in [false, true] {
                let what = "\(mode), all workspaces: \(all)"
                let outcome = await runSchedule(schedule(mode, all: all), verbose: false)
                XCTAssertNotEqual(outcome.exitCode, 0, what)
                XCTAssertFalse(outcome.succeeded, what)
                XCTAssertNil(outcome.backupRetry, what)
                XCTAssertEqual(
                    try FileManager.default.contentsOfDirectory(atPath: mounts.path), [], what)
            }
        }

        // The same run with the folder there leaves its record, also when it fails.
        chmod(mounts.path, 0o700)
        let workspace = root.appendingPathComponent("acme", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: acme\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        _ = await runSchedule(schedule(.jamfCLIFull, all: false), verbose: false)
        XCTAssertEqual(RunHistoryService.list(profile: "acme").count, 1)
    }

    /// A failed collect is tried again the same day; a report from cached data and a backup wait
    /// for their next time, a backup unless its failure is one a second try gets past.
    func testOnlyACollectIsTriedAgainTheSameDay() {
        let fire = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_788_000_000))
            .addingTimeInterval(6 * 3600)
        for (mode, retried) in [
            (Schedule.RunMode.jamfCLIFull, true), (.snapshotOnly, true), (.jamfCLIOnly, false),
            (.backup, false),
        ] {
            let made = schedule(mode, all: false)
            var state = TickState()
            state.lastStarted[made.launchAgentLabel ?? ""] = fire
            let due = TickScheduler.due(
                schedules: [made], state: state, runNowLabels: [],
                now: fire.addingTimeInterval(2 * 3600))
            XCTAssertEqual(due.map(\.reason), retried ? [.retry] : [], "\(mode)")
        }
    }
}
