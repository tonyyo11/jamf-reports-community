import XCTest
import os
@testable import JamfReports

/// The per-schedule half of a tick (`TickLoop.runDue`), with the state file, the
/// runs and the digest replaced by a recorder so the order of effects is visible.
///
/// The rules pinned here: a start the state file cannot remember never runs and
/// never reaches disk later; no stamp failure stops the schedules after it or the
/// overdue digest; and a run-now marker is cleared after its start is saved and
/// before its run, never after, whichever reason the run has.
final class TickLoopTests: XCTestCase {

    private func label(_ name: String) -> String {
        "com.github.tonyyo11.jamf-reports-community.alpha.\(name)"
    }

    private func due(
        _ name: String, _ reason: TickScheduler.Reason = .fire
    ) -> TickScheduler.DueRun {
        let schedule = Schedule(
            name: name, profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label(name)
        )
        return TickScheduler.DueRun(schedule: schedule, reason: reason)
    }

    private func markerDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("run-now-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Drives `TickLoop.runDue` from an empty state; every run ends with `outcome`, by
    /// default exit 0 and complete. With `markerDir`, run-now markers are real files there.
    private func runDue(
        _ runs: [TickScheduler.DueRun], recorder: TickLoopRecorder, markerDir: URL? = nil,
        runNowLabels: Set<String> = [],
        outcome: ScheduleRunOutcome = ScheduleRunOutcome(exitCode: 0, incomplete: false)
    ) async -> Int32 {
        await TickLoop.runDue(
            runs, state: TickState(), runNowLabels: runNowLabels,
            save: { try recorder.save($0) },
            clearRunNowMarker: { label in
                recorder.cleared(label)
                if let markerDir { TickRunner.clearRunNowMarker(label: label, dir: markerDir) }
            },
            perform: { run in
                let label = run.schedule.launchAgentLabel ?? ""
                let onDisk = markerDir.map {
                    FileManager.default.fileExists(atPath: $0.appendingPathComponent(label).path)
                } ?? false
                recorder.ran(label, markerOnDisk: onDisk)
                return outcome
            },
            recordFailure: { recorder.failure($0.launchAgentLabel ?? "", $1) },
            notifyOverdue: { recorder.digest() })
    }

    // MARK: - Clean tick

    func testACleanTickStampsEachRunAndExitsZeroAfterTheDigest() async {
        let recorder = TickLoopRecorder()
        let code = await runDue([due("first"), due("second")], recorder: recorder)

        XCTAssertEqual(code, 0)
        XCTAssertEqual(recorder.events, [
            .saved, .ran(label("first")), .saved,
            .saved, .ran(label("second")), .saved,
            .digest,
        ], "a calendar fire has no marker to clear")
    }

    // MARK: - Lock given up mid-wake

    /// A run that outlasts the lock's time limit gives the lock up; the schedules after it
    /// stay unstamped and unrun, still due at the next wake, and the digest still goes out.
    func testSchedulesAfterAGivenUpLockWaitForTheNextWake() async {
        let recorder = TickLoopRecorder()
        let held = HoldFlag()
        let code = await TickLoop.runDue(
            [due("first"), due("second")], state: TickState(), runNowLabels: [],
            save: { try recorder.save($0) },
            clearRunNowMarker: { _ in },
            perform: { run in
                recorder.ran(run.schedule.launchAgentLabel ?? "", markerOnDisk: false)
                held.lose()
                return ScheduleRunOutcome(exitCode: 0, incomplete: false)
            },
            recordFailure: { _, _ in },
            holdsLock: { held.holds },
            notifyOverdue: { recorder.digest() })

        XCTAssertEqual(code, 0)
        XCTAssertEqual(recorder.events, [.saved, .ran(label("first")), .saved, .digest])
    }

    // MARK: - Stamp failures

    func testAFailedStartStampSkipsOnlyThatScheduleAndIsNeverPersisted() async {
        // Save 1 is `first`'s start stamp.
        let recorder = TickLoopRecorder(failingSaves: [1])
        let code = await runDue([due("first"), due("second")], recorder: recorder)

        XCTAssertEqual(code, 1)
        XCTAssertEqual(recorder.events, [
            .saveFailed,
            .saved, .ran(label("second")), .saved,
            .digest,
        ])
        XCTAssertFalse(recorder.saved.isEmpty)
        for state in recorder.saved {
            XCTAssertNil(state.lastStarted[label("first")],
                         "a start that never happened must not reach disk with a later save")
        }
    }

    func testAFailedSuccessStampDoesNotStopTheSchedulesAfterIt() async {
        // Save 1 is `first`'s start stamp, save 2 its success.
        let recorder = TickLoopRecorder(failingSaves: [2])
        let code = await runDue([due("first"), due("second")], recorder: recorder)

        XCTAssertEqual(code, 1)
        XCTAssertEqual(recorder.events, [
            .saved, .ran(label("first")), .saveFailed,
            .saved, .ran(label("second")), .saved,
            .digest,
        ])
        // The run happened, so the next save that works records its success.
        XCTAssertNotNil(recorder.saved.last?.lastSucceeded[label("first")])
        XCTAssertNotNil(recorder.saved.last?.lastSucceeded[label("second")])
    }

    func testTheOverdueDigestStillRunsAfterAStampFailure() async {
        let recorder = TickLoopRecorder(failingSaves: [1])
        let code = await runDue([due("only")], recorder: recorder)

        XCTAssertEqual(code, 1)
        XCTAssertEqual(recorder.events, [.saveFailed, .digest])
    }

    // MARK: - Run History (#226 5d)

    /// The agent's stderr goes nowhere, so each stamp failure is also handed to Run History
    /// with the schedule it belongs to and the error's domain and code. Run History sits in the
    /// workspace, which other Macs can read, so the error's text (here it names this Mac's home
    /// folder, as Foundation's can) stays out of the record.
    func testAFailedStartStampIsRecordedForItsSchedule() async throws {
        let recorder = TickLoopRecorder(failingSaves: [1])
        _ = await runDue([due("first"), due("second")], recorder: recorder)

        XCTAssertEqual(recorder.failures.map(\.label), [label("first")])
        let message = try XCTUnwrap(recorder.failures.first?.message)
        XCTAssertTrue(message.contains("skipped \(label("first"))"), message)
        XCTAssertTrue(message.contains("tick-state.json (TickLoopTests 1)"), message)
        XCTAssertFalse(message.contains(NSHomeDirectory()), message)
        XCTAssertFalse(message.contains(TickLoopRecorder.saveErrorText), message)
    }

    func testAFailedSuccessStampIsRecordedForItsSchedule() async throws {
        let recorder = TickLoopRecorder(failingSaves: [2])
        _ = await runDue([due("first"), due("second")], recorder: recorder)

        XCTAssertEqual(recorder.failures.map(\.label), [label("first")])
        let message = try XCTUnwrap(recorder.failures.first?.message)
        XCTAssertTrue(message.contains("succeeded, but the success could not be recorded"),
                      message)
        XCTAssertTrue(message.contains("tick-state.json (TickLoopTests 1)"), message)
        XCTAssertFalse(message.contains(NSHomeDirectory()), message)
        XCTAssertFalse(message.contains(TickLoopRecorder.saveErrorText), message)
    }

    func testACleanTickRecordsNoFailure() async {
        let recorder = TickLoopRecorder()
        _ = await runDue([due("first")], recorder: recorder)
        XCTAssertTrue(recorder.failures.isEmpty)
    }

    // MARK: - Incomplete, with nothing a retry could fetch (#207)

    /// The retry flag alone ends the retries; `incomplete` still names the run.
    func testAnIncompleteRunWithNothingToRetryEndsTheRetries() async {
        let recorder = TickLoopRecorder()
        _ = await runDue(
            [due("first")], recorder: recorder,
            outcome: ScheduleRunOutcome(exitCode: 0, incomplete: true, retryCouldHelp: false))
        XCTAssertNotNil(recorder.saved.last?.lastSucceeded[label("first")])
    }

    func testAnIncompleteRunWithSomethingToRetryKeepsRetrying() async {
        let recorder = TickLoopRecorder()
        _ = await runDue(
            [due("first")], recorder: recorder,
            outcome: ScheduleRunOutcome(exitCode: 0, incomplete: true, retryCouldHelp: true))
        XCTAssertNil(recorder.saved.last?.lastSucceeded[label("first")])
    }

    /// A failed run whose failure a retry repeats is remembered for the hourly retries, and the
    /// next success forgets it.
    func testAFailureARetryRepeatsIsRecordedAndASuccessClearsIt() async {
        let recorder = TickLoopRecorder()
        _ = await runDue(
            [due("first")], recorder: recorder,
            outcome: ScheduleRunOutcome(exitCode: 1, incomplete: false, retryCouldHelp: false))
        XCTAssertEqual(recorder.saved.last?.retryWouldRepeat, [label("first")])
        var state = recorder.saved.last ?? TickState()
        state.noteSucceeded(label("first"), startedAt: Date())
        XCTAssertTrue(state.retryWouldRepeat.isEmpty)
    }

    func testTheRunNowLineStillSaysIncomplete() {
        let outcome = ScheduleRunOutcome(exitCode: 0, incomplete: true, retryCouldHelp: false)
        XCTAssertEqual(
            tickResultLine(label: "x", reason: .fire, outcome: outcome, retries: 0),
            "[info] tick: x exit 7 (incomplete)")
    }

    // MARK: - Run-now markers

    func testARunNowMarkerSurvivesAFailedStartStamp() async throws {
        let dir = markerDir()
        try TickRunner.requestRunNow(label: label("asked"), dir: dir)
        let recorder = TickLoopRecorder(failingSaves: [1])
        let code = await runDue(
            [due("asked", .runNow)], recorder: recorder, markerDir: dir,
            runNowLabels: [label("asked")])

        XCTAssertEqual(code, 1)
        XCTAssertEqual(recorder.events, [.saveFailed, .digest], "an unstamped run never starts")
        XCTAssertEqual(TickRunner.pendingRunNowLabels(dir: dir), [label("asked")],
                       "the request must still be queued for the next wake")
    }

    func testARunNowMarkerIsClearedBeforeItsRunStarts() async throws {
        let dir = markerDir()
        try TickRunner.requestRunNow(label: label("asked"), dir: dir)
        let recorder = TickLoopRecorder()
        let code = await runDue(
            [due("asked", .runNow)], recorder: recorder, markerDir: dir,
            runNowLabels: [label("asked")])

        XCTAssertEqual(code, 0)
        XCTAssertEqual(recorder.events, [
            .saved, .cleared(label("asked")), .ran(label("asked")), .digest,
        ], "cleared once the start is saved, and before the run")
        XCTAssertEqual(recorder.markerOnDiskAtRunStart, [false],
                       "a run that crashes the process must not leave a marker to re-run it")
        XCTAssertTrue(TickRunner.pendingRunNowLabels(dir: dir).isEmpty)
    }

    /// A Run now writes nothing to the state, failed or not: it pays no day and ends no retry.
    func testARunNowWritesNothingToTheState() async {
        for outcome in [
            ScheduleRunOutcome(exitCode: 0, incomplete: false),
            ScheduleRunOutcome(exitCode: 1, incomplete: false, retryCouldHelp: false),
        ] {
            let recorder = TickLoopRecorder()
            _ = await runDue(
                [due("asked", .runNow)], recorder: recorder, runNowLabels: [label("asked")],
                outcome: outcome)
            XCTAssertFalse(recorder.saved.isEmpty)
            for state in recorder.saved {
                XCTAssertTrue(state.lastStarted.isEmpty)
                XCTAssertTrue(state.lastSucceeded.isEmpty)
                XCTAssertTrue(state.retryCount.isEmpty)
                XCTAssertTrue(state.retryWouldRepeat.isEmpty)
            }
        }
    }

    /// A marker whose label is due anyway runs under the due reason and is cleared the same way.
    func testAMarkerOnADueFireIsClearedBeforeTheFireRuns() async throws {
        let dir = markerDir()
        try TickRunner.requestRunNow(label: label("asked"), dir: dir)
        let recorder = TickLoopRecorder()
        _ = await runDue(
            [due("asked", .fire)], recorder: recorder, markerDir: dir,
            runNowLabels: [label("asked")])

        XCTAssertEqual(recorder.events, [
            .saved, .cleared(label("asked")), .ran(label("asked")), .saved, .digest,
        ])
        XCTAssertEqual(recorder.markerOnDiskAtRunStart, [false])
        XCTAssertNotNil(recorder.saved.last?.lastSucceeded[label("asked")])
    }
}

private final class HoldFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var holds: Bool { lock.withLock { value } }
    func lose() { lock.withLock { value = false } }
}

/// Stands in for the state file, the runs and the digest, recording the order they
/// happen in. `failingSaves` are the 1-based save attempts that fail.
private final class TickLoopRecorder: @unchecked Sendable {
    enum Event: Equatable {
        case saved, saveFailed, cleared(String), ran(String), digest
    }

    private let lock = NSLock()
    private let failingSaves: Set<Int>
    private var saveAttempts = 0
    private var _events: [Event] = []
    private var _saved: [TickState] = []
    private var _markerOnDisk: [Bool] = []
    private var _failures: [(label: String, message: String)] = []

    /// What a failed save throws; it names the home folder, as Foundation's text can, so a
    /// test can check the recorded message leaves it out.
    static let saveErrorText = "disk full in \(NSHomeDirectory())/Library"

    init(failingSaves: Set<Int> = []) {
        self.failingSaves = failingSaves
    }

    /// `TickState.save`'s contract: throws when the stamps did not reach disk.
    func save(_ state: TickState) throws {
        let failed = lock.withLock { () -> Bool in
            saveAttempts += 1
            guard !failingSaves.contains(saveAttempts) else {
                _events.append(.saveFailed)
                return true
            }
            _events.append(.saved)
            _saved.append(state)
            return false
        }
        if failed {
            throw NSError(domain: "TickLoopTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: Self.saveErrorText])
        }
    }

    func failure(_ label: String, _ message: String) {
        lock.withLock { _failures.append((label, message)) }
    }

    func cleared(_ label: String) {
        lock.withLock { _events.append(.cleared(label)) }
    }

    func ran(_ label: String, markerOnDisk: Bool) {
        lock.withLock {
            _events.append(.ran(label))
            _markerOnDisk.append(markerOnDisk)
        }
    }

    func digest() {
        lock.withLock { _events.append(.digest) }
    }

    var events: [Event] { lock.withLock { _events } }
    var saved: [TickState] { lock.withLock { _saved } }
    var markerOnDiskAtRunStart: [Bool] { lock.withLock { _markerOnDisk } }
    var failures: [(label: String, message: String)] { lock.withLock { _failures } }
}

/// R5: `runDue` asks to retire a schedule's pre-2.8 plist only after a run that did its work
/// to the end, while the tick still holds the lock (case matrix R1-R5, R9).
final class TickLoopRetireTests: XCTestCase {
    private let label = "com.github.tonyyo11.jamf-reports-community.alpha.daily"

    private func run(_ reason: TickScheduler.Reason = .fire) -> TickScheduler.DueRun {
        TickScheduler.DueRun(schedule: Schedule(
            name: "daily", profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label), reason: reason)
    }

    private static let done = ScheduleRunOutcome(exitCode: 0, incomplete: false, ranToEnd: true)

    /// The labels `runDue` asked to retire, and `<label> kept: <reason>` for one it asked to
    /// keep with a reason.
    private func retired(
        _ due: TickScheduler.DueRun, outcome: ScheduleRunOutcome = done,
        state: TickState = TickState(), losesLock: Bool = false
    ) async -> [String] {
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let held = HoldFlag()
        _ = await TickLoop.runDue(
            [due], state: state, runNowLabels: due.reason == .runNow ? [label] : [],
            save: { _ in }, clearRunNowMarker: { _ in },
            perform: { _ in
                if losesLock { held.lose() }
                return outcome
            },
            recordFailure: { _, _ in }, holdsLock: { held.holds },
            retireLegacyPlist: { schedule, kept in
                let label = schedule.launchAgentLabel ?? ""
                asked.withLock { $0.append(kept.map { "\(label) kept: \($0)" } ?? label) }
            },
            notifyOverdue: {})
        return asked.withLock { $0 }
    }

    func testAFireOrCatchUpThatSucceededRetiresItsPlist() async {
        let fire = await retired(run(.fire))
        let catchUp = await retired(run(.catchUp))
        XCTAssertEqual(fire, [label])
        XCTAssertEqual(catchUp, [label])
    }

    func testARunNowThatSucceededRetiresItsPlist() async {
        let asked = await retired(run(.runNow))
        XCTAssertEqual(asked, [label])
    }

    func testARunStoppedOnItsBudgetIsNotRetired() async {
        let stopped = ScheduleRunOutcome(
            exitCode: 0, incomplete: false, stop: .budget, left: ["computers"], ranToEnd: true)
        let fire = await retired(run(.fire), outcome: stopped)
        let runNow = await retired(run(.runNow), outcome: stopped)
        XCTAssertEqual(fire, [], "the split day is open")
        XCTAssertEqual(runNow, [], "a Run now records no split day, but its run stopped")
    }

    /// A continuation that finished one profile while another still has sources left today.
    func testAContinuationWhileAnotherProfilesSplitDayIsOpenIsNotRetired() async {
        let now = Date()
        var state = TickState()
        state.splitDay[label] = SplitDay(
            day: Calendar.current.startOfDay(for: now),
            profiles: ["beta": SplitDay.ProfileProgress(
                planned: ["computers"], left: ["computers"], lastFinished: now)],
            failed: false)
        let alpha = ProfileOutcome(
            profile: "alpha", exitCode: 0, incomplete: false, retryCouldHelp: false,
            started: now, finished: now)
        let outcome = ScheduleRunOutcome(
            exitCode: 0, incomplete: false, profiles: [alpha], considered: ["alpha", "beta"],
            ranToEnd: true)
        let asked = await retired(run(.continuation), outcome: outcome, state: state)
        XCTAssertEqual(asked, [])
    }

    func testAMultiProfileRetryWithAStoredIncompleteOutcomeIsNotRetired() async {
        let now = Date()
        var state = TickState()
        state.profileOutcomes[label] = [ProfileOutcome(
            profile: "beta", exitCode: 0, incomplete: true, retryCouldHelp: true,
            started: now, finished: now)]
        let alpha = ProfileOutcome(
            profile: "alpha", exitCode: 0, incomplete: false, retryCouldHelp: false,
            started: now, finished: now)
        let outcome = ScheduleRunOutcome(
            exitCode: 0, incomplete: false, profiles: [alpha], considered: ["alpha", "beta"],
            ranToEnd: true)
        let asked = await retired(run(.retry), outcome: outcome, state: state)
        XCTAssertEqual(asked, [])
    }

    func testAnIncompleteOrFailedRunIsNotRetired() async {
        let incomplete = await retired(
            run(), outcome: ScheduleRunOutcome(exitCode: 0, incomplete: true, ranToEnd: true))
        let failed = await retired(
            run(), outcome: ScheduleRunOutcome(exitCode: 1, incomplete: false, ranToEnd: true))
        XCTAssertEqual(incomplete, [])
        XCTAssertEqual(failed, [])
    }

    func testARefusedRunIsNotRetiredAndSaysWhy() async {
        let verdict = ScheduleRunOutcome.retireVerdict([("alpha", .refused)])
        let asked = await retired(run(), outcome: ScheduleRunOutcome(
            exitCode: 0, incomplete: false, ranToEnd: verdict.ranToEnd,
            notRetiredReason: verdict.reason))
        XCTAssertEqual(asked, ["\(label) kept: \(verdict.reason ?? "")"])
        XCTAssertFalse(verdict.ranToEnd, "exit 0 from a refusal is not a run that did its work")
    }

    /// A workspace the run refuses every time does not hold back the schedule's other profiles.
    func testAnAllProfilesRunBesideAnAlwaysRefusedWorkspaceRetires() async {
        let verdict = ScheduleRunOutcome.retireVerdict([("alpha", .finished), ("beta", .refused)])
        XCTAssertTrue(verdict.ranToEnd)
        XCTAssertNil(verdict.reason)
        let asked = await retired(run(), outcome: ScheduleRunOutcome(
            exitCode: 0, incomplete: false, ranToEnd: verdict.ranToEnd,
            notRetiredReason: verdict.reason))
        XCTAssertEqual(asked, [label])
    }

    func testAnAttemptedProfileThatDidNotFinishKeepsThePlistAndSaysWhich() async {
        let verdict = ScheduleRunOutcome.retireVerdict(
            [("alpha", .finished), ("beta", .unfinished), ("gamma", .refused)])
        XCTAssertFalse(verdict.ranToEnd)
        let reason = verdict.reason ?? ""
        XCTAssertTrue(reason.contains("beta") && !reason.contains("gamma"), reason)
        let asked = await retired(run(), outcome: ScheduleRunOutcome(
            exitCode: 0, incomplete: false, ranToEnd: verdict.ranToEnd,
            notRetiredReason: verdict.reason))
        XCTAssertEqual(asked, ["\(label) kept: \(reason)"])
    }

    /// A stop the tick does not continue (a manual refresh, any Protect-only stop) still means
    /// the run was cut short, whatever it set before the stop.
    func testARunCutShortByAManualRefreshIsUnfinished() {
        let progress = ReportEngine.RunProgress()
        progress.ranToEnd = true
        progress.recordStop(.manualRefresh(sameWorkspaceFull: true), left: ["computers"])
        XCTAssertEqual(progress.runEnd, .unfinished)
    }

    func testARunThatAttemptedNoProfileDoesNotRetire() {
        let verdict = ScheduleRunOutcome.retireVerdict([("alpha", .refused), ("beta", .refused)])
        XCTAssertFalse(verdict.ranToEnd)
        XCTAssertNotNil(verdict.reason)
        XCTAssertFalse(ScheduleRunOutcome.retireVerdict([]).ranToEnd)
    }

    func testARunThatLostTheLockIsNotRetired() async {
        let asked = await retired(run(), losesLock: true)
        XCTAssertEqual(asked, [])
    }
}
