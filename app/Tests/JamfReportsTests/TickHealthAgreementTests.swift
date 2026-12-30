import XCTest
@testable import JamfReports

/// One table feeds each row to the tick's due check and to the dead-man switch's overdue check,
/// so the two cannot read the same run differently (L13, matrix in the 2.13 review). Row numbers
/// are the review's; 100+ are the review round's additions. Not covered here: 13/14 (split day: `SplitCollectTests`), 21 (ticker) and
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
        var paid: Date?
        var dayFirst: Date?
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
            // A finish from before the paying start belongs to an earlier run: the paying run died.
            Row(id: 100, now: at("19:00"), started: at("07:00"), finished: at("00:10"),
                due: nil, overdue: true),
            Row(id: 101, now: at("19:00"), started: at("07:00"), finished: at("02:00"),
                due: nil, overdue: true),
            // Row 10 after a 09:00 retry restamped lastStarted: the day's first start answers.
            Row(id: 102, multi: true, now: at("19:00"), started: at("09:00"),
                dayFirst: at("07:00"), finished: at("07:20"), due: nil, overdue: false),
            // A workspace created before the paying start is not silenced by its age.
            Row(id: 103, now: at("19:00"), started: at("07:00"), activeSince: at("01:00"),
                due: nil, overdue: true),
            // A finish stamped far in the future (a peer-written file) counts as no finish.
            Row(id: 104, now: at("19:00"), finished: at("19:00", day: 3), due: .fire, overdue: true),
            // Missing jamf-cli profile: the tick stamps the start, the run writes no status.
            Row(id: 105, now: at("19:00"), started: at("07:00"), due: nil, overdue: true),
            // Stand-down: the run finishes with exit 0 and a [partial] line.
            Row(id: 106, now: at("19:00"), started: at("07:00"), finished: at("07:02"),
                due: nil, overdue: false),
            Row(id: 20, now: at("19:00"), activeSince: at("18:30"), due: .fire, overdue: false),
            // 23:58 starts just after midnight and pays the day of its fire: both read today's
            // 23:58 as not yet answered once it passes, and as answered before it does.
            Row(id: 29, cadence: "Daily 23:58", now: at("23:30"), started: at("00:00"),
                paid: at("23:58", day: -1), finished: at("00:05"), due: nil, overdue: false),
            Row(id: 29, cadence: "Daily 23:58", now: at("23:59"), started: at("00:00"),
                paid: at("23:58", day: -1), finished: at("00:05"), due: .fire, overdue: false),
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
            if let paid = row.paid { state.paidDay[useLabel] = paid }
            if let first = row.dayFirst { state.dayFirstStarted[useLabel] = first }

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

    /// Rows 33, 34 and 29: a part run past midnight is no day's first start, so a morning
    /// catch-up that dies leaves its day overdue, and one that finishes does not.
    func testAKilledCatchUpAfterAPartPastMidnightReadsOverdue() throws {
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        let automation = workspace.appendingPathComponent("automation")
        try fm.createDirectory(at: automation, withIntermediateDirectories: true)
        try fm.setAttributes(
            [.creationDate: at("00:00", day: -30)], ofItemAtPath: workspace.path)
        let label = "com.github.tonyyo11.jamf-reports-community.\(profile).nightly"
        let schedule = Schedule(
            name: "nightly", profile: profile, schedule: "Daily 18:00", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label)
        var state = TickState()
        state.noteStarted(label, at: at("18:00", day: -1), reason: .fire,
                          paid: at("18:00", day: -1))
        state.noteStarted(label, at: at("00:00"), reason: .continuation, paid: nil)
        state.noteStarted(label, at: at("08:00"), reason: .catchUp, paid: nil)
        func overdue(finished: String) throws -> Bool {
            let stamp = ISO8601DateFormatter().string(from: at(finished))
            try Data(#"{"success": true, "finished_at": "\#(stamp)"}"#.utf8).write(
                to: automation.appendingPathComponent("\(label)_status.json"))
            let inputs = LaunchAgentService.healthInputs(
                schedules: [schedule], statusProfile: nil, now: at("19:00"), tickState: state,
                refusal: { _ in nil })
            return AutomationHealth.evaluate(inputs: inputs, now: at("19:00"))
                .contains { $0.kind == .overdue }
        }
        let due = TickScheduler.due(
            schedules: [schedule], state: state, runNowLabels: [], now: at("19:00"), wasOff: false)

        XCTAssertTrue(try overdue(finished: "00:20"), "only the part's finish: day unreported")
        XCTAssertFalse(try overdue(finished: "08:30"), "the catch-up's own finish")
        XCTAssertEqual(due.map(\.reason).filter { $0 == .fire || $0 == .catchUp }, [])
    }

    /// A fire that starts just after midnight pays the day before, so the next night's fire starts
    /// on the same date for a new day: if that run dies, the day must read overdue.
    func testARunThatDiesAfterALateStartOnTheSameDateReadsOverdue() throws {
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        let automation = workspace.appendingPathComponent("automation")
        try fm.createDirectory(at: automation, withIntermediateDirectories: true)
        try fm.setAttributes(
            [.creationDate: at("00:00", day: -30)], ofItemAtPath: workspace.path)
        let label = "com.github.tonyyo11.jamf-reports-community.\(profile).nightly"
        let schedule = Schedule(
            name: "nightly", profile: profile, schedule: "Daily 23:58", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label)
        var state = TickState()
        state.noteStarted(label, at: at("00:00"), reason: .fire, paid: at("23:58", day: -1))
        state.noteStarted(label, at: at("23:59"), reason: .fire, paid: at("23:58"))
        let stamp = ISO8601DateFormatter().string(from: at("00:05"))
        try Data(#"{"success": true, "finished_at": "\#(stamp)"}"#.utf8).write(
            to: automation.appendingPathComponent("\(label)_status.json"))

        let inputs = LaunchAgentService.healthInputs(
            schedules: [schedule], statusProfile: nil, now: at("01:00", day: 1), tickState: state,
            refusal: { _ in nil })
        let issues = AutomationHealth.evaluate(inputs: inputs, now: at("01:00", day: 1))

        XCTAssertEqual(issues.filter { $0.kind == .overdue }.count, 1, "\(issues)")
    }

    /// Row 18: two daily entries, started at the first. Today's scheduler rule (any start on the
    /// fire's day answers for it), pinned so a change is a decision.
    func testTwoDailyEntriesAreAnsweredByAnEarlierStartTheSameDay() {
        let entries = [["Hour": 6, "Minute": 0], ["Hour": 18, "Minute": 0]]
        let answered = TickScheduler.fireAnsweredFrom(
            fire: at("18:00"), mode: .snapshotOnly, entries: entries,
            lastStarted: at("06:00"), paidDay: nil, now: at("19:00"))
        XCTAssertEqual(answered, at("06:00"))
    }

    func testFirstStartOfTheDaySurvivesRetriesAndResetsNextDay() {
        var state = TickState()
        state.noteStarted("a", at: at("07:00"), reason: .fire, paid: nil)
        state.noteStarted("a", at: at("09:00"), reason: .retry, paid: nil)
        state.noteStarted("a", at: at("10:00"), reason: .continuation, paid: nil)
        state.noteStarted("a", at: at("11:00"), reason: .runNow, paid: nil)
        XCTAssertEqual(state.dayFirstStarted["a"], at("07:00"))
        XCTAssertEqual(state.lastStarted["a"], at("10:00"))
        state.noteStarted("a", at: at("07:30", day: 1), reason: .catchUp, paid: nil)
        XCTAssertEqual(state.dayFirstStarted["a"], at("07:30", day: 1))
    }

    func testAnOlderStateFileWithoutTheKeyStillDecodes() throws {
        let json = #"{"lastStarted": {"a": "2026-06-10T07:00:00Z"}}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(TickState.self, from: Data(json.utf8))
        XCTAssertNotNil(state.lastStarted["a"])
        XCTAssertTrue(state.dayFirstStarted.isEmpty)
        XCTAssertTrue(state.paidDay.isEmpty)
        XCTAssertTrue(state.openedAt.isEmpty)
        XCTAssertNil(state.busy)
        XCTAssertNil(state.busySpan)
    }
}
