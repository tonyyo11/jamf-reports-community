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
        XCTAssertEqual(dead(.credentialsRejected), .signInRejected)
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
            .folderRefused)
        XCTAssertEqual(
            RunFailureCause(error: CLIBridgeError.workspaceMissing(profile: "p")),
            .folderRefused)
        XCTAssertEqual(
            RunFailureCause(error: CLIBridgeError.directoryOperationFailed(path: "/x")),
            .folderRefused)
    }

    /// A full disk is one cause wherever a run meets it: before a backup starts, or in a folder
    /// or file it could not write.
    func testAFullDiskIsTheSameCauseHoweverTheRunMetIt() {
        let wrapped = CocoaError(
            .fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        let written: [any Error] = [
            CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC), POSIXError(.EDQUOT), wrapped,
        ]
        for error in written {
            XCTAssertEqual(CLIBridgeError.folderFailure(path: "/x", error), .diskFull, "\(error)")
            XCTAssertEqual(RunFailureCause(error: error), .diskFull, "\(error)")
        }
        XCTAssertEqual(RunFailureCause(error: CLIBridgeError.diskFull), .diskFull)
        XCTAssertEqual(
            RunFailureCause(error: CLIBridgeError.notEnoughSpace(free: 1, need: 2)), .diskFull)
    }

    /// Permissions, a share that is gone, a read-only volume: the folder's own cause.
    func testAFolderThatFailsForAnotherReasonIsNotAFullDisk() {
        let others: [any Error] = [
            CocoaError(.fileWriteNoPermission), CocoaError(.fileNoSuchFile),
            CocoaError(.fileWriteVolumeReadOnly), POSIXError(.EACCES), POSIXError(.ENOENT),
            POSIXError(.EROFS), POSIXError(.ENOTCONN),
        ]
        for error in others {
            let failure = CLIBridgeError.folderFailure(path: "/x", error)
            XCTAssertEqual(failure, .directoryOperationFailed(path: "/x"), "\(error)")
            XCTAssertEqual(RunFailureCause(error: failure), .folderRefused, "\(error)")
        }
    }

    /// Run History shows a run's log line and the cause's sentence together, and two failed runs
    /// one above the other: neither kind of sentence names the other's reason.
    func testTheFolderAndTheFullDiskSentencesDoNotNameEachOthersReason() {
        for text in [
            RunFailureCause.folderRefused.text(operation: "Last run"),
            CLIBridgeError.directoryOperationFailed(path: "/x").englishDescription,
        ] {
            XCTAssertTrue(text.contains("permissions"), text)
            XCTAssertFalse(text.contains("disk") || text.contains("space on"), text)
        }
        for text in [
            RunFailureCause.diskFull.text(operation: "Last run"),
            CLIBridgeError.diskFull.englishDescription,
            CLIBridgeError.notEnoughSpace(free: 1, need: 2).englishDescription,
        ] {
            XCTAssertTrue(text.contains("Free up space"), text)
            XCTAssertFalse(text.contains("folder") || text.contains("permission"), text)
        }
    }

    /// The folder sentence says a folder the run writes to was refused, so it fits only the
    /// path errors about a folder: a bad profile name has no word, and an unreadable config
    /// is the config's.
    func testAPathErrorNamesItsCauseByCase() {
        let url = URL(fileURLWithPath: "/nowhere/x")
        for error: WorkspacePaths.PathError in [
            .symlinkedSubfolder("backups"), .resolutionEscaped("../x", url),
            .disallowedAbsolutePath(url), .worldReadableFolder(url),
        ] {
            XCTAssertEqual(RunFailureCause(error: error), .folderRefused, "\(error)")
        }
        XCTAssertEqual(
            RunFailureCause(error: WorkspacePaths.PathError.configReadError(url, CocoaError(.fileReadNoPermission))),
            .configUnreadable)
        XCTAssertNil(RunFailureCause(error: WorkspacePaths.PathError.invalidProfile("p")))
    }

    func testAnErrorThatQuotesALockedKeychainIsOne() {
        struct Quoting: Error, LocalizedError {
            var errorDescription: String? {
                "jamf-cli failed: User interaction is not allowed. keychain"
            }
        }
        XCTAssertEqual(RunFailureCause(error: Quoting()), .keychainLocked)
    }

    /// The text matcher fires on a locked keychain, not on any mention of the word.
    func testAKeychainMentionThatIsNotALockIsNoCause() {
        struct Missing: Error, LocalizedError {
            var errorDescription: String? { "keychain item not found" }
        }
        XCTAssertNil(RunFailureCause(error: Missing()))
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
             "jamfCLIMissing", "jamfCLITooOld", "configUnreadable", "folderRefused",
             "diskFull", "serverUnreachable", "snapshotCheck"])
        XCTAssertEqual(
            RunFailureCause(error: CLIBridgeError.notEnoughSpace(free: 1, need: 2)), .diskFull)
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

    /// A config.yaml that fails to load can fail after a collect, and a refused folder can
    /// follow one that saved: neither sentence says when the run stopped or that nothing was
    /// written. A refused `output.output_dir` only falls back, so it is not named as the cause.
    func testNeitherSentenceClaimsWhenTheRunStoppedOrThatNothingWasWritten() {
        XCTAssertEqual(
            RunFailureCause.configUnreadable.text(operation: "Last run"),
            "Last run failed: config.yaml could not be loaded, so the run stopped. "
                + "Config Doctor says why.")
        XCTAssertEqual(
            RunFailureCause.folderRefused.text(operation: "Last run"),
            "Last run failed: a folder or file the run uses was refused or could not be "
                + "created or moved. Check the workspace folder and the folders set in "
                + "config.yaml, and their permissions.")
    }

    /// The sentence is shared by a run a person started, which nothing runs again, and a
    /// scheduled one, which backs off after two timeouts in a row: it promises no retry.
    func testTheTimedOutSentencePromisesNoRetry() {
        let text = CLIBridge.explainExit(CLIBridge.exitCodeTimedOut, operation: "Group analysis")
        XCTAssertTrue(text.contains("no answer came within the time limit"), text)
        XCTAssertFalse(text.contains("next run"), text)
        XCTAssertFalse(text.contains("tries again"), text)
    }

    /// `exitCodeTimedOut` is the app's own limit, and also what a walk counts jamf-cli's own
    /// server timeout as (`exitCountingServerTimeout`), so a sentence keyed on the code alone
    /// cannot say that jamf-cli "was stopped": it may have given up by itself.
    func testATimeoutSentenceKeyedOnTheCodeAloneDoesNotSayWhoEndedTheCall() {
        let timedOut = CLIBridge.exitCodeTimedOut
        for text in [
            CLIBridge.explainExit(timedOut, operation: "Collect"),
            RunFailureCause.timedOut.text(operation: "Last run"),
            ReportEngine.exitText(timedOut),
            FailureCause.classify(exitCode: timedOut, stdout: Data()).label,
        ] {
            XCTAssertTrue(text.contains("timed out"), text)
            XCTAssertFalse(text.contains("was stopped"), text)
            // jamf-cli answered when it gave up by itself: it said the server did not.
            XCTAssertFalse(text.contains("jamf-cli did not answer"), text)
        }
    }

    /// A cause that carries jamf-cli's own server timeout says so, whatever the exit code.
    func testAServerTimeoutCauseSaysJamfCLIGaveUpWaitingForTheServer() {
        // The time-limit code too: the label asks what jamf-cli said before it asks the code.
        for exitCode in [1, CLIBridge.exitCodeTimedOut] {
            let cause = FailureCause.classify(
                exitCode: exitCode,
                stdout: Data(
                    #"{"error":"error","message":"the server did not answer in time"}"#.utf8))
            XCTAssertEqual(cause.serverTimedOut, true, "exit \(exitCode)")
            XCTAssertTrue(
                cause.label.contains("gave up waiting for the server"),
                "exit \(exitCode): \(cause.label)")
        }
    }

    /// A backup run collects nothing, and the status record does not say which kind of run
    /// failed, so the sentence says only that the run stopped. A config.yaml that read fine and
    /// did not parse is not one that "could not be read".
    func testNoSentenceNamesWhatTheRunWasDoingOrHowTheConfigFailed() {
        let missing = RunFailureCause.jamfCLIMissing.text(operation: "Last run")
        XCTAssertFalse(missing.contains("collected"), missing)
        XCTAssertTrue(missing.contains("so the run stopped"), missing)
        let config = RunFailureCause.configUnreadable.text(operation: "Last run")
        XCTAssertFalse(config.contains("could not be read"), config)
    }

    /// Tony's wording for a rotated secret: say where to check it. A School key and a Protect
    /// login fail the same way, so it names the credentials, not only an API client.
    func testASignInFailureSaysToCheckTheCredentialsInDataSources() {
        let text = RunFailureCause.signInRejected.text(operation: "Last run")
        XCTAssertTrue(text.contains("credentials"), text)
        XCTAssertTrue(text.contains("secret or key"), text)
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

    /// A failure with no cause writes no key, and one after a failure that had a cause does not
    /// keep the old word.
    func testAFailedRunWithNoCauseWritesNoKeyAndKeepsNoOldOne() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let first = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        first.finish(outcome: .failed, exitCode: 1, failureCause: .signInRejected)
        let second = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        second.finish(outcome: .failed, exitCode: 1)
        let json = try statusJSON(second)
        XCTAssertEqual(json["success"] as? Bool, false)
        XCTAssertNil(json["failure_cause"])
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
        // The local `finish` hands the cause on to the recorder; a dropped argument would leave
        // every call site above writing nothing.
        XCTAssertTrue(source.contains("artifacts: artifacts, failureCause: failureCause)"))
        // A backup that lacks a part and exited 0 is told, too.
        XCTAssertTrue(source.contains(
            "await ScheduledRunSignals.notifyMissingPart(\n                    run.missing,"))
        // Back up now sends no card, and ends a reason told before.
        let screen = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/BackupsView.swift"),
            encoding: .utf8)
        XCTAssertTrue(screen.contains(
            "ScheduledRunSignals.giveBackPartStamp(after: run.hasNoHeldPart, profile: profile)"))
        // Its last line does not call a backup complete that lacks a part.
        XCTAssertTrue(source.contains(", without Jamf Protect\""))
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
            XCTAssertEqual(input()?.lastRunExitCode, 1, "the record was not read: \(planted)")
            XCTAssertNil(input()?.lastRunCause, planted)
        }
        try plantStatus(#"{"success": false, "exit_code": 1, "failure_cause": 7}"#)
        XCTAssertEqual(input()?.lastRunExitCode, 1)
        XCTAssertNil(input()?.lastRunCause)
    }

    func testARecordWithNoCauseReadsAsNone() throws {
        try plantStatus(#"{"success": false, "exit_code": 1}"#)
        XCTAssertEqual(input()?.lastRunExitCode, 1)
        XCTAssertNil(input()?.lastRunCause)
    }

    /// The file the recorder writes, not a planted one: the real payload carries `outcome`,
    /// `label` and `sheet_failures` beside the cause.
    func testARecordedFailureReadsBackAsItsCause() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .failed, exitCode: 1, failureCause: .keychainLocked)
        let read = try XCTUnwrap(input())
        XCTAssertEqual(read.lastRunCause, .keychainLocked)
        XCTAssertEqual(read.lastRunSuccess, false)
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

    func testAnOverdueIssueCarriesNoCauseAndASuccessRaisesNoIssue() {
        let now = Date(timeIntervalSince1970: 1_800_003_600)
        let overdue = LaunchAgentService.ScheduleHealthInput(
            label: label, displayName: "Nightly", enabled: true, profile: profile,
            expectedFire: now.addingTimeInterval(-7_200),
            lastRunFinishedAt: now.addingTimeInterval(-100_000),
            lastRunSuccess: false, lastRunExitCode: 1, lastRunCause: .signInRejected)
        let issues = AutomationHealth.evaluate(inputs: [overdue], now: now)
        XCTAssertEqual(issues.first?.kind, .overdue)
        XCTAssertNil(issues.first?.lastRunCause)
        let succeeded = LaunchAgentService.ScheduleHealthInput(
            label: label, displayName: "Nightly", enabled: true, profile: profile,
            expectedFire: nil, lastRunFinishedAt: now.addingTimeInterval(-60),
            lastRunSuccess: true, lastRunExitCode: 0, lastRunCause: .signInRejected)
        XCTAssertTrue(AutomationHealth.evaluate(inputs: [succeeded], now: now).isEmpty)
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

    /// What the Automation row says for a failing schedule: a refusal's reason first, then the
    /// recorded cause, then the exit code, then the bare "reported failure".
    func testTheAutomationRowSaysTheCauseBeforeTheExitCode() {
        func row(reason: String? = nil, cause: RunFailureCause? = nil, exit: Int32? = nil) -> String {
            AutomationHealthIssue(
                label: label, displayName: "Nightly", kind: .failing, expectedFire: nil,
                lastRunFinishedAt: Date(), lastRunExitCode: exit, lastRunCause: cause,
                reason: reason).rowDetail
        }
        let cause = RunFailureCause.signInRejected.text(operation: "Last run")
        XCTAssertTrue(row(cause: .signInRejected, exit: 1).hasPrefix(cause), row(cause: .signInRejected, exit: 1))
        XCTAssertTrue(row(cause: .signInRejected, exit: 1).contains("last run"))
        XCTAssertEqual(row(reason: "Refused."), "Refused.")
        XCTAssertTrue(row(reason: "Refused.", cause: .timedOut).hasPrefix("Refused."))
        XCTAssertTrue(row(exit: 5).hasPrefix(CLIBridge.explainExit(5, operation: "Last run")))
        XCTAssertTrue(row().hasPrefix("Last run reported failure"), row())
    }

    /// A banner for an overdue schedule shows its name only: a cause belongs to a failed run.
    func testTheBannerShowsNoCauseForAnOverdueSchedule() throws {
        let issue = AutomationHealthIssue(
            label: label, displayName: "Nightly", kind: .overdue, expectedFire: Date(),
            lastRunFinishedAt: nil, lastRunCause: .signInRejected)
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(freshness: [], automation: [issue]))
        XCTAssertEqual(headline.detail, "Nightly")
    }

    private func scheduleFor(_ mode: Schedule.RunMode) -> Schedule {
        Schedule(
            name: "cause", profile: profile, schedule: "manual", cadence: "custom",
            mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label, multiTarget: nil, tiers: nil,
            excludedProfiles: nil)
    }

    private func writeBrokenConfig() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        try "jamf_cli: [unclosed\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    /// Runs `mode` for real and returns its exit code with the `failure_cause` its status file
    /// holds (nil when the file has none).
    private func runRecordingCause(_ mode: Schedule.RunMode) async throws
        -> (exit: Int32, cause: String?) {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let outcome = await runSchedule(scheduleFor(mode), verbose: false)
        let status = workspace.appendingPathComponent("automation/\(label)_status.json")
        let data = try Data(contentsOf: status)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["success"] as? Bool, false)
        return (outcome.exitCode, json["failure_cause"] as? String)
    }

    /// The scheduled run, driven for real: an unreadable config.yaml in a cache-only run ends it
    /// failed, and the status file says why. This covers the local `finish` that forwards the
    /// cause to the recorder, which a scan of the call sites cannot.
    func testAScheduledRunThatCannotReadItsConfigRecordsTheCause() async throws {
        try writeBrokenConfig()
        let run = try await runRecordingCause(.jamfCLIOnly)
        XCTAssertNotEqual(run.exit, 0)
        XCTAssertEqual(run.cause, "configUnreadable")
    }

    /// A mode that routes first reaches the setup-failure finish, a different call from the
    /// cache-only run's.
    func testARoutedRunThatCannotReadItsConfigRecordsTheCause() async throws {
        let saved = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { "99.0.0" }
        defer { JamfCLIInstaller.installedVersionProbe = saved }
        try writeBrokenConfig()
        let run = try await runRecordingCause(.snapshotOnly)
        XCTAssertNotEqual(run.exit, 0)
        XCTAssertEqual(run.cause, "configUnreadable")
    }

    func testARunBelowTheVersionFloorRecordsTheCause() async throws {
        let saved = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { "0.0.1" }
        defer { JamfCLIInstaller.installedVersionProbe = saved }
        let run = try await runRecordingCause(.snapshotOnly)
        XCTAssertNotEqual(run.exit, 0)
        XCTAssertEqual(run.cause, "jamfCLITooOld")
    }

    /// A recorded sign-in rejection is not retried until the credentials change; an unreachable
    /// server that also exited 3 is. Deleting the clause that reads it keeps every other test
    /// green.
    func testARecordedSignInRejectionIsNotRetriedButAnUnreachableServerIs() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        store.record(.failed(exitCode: 3), report: "security", at: Date())
        let unreachable = FailureCause(
            kind: .serverUnreachable, names: [], hint: nil, exitCode: 3)
        store.record(.failed(exitCode: 3), report: "audit", at: Date(), cause: unreachable)
        XCTAssertTrue(WorkspaceStore.lastFailureRepeatsOnRetry("security", in: store))
        XCTAssertFalse(WorkspaceStore.lastFailureRepeatsOnRetry(
            "security", in: store, countingUnauthorized: false))
        XCTAssertFalse(WorkspaceStore.lastFailureRepeatsOnRetry("audit", in: store))
    }

    /// A managed row adds the Run now hint to its cause; a hand-built one does not; an overdue
    /// row keeps the reason it was given.
    func testTheRowHintsRunNowOnlyForAManagedScheduleAndKeepsAnOverdueReason() {
        func issue(
            _ label: String, kind: AutomationHealthIssue.Kind, reason: String? = nil
        ) -> AutomationHealthIssue {
            AutomationHealthIssue(
                label: label, displayName: "Backup", kind: kind, isMulti: true, profile: "",
                expectedFire: Date(timeIntervalSinceNow: -3_600), lastRunFinishedAt: Date(),
                lastRunExitCode: 1, lastRunCause: .signInRejected, reason: reason)
        }
        let cause = RunFailureCause.signInRejected.text(operation: "Last run")
        let managed = issue(ManagedAutomation.label(for: .backup), kind: .failing).rowDetail
        XCTAssertTrue(managed.hasPrefix(cause), managed)
        XCTAssertTrue(managed.contains("Use Run now here"), managed)
        XCTAssertFalse(issue(label, kind: .failing).rowDetail.contains("Use Run now here"))
        let overdue = issue(label, kind: .overdue, reason: "Held by a review.").rowDetail
        XCTAssertTrue(overdue.contains("Should have run"), overdue)
        XCTAssertTrue(overdue.hasSuffix("Held by a review."), overdue)
        XCTAssertFalse(overdue.contains(cause), "an overdue row shows no cause: \(overdue)")
    }
}
