import XCTest
@testable import JamfReports

/// The cause of a failed scheduled run, from the error that ended it to the row that shows it.
/// A thrown error ends a run with exit 1, which reads "usually a network error" whether the
/// secret was rotated, jamf-cli is gone or a folder was refused; the run now records the cause as
/// one closed word beside the exit code.
final class RunFailureCauseTests: XCTestCase {

    private let fm = FileManager.default
    private let profile = "causeprofile"
    private let label = "com.github.tonyyo11.jamf-reports-community.causeprofile.nightly"
    nonisolated(unsafe) private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = fm.temporaryDirectory.appendingPathComponent(
            "jrc-cause-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let root { try? fm.removeItem(at: root) }
        try super.tearDownWithError()
    }

    // MARK: - The classifier

    func testAConfirmedRejectionIsASignInFailure() {
        XCTAssertEqual(
            RunFailureCause(error: ReportEngineError.authExpired(profile: "p", failedCount: 3)),
            .signInRejected)
    }

    /// jamf-cli exits 3 for a rejected sign-in and also when the server cannot be reached while
    /// it asks for a token, so a bare exit 3 says nothing about the credentials.
    func testABareExitThreeIsNotASignInFailure() {
        XCTAssertNil(RunFailureCause(error: ReportEngineError.collectFailed(
            kind: "computers", exitCode: CLIBridge.exitCodeUnauthorized)))
    }

    func testAPermissionOrATimeoutExitNamesItsCause() {
        XCTAssertEqual(
            RunFailureCause(error: ReportEngineError.collectFailed(
                kind: "computers", exitCode: CLIBridge.exitCodePermissionDenied)),
            .permissionDenied)
        XCTAssertEqual(
            RunFailureCause(error: ReportEngineError.collectFailed(
                kind: "computers", exitCode: CLIBridge.exitCodeTimedOut)),
            .timedOut)
        XCTAssertNil(RunFailureCause(error: ReportEngineError.collectFailed(
            kind: "computers", exitCode: 1)))
    }

    func testADeadRunNamesItsCauseWhenItHasOne() {
        func dead(_ cause: ReportEngine.DeadRunCause) -> RunFailureCause? {
            RunFailureCause(error: ReportEngineError.collectDead(
                profile: "p", failedCount: 4, cause: cause))
        }
        XCTAssertEqual(dead(.noPermission), .permissionDenied)
        XCTAssertEqual(dead(.keychainLocked), .keychainLocked)
        // An outage is the exit code's wording, and a rejected environment ID has no word yet.
        XCTAssertNil(dead(.outage))
        XCTAssertNil(dead(.rejectedID))
    }

    func testAMissingOrOutOfDateJamfCLI() {
        XCTAssertEqual(RunFailureCause(error: ReportEngineError.jamfCLINotFound), .jamfCLIMissing)
        XCTAssertEqual(RunFailureCause(error: CLIBridgeError.executableNotFound), .jamfCLIMissing)
        XCTAssertEqual(
            RunFailureCause(error: ReportEngineError.jamfCLITooOld(installed: "1.0.0")),
            .jamfCLITooOld)
    }

    func testAnUnreadableConfigAndARefusedWorkspace() {
        let url = URL(fileURLWithPath: "/nowhere/config.yaml")
        XCTAssertEqual(
            RunFailureCause(error: ConfigLoader.LoadError.fileNotFound(url)), .configUnreadable)
        XCTAssertEqual(
            RunFailureCause(error: CLIBridgeError.configLoadFailed(path: "config.yaml", detail: nil)),
            .configUnreadable)
        XCTAssertEqual(
            RunFailureCause(error: ReportEngineError.reportFolderUnavailable("p")),
            .workspaceRefused)
        XCTAssertEqual(
            RunFailureCause(error: CLIBridgeError.workspaceMissing(profile: "p")),
            .workspaceRefused)
        XCTAssertEqual(
            RunFailureCause(error: WorkspacePaths.PathError.invalidProfile("p")),
            .workspaceRefused)
    }

    func testAnErrorThatQuotesALockedKeychainIsOne() {
        struct Quoting: Error, LocalizedError {
            var errorDescription: String? {
                "jamf-cli failed: User interaction is not allowed. keychain"
            }
        }
        XCTAssertEqual(RunFailureCause(error: Quoting()), .keychainLocked)
    }

    func testAnUnknownErrorHasNoCause() {
        struct Unknown: Error {}
        XCTAssertNil(RunFailureCause(error: Unknown()))
        XCTAssertNil(RunFailureCause(error: ReportEngineError.noCachedData(root, refused: nil)))
    }

    /// The word is what a status file holds, so renaming a case orphans every stored record.
    func testTheStoredWordsAreFixed() {
        XCTAssertEqual(
            RunFailureCause.allCases.map(\.rawValue),
            ["signInRejected", "permissionDenied", "timedOut", "keychainLocked",
             "jamfCLIMissing", "jamfCLITooOld", "configUnreadable", "workspaceRefused"])
    }

    // MARK: - The sentence

    func testEveryCauseHasItsOwnSentenceAndNamesNoPath() {
        let texts = RunFailureCause.allCases.map { $0.text(operation: "Last run") }
        for (cause, text) in zip(RunFailureCause.allCases, texts) {
            XCTAssertTrue(text.hasPrefix("Last run failed: "), "\(cause): \(text)")
            XCTAssertFalse(text.contains("/"), "\(cause): \(text)")
        }
        XCTAssertEqual(Set(texts).count, texts.count)
    }

    /// Tony's wording for a rotated secret: say where to check it.
    func testASignInFailureSaysToCheckTheAPIClientAndItsSecret() {
        let text = RunFailureCause.signInRejected.text(operation: "Last run")
        XCTAssertTrue(text.contains("API client"), text)
        XCTAssertTrue(text.contains("secret"), text)
        XCTAssertTrue(text.contains("Data Sources"), text)
    }

    func testAPermissionAndATimeoutReuseTheExitCodeSentences() {
        XCTAssertEqual(
            RunFailureCause.permissionDenied.text(operation: "Last run"),
            CLIBridge.explainExit(CLIBridge.exitCodePermissionDenied, operation: "Last run"))
        XCTAssertEqual(
            RunFailureCause.timedOut.text(operation: "Last run"),
            CLIBridge.explainExit(CLIBridge.exitCodeTimedOut, operation: "Last run"))
        XCTAssertTrue(
            RunFailureCause.keychainLocked.text(operation: "Last run")
                .contains(CLIBridge.keychainLockedDetail))
    }

    // MARK: - The recorder writes it

    private func statusJSON(_ recorder: ScheduledRunRecorder) throws -> [String: Any] {
        let data = try Data(contentsOf: recorder.statusURL)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAFailedRunRecordsItsCause() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .failed, exitCode: 1, failureCause: .signInRejected)
        let json = try statusJSON(recorder)
        XCTAssertEqual(json["failure_cause"] as? String, "signInRejected")
        // The exit code stays what it was: the tick and Run History read it.
        XCTAssertEqual(json["exit_code"] as? Int, 1)
    }

    /// A cause belongs to a failure: a run that did not fail records none, whatever it was handed.
    func testARunThatDidNotFailRecordsNoCause() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        for outcome: RunOutcome in [.ok, .partial, .skipped] {
            let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
            recorder.finish(outcome: outcome, failureCause: .timedOut)
            XCTAssertNil(try statusJSON(recorder)["failure_cause"], "\(outcome)")
        }
    }

    /// The next run rewrites the whole record, so a cause outlives only the failure it names.
    func testTheNextSuccessDropsTheCause() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let failed = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        failed.finish(outcome: .failed, exitCode: 1, failureCause: .jamfCLIMissing)
        XCTAssertNotNil(try statusJSON(failed)["failure_cause"])
        let next = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        next.finish(outcome: .ok)
        XCTAssertNil(try statusJSON(next)["failure_cause"])
    }

    /// The run's attention items are committed into this same file after `finish`; they keep the
    /// rest of the record, so the cause is still there.
    func testAnAttentionCommitAfterTheRunKeepsTheCause() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .failed, exitCode: 1, failureCause: .configUnreadable)
        let log = AttentionLog(profile: profile, usesAppRecord: false)
        log.record(into: recorder.statusURL, runLog: nil)
        AttentionLog.$current.withValue(log) {
            AttentionLog.raise(.runLogNotWritten, "This run could not write its run log.")
        }
        log.commit()
        let json = try statusJSON(recorder)
        XCTAssertNotNil(json["attention"], "the commit wrote nothing, so this proves nothing")
        XCTAssertEqual(json["failure_cause"] as? String, "configUnreadable")
    }

    /// `scheduledRunSingleBody` has no test that drives it, so the wiring is pinned in the source:
    /// every place it ends a run as failed on a thrown error passes a cause (nil when the error
    /// names none). The finishes that pass a variable outcome (a backup's real exit, nothing
    /// landed) are not matched: their exit code or their own verdict is what the row reads.
    func testEveryFailedFinishInTheScheduledRunPassesACause() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/HeadlessRun.swift"),
            encoding: .utf8)
        let calls = try NSRegularExpression(
            pattern: #"\bfinish\(\s*\.failed[^)]*\)"#, options: [])
        let found = calls.matches(in: source, range: NSRange(source.startIndex..., in: source))
            .compactMap { Range($0.range, in: source).map { String(source[$0]) } }
        XCTAssertGreaterThanOrEqual(found.count, 4, "the scan found too few finish sites")
        for call in found {
            XCTAssertTrue(call.contains("failureCause:"), call)
        }
    }

    // MARK: - The reader decodes it

    private func schedule(multi: Bool = false) -> Schedule {
        Schedule(
            name: "nightly", profile: multi ? "" : profile, schedule: "Daily 06:00",
            cadence: "custom", mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok,
            artifacts: [], enabled: true, launchAgentLabel: label,
            multiTarget: multi ? MultiTarget(scope: .all) : nil)
    }

    private func plantStatus(_ body: String) throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let folder = workspace.appendingPathComponent("automation", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: folder.appendingPathComponent("\(label)_status.json"))
    }

    private func input(multi: Bool = false) -> LaunchAgentService.ScheduleHealthInput? {
        LaunchAgentService.healthInputs(
            schedules: [schedule(multi: multi)], statusProfile: multi ? profile : nil,
            now: Date(), refusal: { _ in nil }).first
    }

    func testTheHealthInputCarriesTheRecordedCause() throws {
        try plantStatus(#"""
            {"success": false, "exit_code": 1, "failure_cause": "signInRejected",
             "finished_at": "2026-12-22T06:00:00Z"}
            """#)
        XCTAssertEqual(input()?.lastRunCause, .signInRejected)
        XCTAssertEqual(input()?.lastRunExitCode, 1)
        XCTAssertEqual(input(multi: true)?.lastRunCause, .signInRejected)
    }

    /// A word this build does not know, or a sentence a peer planted, is no cause: only the
    /// closed words are read, so nothing a file says is ever shown as text.
    func testAnUnknownWordOrASentenceIsNoCause() throws {
        for planted in ["somethingNew", "Your secret was rotated; call 555-0100", ""] {
            try plantStatus(#"""
                {"success": false, "exit_code": 1, "failure_cause": "\#(planted)",
                 "finished_at": "2026-12-22T06:00:00Z"}
                """#)
            XCTAssertNil(input()?.lastRunCause, planted)
        }
        try plantStatus(#"{"success": false, "exit_code": 1, "failure_cause": 7}"#)
        XCTAssertNil(input()?.lastRunCause)
    }

    func testARecordWithNoCauseReadsAsNone() throws {
        try plantStatus(#"{"success": false, "exit_code": 1}"#)
        XCTAssertNil(input()?.lastRunCause)
    }

    // MARK: - The issue carries it and the rows say it

    private func failingInput(
        cause: RunFailureCause?, exit: Int32? = 1
    ) -> LaunchAgentService.ScheduleHealthInput {
        LaunchAgentService.ScheduleHealthInput(
            label: label, displayName: "Nightly", enabled: true, profile: profile,
            expectedFire: nil, lastRunFinishedAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastRunSuccess: false, lastRunExitCode: exit, lastRunCause: cause)
    }

    func testAFailingIssueCarriesTheCause() {
        let issues = AutomationHealth.evaluate(
            inputs: [failingInput(cause: .signInRejected)],
            now: Date(timeIntervalSince1970: 1_800_003_600))
        XCTAssertEqual(issues.first?.kind, .failing)
        XCTAssertEqual(issues.first?.lastRunCause, .signInRejected)
    }

    func testTheCauseOutranksTheExitCodeAndTheExitCodeOutranksNothing() {
        func issue(_ cause: RunFailureCause?, _ exit: Int32?) -> AutomationHealthIssue {
            AutomationHealthIssue(
                label: label, displayName: "Nightly", kind: .failing, expectedFire: nil,
                lastRunFinishedAt: nil, lastRunExitCode: exit, lastRunCause: cause)
        }
        let withCause = issue(.signInRejected, 1).failureCauseText(operation: "Last run")
        XCTAssertEqual(withCause, RunFailureCause.signInRejected.text(operation: "Last run"))
        XCTAssertFalse(try XCTUnwrap(withCause).contains("network"))
        XCTAssertEqual(
            issue(nil, 5).failureCauseText(operation: "Last run"),
            CLIBridge.explainExit(5, operation: "Last run"))
        XCTAssertNil(issue(nil, nil).failureCauseText(operation: "Last run"))
    }

    /// The row on the Automation screen reads the cause through the one function the Overview
    /// line and the banner read it through.
    func testTheAutomationRowReadsTheCauseThroughTheIssue() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/AutomationView.swift"),
            encoding: .utf8)
        XCTAssertTrue(source.contains("issue.failureCauseText("))
        XCTAssertFalse(source.contains("CLIBridge.explainExit($0, operation: L(\"Last run\"))"))
    }
}
