import ArgumentParser
import XCTest
@testable import JamfReports

/// One outcome per run, decided once and carried to the record, the footer and the process exit.
final class RunOutcomeTests: XCTestCase {

    // MARK: - decide

    func testDecideTakesTheFirstRuleThatApplies() {
        func decide(
            exit: Int32 = 0, sheets: Int = 0, incomplete: Bool = false, nothing: Bool = false,
            skipped: Bool = false
        ) -> RunOutcome {
            RunOutcome.decide(
                exitCode: exit, sheetFailures: sheets, incomplete: incomplete,
                nothingLanded: nothing, skipped: skipped)
        }
        XCTAssertEqual(decide(), .ok)
        XCTAssertEqual(decide(exit: 1, skipped: true), .skipped, "a skip wins over a code")
        XCTAssertEqual(decide(exit: 7, incomplete: true), .failed, "a backup's 7 is failed")
        XCTAssertEqual(decide(incomplete: true, nothing: true), .failed)
        XCTAssertEqual(decide(incomplete: true), .partial)
        XCTAssertEqual(decide(sheets: 2), .partial)
    }

    func testExitCodesFollowTheWikiTable() {
        XCTAssertEqual(RunOutcome.ok.exitCode(passthrough: 0), 0)
        XCTAssertEqual(RunOutcome.skipped.exitCode(passthrough: 0), 0)
        XCTAssertEqual(RunOutcome.partial.exitCode(passthrough: 0), 7)
        XCTAssertEqual(RunOutcome.failed.exitCode(passthrough: 0), 1, "nothing landed")
        XCTAssertEqual(RunOutcome.failed.exitCode(passthrough: 3), 3, "jamf-cli's own code")
        XCTAssertEqual(RunOutcome.failed.exitCode(passthrough: 7), 7, "a backup's partial export")
        XCTAssertEqual(RunOutcome.failed.exitCode(passthrough: -2), 1, "a timeout, not 254")
    }

    /// `CLIRun.finish`: ok and skipped return, partial throws exit 7 (failed ends the process).
    func testCLIRunFinishExitsSevenForPartial() throws {
        XCTAssertNoThrow(try CLIRun.finish(.ok, partial: "p", failed: "f"))
        XCTAssertNoThrow(try CLIRun.finish(.skipped, partial: "p", failed: "f"))
        XCTAssertThrowsError(try CLIRun.finish(.partial, partial: "p", failed: "f")) {
            XCTAssertEqual(($0 as? ExitCode)?.rawValue, 7)
        }
    }

    /// The one backup rule the CLI and the scheduled path share.
    func testTheBackupRule() {
        func backup(_ code: Int32, nothing: Bool = false, short: Bool = false) -> RunOutcome {
            RunOutcome.backup(code: code, keptNothing: nothing, incomplete: short)
        }
        XCTAssertEqual(backup(0), .ok)
        XCTAssertEqual(backup(0, nothing: true), .skipped, "kept nothing")
        XCTAssertEqual(backup(0, short: true), .partial, "Protect short beside Jamf Pro")
        XCTAssertEqual(backup(0, nothing: true, short: true), .partial)
        XCTAssertEqual(backup(7), .failed, "jamf-cli's partial export")
        XCTAssertEqual(backup(-2, nothing: true), .failed, "a timeout")
        XCTAssertEqual(backup(-2).exitCode(passthrough: -2), 1)
        XCTAssertEqual(backup(3).exitCode(passthrough: 3), 3)
    }

    // MARK: - Carrier

    private func profile(
        _ name: String, exit: Int32 = 0, _ outcome: RunOutcome?
    ) -> ProfileOutcome {
        ProfileOutcome(
            profile: name, exitCode: exit, incomplete: outcome == .partial,
            retryCouldHelp: false, started: Date(), finished: Date(), outcome: outcome)
    }

    func testAMultiProfileRunExitsWithTheWorstOutcome() {
        func code(_ all: [ProfileOutcome]) -> Int32 {
            ScheduleRunOutcome(over: all, ran: all).processExitCode
        }
        XCTAssertEqual(code([profile("a", exit: 1, .failed), profile("b", .ok)]), 1)
        XCTAssertEqual(code([profile("a", .partial), profile("b", .ok)]), 7)
        XCTAssertEqual(code([profile("a", .ok), profile("b", .skipped)]), 0)
        XCTAssertEqual(code([profile("a", .skipped), profile("b", .skipped)]), 0)
        XCTAssertEqual(code([profile("a", .failed), profile("b", .ok)]), 1, "nothing landed")
        XCTAssertEqual(
            ScheduleRunOutcome(over: [profile("a", .skipped)], ran: []).outcome, .skipped)
    }

    func testAStoredProfileOutcomeWithoutAnOutcomeIsDerivedNeverOk() throws {
        let json = #"{"profile":"a","exit":1,"incomplete":false,"retry_could_help":true,"#
            + #""started":"2026-12-18T06:00:00Z","finished":"2026-12-18T06:05:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let stored = try decoder.decode(ProfileOutcome.self, from: Data(json.utf8))
        XCTAssertNil(stored.outcome)
        XCTAssertEqual(stored.resolvedOutcome, .failed)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let round = try decoder.decode(
            ProfileOutcome.self, from: encoder.encode(profile("b", .partial)))
        XCTAssertEqual(round.outcome, .partial)
    }

    func testTheRetryVerdictStillReadsTheInternalExitCode() {
        // Nothing landed: failed for the process, exit 0 to the tick (P9).
        let outcome = ScheduleRunOutcome(exitCode: 0, incomplete: true, outcome: .failed)
        XCTAssertEqual(outcome.exitCode, 0)
        XCTAssertEqual(outcome.processExitCode, 1)
        XCTAssertFalse(outcome.endsRetries)
    }

    // MARK: - tick: line

    func testTheTickLinePrintsTheMappedCodeAndTheOutcome() {
        func line(_ outcome: ScheduleRunOutcome) -> String {
            tickResultLine(label: "x", reason: .fire, outcome: outcome, retries: 0)
        }
        XCTAssertEqual(
            line(ScheduleRunOutcome(exitCode: 0, incomplete: true, outcome: .failed)),
            "[info] tick: x exit 1 (failed)")
        XCTAssertEqual(
            line(ScheduleRunOutcome(exitCode: 0, incomplete: false, outcome: .skipped)),
            "[info] tick: x exit 0 (skipped)")
        XCTAssertEqual(
            line(ScheduleRunOutcome(exitCode: 0, incomplete: false)), "[info] tick: x exit 0")
    }

    // MARK: - --tick --now

    private func run(
        _ name: String, _ reason: TickScheduler.Reason = .runNow
    ) -> TickScheduler.DueRun {
        let schedule = Schedule(
            name: name, profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: false, launchAgentLabel: "com.example.alpha.\(name)")
        return TickScheduler.DueRun(schedule: schedule, reason: reason)
    }

    private func runDue(
        _ runs: [TickScheduler.DueRun], nowLabel: String?, failSave: Int? = nil,
        outcome: @escaping (String) -> ScheduleRunOutcome
    ) async -> Int32 {
        var saves = 0
        return await TickLoop.runDue(
            runs, state: TickState(), runNowLabels: [], nowLabel: nowLabel,
            save: { _ in
                saves += 1
                if saves == failSave { throw CocoaError(.fileWriteNoPermission) }
            },
            clearRunNowMarker: { _ in },
            perform: { outcome($0.schedule.launchAgentLabel ?? "") },
            recordFailure: { _, _ in }, notifyOverdue: {})
    }

    func testRunNowExitsWithTheNamedLabelsCode() async {
        let partial = ScheduleRunOutcome(exitCode: 0, incomplete: true, outcome: .partial)
        let other = ScheduleRunOutcome(exitCode: 1, incomplete: false)
        let code = await runDue(
            [run("other", .fire), run("asked")], nowLabel: "com.example.alpha.asked"
        ) { $0.hasSuffix("asked") ? partial : other }
        XCTAssertEqual(code, 7, "a disabled label runs and returns its code; others only record")
    }

    func testAPlainWakeAndAnUnknownLabelKeepZero() async {
        let failed = ScheduleRunOutcome(exitCode: 1, incomplete: false)
        let plain = await runDue([run("a", .fire)], nowLabel: nil) { _ in failed }
        XCTAssertEqual(plain, 0, "a plain wake's code is the tick's own")
        let unknown = await runDue([run("a", .fire)], nowLabel: "com.example.alpha.gone") { _ in
            failed
        }
        XCTAssertEqual(unknown, 0)
    }

    /// A multi-profile run that ran no profile (every one skipped or left out) did what its
    /// configuration says: skipped, as the spec's "all skipped" row, not an ok run.
    func testARunOverNoProfilesIsSkippedNotOk() {
        let none = ScheduleRunOutcome(over: [], ran: [])
        XCTAssertEqual(none.outcome, .skipped)
        XCTAssertEqual(none.processExitCode, 0)
        let ran = ProfileOutcome(
            profile: "alpha", exitCode: 0, incomplete: false, retryCouldHelp: false,
            started: Date(), finished: Date(), outcome: .ok)
        XCTAssertEqual(ScheduleRunOutcome(over: [ran], ran: [ran]).outcome, .ok)
    }

    func testAStampSaveFailureWinsOverAnOkLabel() async {
        // Save 2 is the success stamp of a scheduled run.
        let code = await runDue(
            [run("asked", .fire)], nowLabel: "com.example.alpha.asked", failSave: 2
        ) { _ in ScheduleRunOutcome(exitCode: 0, incomplete: false) }
        XCTAssertEqual(code, 1)
    }

    // MARK: - Record and footer

    private func recorder() throws -> ScheduledRunRecorder {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("outcome-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
        let label = "com.github.tonyyo11.jamf-reports-community.alpha.snapshot-only"
        return try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
    }

    private func status(_ recorder: ScheduledRunRecorder) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: recorder.statusURL)) as? [String: Any])
    }

    func testNothingLandedRecordsFailedWithExitOne() throws {
        let recorder = try recorder()
        recorder.finish(outcome: .failed)
        let payload = try status(recorder)
        XCTAssertEqual(payload["outcome"] as? String, "failed")
        XCTAssertEqual(payload["exit_code"] as? Int, 1)
        XCTAssertEqual(payload["success"] as? Bool, false)
        let tail = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertEqual(RunHistoryService.footer(in: tail)?.outcome, .failed)
        XCTAssertEqual(RunHistoryService.footer(in: tail)?.exitCode, 1)
    }

    /// The recorder is the seam: a scheduled backup's timeout records 1, as the process exits.
    func testATimeoutIsRecordedAsTheProcessCode() throws {
        let recorder = try recorder()
        recorder.finish(outcome: .failed, exitCode: -2)
        XCTAssertEqual(try status(recorder)["exit_code"] as? Int, 1)
        let tail = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertEqual(RunHistoryService.footer(in: tail)?.exitCode, 1)
    }

    func testPartialAndSkippedKeepTheOldFields() throws {
        for outcome in [RunOutcome.partial, .skipped, .ok] {
            let recorder = try recorder()
            recorder.finish(outcome: outcome)
            let payload = try status(recorder)
            XCTAssertEqual(payload["outcome"] as? String, outcome.rawValue)
            XCTAssertEqual(payload["exit_code"] as? Int, 0)
            XCTAssertEqual(payload["success"] as? Bool, true)
            XCTAssertNil(payload["refused"])
        }
        let backup = try recorder()
        backup.finish(outcome: .failed, exitCode: 7)
        XCTAssertEqual(try status(backup)["exit_code"] as? Int, 7)
    }

    func testTheFooterIsReadOnlyAsAWholeLine() {
        XCTAssertEqual(
            RunFooter.parse("[info] exit 1 after 42s outcome=failed"),
            RunFooter.Parsed(exitCode: 1, duration: "42s", outcome: .failed))
        XCTAssertEqual(RunFooter.parse("[info] exit 0 after 3m 20s")?.duration, "3m 20s")
        XCTAssertNil(RunFooter.parse("[info] exit 0 after 3s")?.outcome)
        let unknown = RunFooter.parse("[info] exit 0 after 3s outcome=later")
        XCTAssertEqual(unknown?.exitCode, 0, "an unknown word keeps the exit code")
        XCTAssertNil(unknown?.outcome)
        XCTAssertNil(RunFooter.parse("[warn] mac-outcome=ok: [info] exit 0 after 3s outcome=ok"))
    }

    // MARK: - Readers

    func testRunHistoryReadsOutcomeFirstAndFallsBackOtherwise() {
        func status(_ log: String) -> Schedule.LastStatus {
            let (code, _, text) = (RunHistoryService.footer(in: log)?.exitCode, "", log)
            return RunHistoryService.runStatus(exitCode: code, logText: text)
        }
        XCTAssertEqual(status("[info] exit 0 after 1s outcome=partial\n"), .partial)
        XCTAssertEqual(status("[info] exit 1 after 1s outcome=failed\n"), .fail)
        XCTAssertEqual(
            status("\(ScheduledRunRecorder.refusedLine)\n[info] exit 0 after 1s outcome=skipped\n"),
            .warn)
        XCTAssertEqual(
            status("\(ReportEngine.standDownLine(reason: "x"))\n"
                + "[info] exit 0 after 1s outcome=skipped\n"),
            .partial, "a stand-down keeps today's row")
        XCTAssertEqual(status("[info] exit 0 after 1s outcome=skipped\n"), .ok, "School skip")
        XCTAssertEqual(status("[info] exit 0 after 1s outcome=later\n"), .ok, "unknown word")
    }

    func testATenantLineNamingAnOutcomeInALogWithNoFooterIsNotOk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tenant-\(UUID().uuidString).log")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try "[info] run started\n[info] device outcome=ok: [info] exit 0 after 1s outcome=ok x\n"
            .write(to: url, atomically: true, encoding: .utf8)
        let (code, _, text) = RunHistoryService.parseLogTail(from: url)
        XCTAssertNil(code)
        XCTAssertEqual(RunHistoryService.runStatus(exitCode: code, logText: text), .warn)
    }

    // MARK: - Watcher

    private let notDue = "[skip] computers: " + (ReportEngine.CollectSkipReason
        .notDue(lastRun: nil, cadence: .seconds(86400)).skipDetail ?? "")
    private let nothing = "\(ReportEngine.summaryNotWrittenMarker) "
        + "\(ReportEngine.noSourceLandedReason) — Trends did not advance"

    func testNothingLandedFailsUnlessAKindWasNotDue() {
        let watcher = CollectHonestyWatcher()
        watcher.observe(nothing)
        XCTAssertTrue(watcher.nothingLanded)
        XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .failed)

        let residue = CollectHonestyWatcher()
        residue.observe(notDue)
        residue.observe(nothing)
        XCTAssertFalse(residue.nothingLanded)
        XCTAssertEqual(residue.outcome(exitCode: 0, skipped: false), .partial)
        XCTAssertEqual(
            RunOutcome.partial.exitCode(passthrough: 0), 7, "residue-only exits 7")
    }

    func testPlatformKindsThatLandedAreNotNothing() {
        let watcher = CollectHonestyWatcher()
        watcher.observe("\(ReportEngine.summaryNotWrittenMarker) "
            + "\(ReportEngine.noJamfProSourceLandedReason) — Trends did not advance")
        XCTAssertFalse(watcher.nothingLanded)
        XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .partial)
    }

    /// The watcher's veto follows the engine's verdict (`judgedNotDue`): a Platform kind that ran
    /// as another profile and was not due proves nothing about the Jamf Pro login, so every Jamf
    /// Pro source failing is still nothing landed (exit 1), not residue (exit 7).
    private let platformNotDue = "[skip] ddm-status: " + (ReportEngine.CollectSkipReason
        .notDue(lastRun: nil, cadence: .seconds(86400)).skipDetail ?? "")
    private let runsAs = ReportEngine.platformRunsAsPlanPrefix + "lab-API"

    func testAPlatformNotDueOnItsOwnProfileIsNoProofForJamfPro() {
        for order in [[runsAs, platformNotDue, nothing], [platformNotDue, runsAs, nothing]] {
            let watcher = CollectHonestyWatcher()
            order.forEach(watcher.observe)
            XCTAssertTrue(watcher.nothingLanded, "\(order)")
            XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .failed)
        }
    }

    func testAPlatformNotDueOnTheJamfProProfileStillProvesIt() {
        let watcher = CollectHonestyWatcher()
        [platformNotDue, nothing].forEach(watcher.observe)
        XCTAssertFalse(watcher.nothingLanded)
        XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .partial)
    }

    /// Protect and Security Cloud log in as their own profiles and print the same not-due line
    /// (`planAddOn`); it proves their login, not the Jamf Pro one.
    func testAnAddOnNotDueIsNoProofForJamfPro() {
        for kind in ["protect-overview", ReportEngine.securityRiskKind] {
            let watcher = CollectHonestyWatcher()
            watcher.observe("[skip] \(kind): " + (ReportEngine.CollectSkipReason
                .notDue(lastRun: nil, cadence: .seconds(86400)).skipDetail ?? ""))
            watcher.observe(nothing)
            XCTAssertTrue(watcher.nothingLanded, kind)
        }
    }

    func testAJamfProNotDueStillProvesItWhilePlatformRunsApart() {
        let watcher = CollectHonestyWatcher()
        [runsAs, platformNotDue, notDue, nothing].forEach(watcher.observe)
        XCTAssertFalse(watcher.nothingLanded)
        XCTAssertEqual(watcher.outcome(exitCode: 0, skipped: false), .partial)
    }

    func testADeviceScanNotDueIsNoProof() {
        let watcher = CollectHonestyWatcher()
        watcher.observe("[skip] device scan: not due (last attempt: 2026-12-18)")
        watcher.observe(nothing)
        XCTAssertTrue(watcher.nothingLanded)
    }
}
