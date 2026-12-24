import Foundation
import XCTest
@testable import JamfReports

/// The schedule list's status pill reads each schedule's newest finished run from Run History
/// instead of the `.ok` placeholder every builder sets.
final class ScheduleLastRunStatusTests: XCTestCase {
    private let profile = "pill-status"
    private var root: URL!
    private var logs: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Pill-\(UUID().uuidString)", isDirectory: true)
        logs = root.appendingPathComponent(profile).appendingPathComponent("automation/logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func log(_ label: String, _ stamp: String, _ body: String) throws {
        try body.write(to: logs.appendingPathComponent("\(label).\(stamp).log"),
                       atomically: true, encoding: .utf8)
    }

    func testNewestFinishedRunPerLabelWins() throws {
        let label = "\(LaunchAgentWriter.labelPrefix).multi.managed-freshness"
        try log(label, "20261124-060000", "[info] exit 0 after 5s\n")
        try log(label, "20261125-060000", "[error] boom\n[info] exit 1 after 9s\n")
        let other = "\(LaunchAgentWriter.labelPrefix).multi.managed-backup"
        try log(other, "20261125-063000", "[partial] x\n[info] exit 0 after 2s\n")

        let runs = RunHistoryService.newestFinishedRuns(profile: profile)

        XCTAssertEqual(runs[label]?.status, .fail)
        XCTAssertEqual(runs[other]?.status, .partial)
        XCTAssertNil(runs["\(LaunchAgentWriter.labelPrefix).multi.managed-scan"])
    }

    func testSchedulesTakeTheirRunsStatusAndKeepThePlaceholderWithout() throws {
        let label = "\(LaunchAgentWriter.labelPrefix).multi.managed-freshness"
        try log(label, "20261125-060000", "[info] exit 1 after 9s\n")
        let freshness = Schedule(
            name: "f", profile: profile, schedule: "Daily 06:00", cadence: "daily",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label)
        var scan = freshness
        scan.launchAgentLabel = "\(LaunchAgentWriter.labelPrefix).multi.managed-scan"

        let updated = WorkspaceStore.withLastRuns(
            [freshness, scan], RunHistoryService.newestFinishedRuns(profile: profile))

        XCTAssertEqual(updated[0].lastStatus, .fail)
        XCTAssertNotEqual(updated[0].last, "—")
        XCTAssertEqual(updated[1].lastStatus, .ok)
        XCTAssertEqual(updated[1].last, "—")
    }

    /// Rows built from the policy or the schedule file have no next run, so Next Run and the
    /// Next up callout read a dash on a live Mac until the health pass hands each its fire.
    func testSchedulesTakeTheirNextFireAndKeepTheDashWithout() {
        let label = "\(LaunchAgentWriter.labelPrefix).multi.managed-freshness"
        let freshness = Schedule(
            name: "f", profile: profile, schedule: "Daily 06:00", cadence: "daily",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label)
        var scan = freshness
        scan.launchAgentLabel = "\(LaunchAgentWriter.labelPrefix).multi.managed-scan"
        var unlabelled = freshness
        unlabelled.launchAgentLabel = nil
        let fire = Date(timeIntervalSince1970: 1_800_000_000)

        let updated = WorkspaceStore.withLastRuns(
            [freshness, scan, unlabelled], [:], nextFires: [label: fire])

        XCTAssertEqual(updated[0].nextDate, fire)
        XCTAssertEqual(updated[0].next, FileDisplay.shortDate(fire))
        XCTAssertNil(updated[1].nextDate)
        XCTAssertEqual(updated[1].next, "—")
        XCTAssertNil(updated[2].nextDate)
        XCTAssertEqual(WorkspaceStore.withLastRuns([freshness], [:])[0].next, "—",
                       "no fires given: the row is as built")

        // A row a pass found no fire for (disabled, refused) loses the date an earlier pass
        // gave it; a row the pass did not list is left as it is.
        let dated = WorkspaceStore.withLastRuns([freshness, scan], [:], nextFires: [label: fire])
        let cleared = WorkspaceStore.withLastRuns(dated, [:], nextFires: [label: nil])
        XCTAssertNil(cleared[0].nextDate)
        XCTAssertEqual(cleared[0].next, "—")
        let untouched = WorkspaceStore.withLastRuns(dated, [:], nextFires: [:])
        XCTAssertEqual(untouched[0].nextDate, fire)
    }

    /// A disabled schedule, or one the product guard refuses, fires nowhere, as the earliest
    /// next run `nextScheduledRun` reads.
    func testOnlyAnEnabledUnrefusedScheduleHasANextFire() {
        let fire = Date(timeIntervalSince1970: 1_800_000_000)
        func input(
            _ label: String, enabled: Bool = true, refusal: String? = nil, fire: Date? = fire
        ) -> LaunchAgentService.ScheduleHealthInput {
            .init(label: label, displayName: label, enabled: enabled, profile: profile,
                  expectedFire: nil, lastRunFinishedAt: nil, lastRunSuccess: nil,
                  refusal: refusal, nextFire: fire)
        }
        let fires = WorkspaceStore.nextFires([
            input("on"), input("off", enabled: false), input("refused", refusal: "no"),
            input("manual", fire: nil),
        ])
        XCTAssertEqual(fires["on"], fire)
        for label in ["off", "refused"] {
            XCTAssertEqual(fires[label], .some(nil), "\(label) is listed with no date")
        }
        XCTAssertFalse(fires.keys.contains("manual"),
                       "an enabled row whose fire does not parse keeps the date its plist gave it")
        XCTAssertEqual(fires.count, 3)
        // Two rows on one label: the earlier fire, and a row without one does not hide it.
        let twice = WorkspaceStore.nextFires([
            input("twice", fire: fire.addingTimeInterval(60)), input("twice"),
            input("twice", fire: nil)])
        XCTAssertEqual(twice["twice"], fire)
        XCTAssertEqual(
            WorkspaceStore.nextScheduledRun([input("on"), input("off", enabled: false)]), fire)
    }

    /// A schedule that has never run has no outcome to show; the stored placeholder is "ok".
    func testNoStatusIsShownBeforeARun() {
        var row = Schedule(
            name: "f", profile: profile, schedule: "Daily 06:00", cadence: "daily",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true)
        XCTAssertNil(SchedulesView.shownStatus(of: row))
        row.lastStatus = .inProgress
        XCTAssertEqual(SchedulesView.shownStatus(of: row), .inProgress)
        row.lastStatus = .fail
        row.lastDate = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(SchedulesView.shownStatus(of: row), .fail)
        row.lastStatus = .ok
        XCTAssertEqual(SchedulesView.shownStatus(of: row), .ok)
    }

    func testSchedulesListPrintsTheStatusInEnglish() throws {
        let record = try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: "nightly", profile: "ws", schedule: "Daily 06:00", cadence: "daily",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true)))

        XCTAssertTrue(Schedules.List.line(for: record, status: .fail).contains("\tFAIL"))
        XCTAssertTrue(Schedules.List.line(for: record, status: nil).hasSuffix("\t-"))
        XCTAssertTrue(Schedules.List.line(for: record, status: .inProgress).contains("\tIN-PROGRESS"))
    }

    // MARK: - Schedules.List.lines (the composition behind `schedules list`)

    private func record(
        _ name: String, workspace: String = "pill-status", all: Bool = false
    ) throws -> ScheduleRecord {
        try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: name, profile: all ? "" : workspace, schedule: "Daily 06:00", cadence: "daily",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            multiTarget: all ? MultiTarget(scope: .all, sequential: true) : nil)))
    }

    private func seed(_ workspace: String, _ record: ScheduleRecord, _ body: String) throws {
        let dir = root.appendingPathComponent(workspace).appendingPathComponent("automation/logs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try body.write(to: dir.appendingPathComponent("\(record.label).20261125-060000.log"),
                       atomically: true, encoding: .utf8)
    }

    private func lines(
        _ records: [ScheduleRecord], workspaces: @escaping (ScheduleRecord) -> [String]
    ) -> [String] {
        Schedules.List.lines(
            for: records, splitDay: [:], workspaces: workspaces,
            runs: { RunHistoryService.newestFinishedRuns(profile: $0) })
    }

    func testListRowsReadEachRecordsOwnRun() throws {
        let ok = try record("ok-one"), failed = try record("failed-one"), none = try record("none")
        try seed(profile, ok, "[info] exit 0 after 5s\n")
        try seed(profile, failed, "[error] boom\n[info] exit 1 after 9s\n")

        let rows = lines([ok, failed, none]) { [$0.workspace] }

        let statuses = rows.map { $0.split(separator: "\t").map(String.init)[4] }
        XCTAssertEqual(statuses, ["OK", "FAIL", "-"])
        XCTAssertEqual(rows.map { $0.split(separator: "\t").count }, [5, 5, 5],
                       "five fields, in the same order")
    }

    func testAnAllProfilesRowShowsTheWorstWorkspaceNotTheFirst() throws {
        let fleet = try record("fleet", all: true)
        try seed("ws-a", fleet, "[info] exit 0 after 5s\n")
        try seed("ws-b", fleet, "[error] boom\n[info] exit 1 after 9s\n")
        try seed("ws-c", fleet, "[partial] x\n[info] exit 0 after 2s\n")

        for names in [["ws-a", "ws-b", "ws-c"], ["ws-b", "ws-a", "ws-c"], ["ws-a", "ws-c"]] {
            let row = lines([fleet]) { _ in names }[0]
            let status = row.split(separator: "\t").map(String.init)[4]
            XCTAssertEqual(status, names.contains("ws-b") ? "FAIL" : "PARTIAL", "\(names)")
        }
    }

    func testAnAllProfilesRowIgnoresWorkspacesWithoutRunsAndNothingRunnableIsDash() throws {
        let fleet = try record("fleet", all: true)
        try seed("ws-a", fleet, "[info] exit 0 after 5s\n")

        XCTAssertTrue(lines([fleet]) { _ in ["ws-a", "ws-empty"] }[0].contains("\tOK"))
        XCTAssertTrue(lines([fleet]) { _ in [] }[0].hasSuffix("\t-"))
    }
}
