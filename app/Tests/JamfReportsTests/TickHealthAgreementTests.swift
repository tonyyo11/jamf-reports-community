import XCTest
@testable import JamfReports

/// One table feeds each row to the tick's due check and to the dead-man switch's overdue check,
/// so the two cannot read the same run differently (L13, matrix in the 2.13 review). Row numbers
/// are the review's. Not covered here: 13/14 (split day: `SplitCollectTests`), 21 (ticker) and
/// 22 (refusal), which never reach the fire-answered rule.
final class TickHealthAgreementTests: XCTestCase {

    private let fm = FileManager.default
    private let profile = "tickhealth"
    private let calendar = Calendar.current
    nonisolated(unsafe) private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = fm.temporaryDirectory.appendingPathComponent(
            "jrc-tickhealth-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let root { try? fm.removeItem(at: root) }
        try super.tearDownWithError()
    }

    /// Wednesday 2026-06-10 plus `days`, at `hhmm`; June keeps clear of a DST change.
    private func at(_ hhmm: String, day: Int = 0, from base: (Int, Int, Int) = (2026, 6, 10)) -> Date {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        let midnight = calendar.date(
            from: DateComponents(year: base.0, month: base.1, day: base.2 + day))!
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: midnight)!
    }

    private struct Row {
        let id: Int
        var cadence = "Daily 18:00"
        var mode: Schedule.RunMode = .snapshotOnly
        var multi = false
        let now: Date
        var started: Date?
        var finished: Date?
        var activeSince: Date?
        var wasOff = false
        /// The tick's `.fire` or `.catchUp` reason for this label, nil when the fire is answered.
        let due: TickScheduler.Reason?
        let overdue: Bool
    }

    private var rows: [Row] {
        [
            Row(id: 1, now: at("19:00"), started: at("07:00"), finished: at("07:10"),
                due: nil, overdue: false),
            Row(id: 2, now: at("19:00"), started: at("18:00"), finished: at("18:10"),
                due: nil, overdue: false),
            Row(id: 3, now: at("19:00"), due: .fire, overdue: true),
            Row(id: 4, now: at("19:00"), started: at("18:00", day: -1),
                finished: at("18:10", day: -1), due: .fire, overdue: true),
            Row(id: 5, now: at("00:30", day: 1), started: at("07:00"), finished: at("07:10"),
                due: nil, overdue: false),
            Row(id: 5, now: at("00:30", day: 1), started: at("07:00"), finished: at("07:10"),
                wasOff: true, due: .catchUp, overdue: false),
            // The paying run died after its start stamp: the finish requirement stays.
            Row(id: 6, now: at("19:00"), started: at("07:00"), finished: at("18:10", day: -1),
                due: nil, overdue: true),
            Row(id: 7, now: at("19:00"), finished: at("12:05"), due: .fire, overdue: true),
            Row(id: 8, now: at("20:00"), finished: at("19:35"), due: .fire, overdue: false),
            Row(id: 9, now: at("19:00"), finished: at("18:10"), due: .fire, overdue: false),
            Row(id: 10, multi: true, now: at("19:00"), started: at("07:00"),
                finished: at("07:20"), due: nil, overdue: false),
            Row(id: 11, multi: true, now: at("19:00"), started: at("07:00"),
                activeSince: at("10:00"), due: nil, overdue: false),
            Row(id: 12, now: at("19:00"), started: at("23:50", day: -1),
                finished: at("00:10"), due: .fire, overdue: true),
            Row(id: 15, cadence: "Mon 07:00", now: at("09:00", day: -2),
                started: at("07:00", day: -3), finished: at("07:10", day: -3),
                due: .fire, overdue: true),
            Row(id: 16, cadence: "Weekdays 09:00", now: at("11:00"), started: at("07:00"),
                finished: at("07:10"), due: .fire, overdue: true),
            // Not a collect mode: the tick fires it only within 15 minutes of the fire, so at
            // 19:00 the due check is quiet while health still reads the missed fire.
            Row(id: 17, mode: .jamfCLIOnly, now: at("19:00"), started: at("07:00"),
                finished: at("07:10"), due: nil, overdue: true),
            Row(id: 19, now: at("19:00"), started: at("07:00", day: 2), finished: at("07:10"),
                due: .fire, overdue: true),
            Row(id: 20, now: at("19:00"), activeSince: at("18:30"), due: .fire, overdue: false),
        ]
    }

    func testTickAndHealthAgreeOnEveryRow() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let label = "com.github.tonyyo11.jamf-reports-community.\(profile).nightly"
        let multiLabel = "com.github.tonyyo11.jamf-reports-community.multi.nightly"
        let statusFile = workspace.appendingPathComponent("automation")
        for row in rows {
            let tag = "row \(row.id) (\(row.cadence), now \(row.now))"
            try? fm.removeItem(at: workspace)
            try fm.createDirectory(at: statusFile, withIntermediateDirectories: true)
            try fm.setAttributes(
                [.creationDate: row.activeSince ?? at("00:00", day: -30)],
                ofItemAtPath: workspace.path)
            let useLabel = row.multi ? multiLabel : label
            if let finished = row.finished {
                let stamp = ISO8601DateFormatter().string(from: finished)
                try Data(#"{"success": true, "finished_at": "\#(stamp)"}"#.utf8).write(
                    to: statusFile.appendingPathComponent("\(useLabel)_status.json"))
            }
            let schedule = Schedule(
                name: "nightly", profile: row.multi ? "" : profile, schedule: row.cadence,
                cadence: "custom", mode: row.mode, next: "—", last: "—", lastStatus: .ok,
                artifacts: [], enabled: true, launchAgentLabel: useLabel,
                multiTarget: row.multi ? MultiTarget(scope: .all) : nil)
            var state = TickState()
            if let started = row.started { state.lastStarted[useLabel] = started }

            let reasons = TickScheduler.due(
                schedules: [schedule], state: state, runNowLabels: [], now: row.now,
                wasOff: row.wasOff
            ).map(\.reason).filter { $0 == .fire || $0 == .catchUp }
            XCTAssertEqual(reasons.first, row.due, "\(tag): tick")

            let inputs = LaunchAgentService.healthInputs(
                schedules: [schedule], statusProfile: row.multi ? profile : nil, now: row.now,
                tickState: state, refusal: { _ in nil })
            let issues = AutomationHealth.evaluate(inputs: inputs, now: row.now)
            XCTAssertEqual(issues.contains { $0.kind == .overdue }, row.overdue, "\(tag): health")
        }
    }

    /// Row 18: two daily entries, started at the first. Today's scheduler rule (any start on the
    /// fire's day answers for it), pinned so a change is a decision.
    func testTwoDailyEntriesAreAnsweredByAnEarlierStartTheSameDay() {
        let entries = [["Hour": 6, "Minute": 0], ["Hour": 18, "Minute": 0]]
        let answered = TickScheduler.fireAnsweredFrom(
            fire: at("18:00"), mode: .snapshotOnly, entries: entries,
            lastStarted: at("06:00"), now: at("19:00"))
        XCTAssertEqual(answered, at("00:00"))
    }
}
