import XCTest
@testable import JamfReports

/// A scheduled backup that failed in a way one more try could get past is tried once more the
/// same day, at least an hour later, by the Mac whose run failed. Never twice, and the failure
/// card names the retry only when there is one.
final class BackupRetryTests: XCTestCase {

    nonisolated(unsafe) private var root: URL!
    private let workspaceName = "retry"
    private let label = "com.github.tonyyo11.jamf-reports-community.retry.backup"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-backup-retry-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let folder = workspaces.appendingPathComponent(workspaceName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        WebhookCapture.start()
        try "notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
            .write(to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(
            year: 2026, month: 9, day: day, hour: hour, minute: minute))!
    }

    /// Weekly on Monday 7 September 2026.
    private func backup(all: Bool = false) -> Schedule {
        var made = Schedule(
            name: "backup", profile: all ? "" : workspaceName, schedule: "Mon 07:00",
            cadence: "custom", mode: .backup, next: "—", last: "—", lastStatus: .ok,
            artifacts: [], enabled: true, launchAgentLabel: label)
        if all { made.multiTarget = MultiTarget(scope: .all) }
        return made
    }

    private func due(_ state: TickState, _ now: Date, all: Bool = false) -> [TickScheduler.DueRun] {
        TickScheduler.due(schedules: [backup(all: all)], state: state, runNowLabels: [], now: now)
    }

    /// The tick's loop over whatever is due at `now`: the state it saved last.
    private func tick(
        _ state: TickState, _ now: Date, ends outcome: ScheduleRunOutcome
    ) async -> (ran: [TickScheduler.Reason], state: TickState) {
        nonisolated(unsafe) var saved = state
        nonisolated(unsafe) var ran: [TickScheduler.Reason] = []
        _ = await TickLoop.runDue(
            due(state, now), state: state, runNowLabels: [], clock: { now },
            save: { saved = $0 }, clearRunNowMarker: { _ in },
            perform: { ran.append($0.reason); return outcome },
            recordFailure: { _, _ in }, notifyOverdue: {})
        return (ran, saved)
    }

    private func failed(retryAt: Date?) -> ScheduleRunOutcome {
        var outcome = ScheduleRunOutcome(exitCode: 1, incomplete: false)
        outcome.backupRetry = retryAt.map { BackupRetry(at: $0, profiles: [workspaceName]) }
        return outcome
    }

    // MARK: - Which failures

    func testOnlyACauseASecondTryCanGetPastIsRetried() {
        let retried = RunFailureCause.allCases.filter {
            RunFailureCause.backupRetryCouldHelp($0, exit: 1)
        }
        XCTAssertEqual(retried, [.timedOut, .keychainLocked, .serverUnreachable])
        // The exit code alone says too little: 3 is a rejected sign-in or a server not reached.
        for exit: Int32? in [0, 1, 2, 3, 4, 5, 6, 7, 8, nil] {
            XCTAssertFalse(
                RunFailureCause.backupRetryCouldHelp(nil, exit: exit), "\(String(describing: exit))")
        }
        for exit: Int32 in [1, 3] {
            XCTAssertTrue(RunFailureCause.backupRetryCouldHelp(.serverUnreachable, exit: exit))
        }
        for cause: RunFailureCause in [.keychainLocked, .serverUnreachable] {
            XCTAssertFalse(
                RunFailureCause.backupRetryCouldHelp(cause, exit: 7), "a partial export was kept")
        }
    }

    func testTheRetryIsAnHourAfterTheFailureAndNeverOnAnotherDay() {
        XCTAssertEqual(
            BackupRetry.time(failedAt: at(7, 9, 10), startedAt: at(7, 7)), at(7, 10, 10),
            "measured from the failure: a run can take hours to time out")
        XCTAssertNil(BackupRetry.time(failedAt: at(7, 23, 5), startedAt: at(7, 23)))
        XCTAssertNil(BackupRetry.time(failedAt: at(8, 0, 30), startedAt: at(7, 23)))
    }

    // MARK: - Once a day

    func testAFailedBackupIsTriedOnceMoreAndNeverTwice() async throws {
        var (ran, state) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        XCTAssertEqual(ran, [.fire])
        XCTAssertTrue(due(state, at(7, 7, 55)).isEmpty, "not within the hour")

        (ran, state) = await tick(state, at(7, 8, 5), ends: failed(retryAt: nil))
        XCTAssertEqual(ran, [.retry])
        for hour in [9, 12, 23] {
            XCTAssertTrue(due(state, at(7, hour)).isEmpty, "a second retry at \(hour):00")
        }
        XCTAssertTrue(due(state, at(8, 7)).isEmpty, "nor the next day")
        XCTAssertEqual(due(state, at(14, 7)).map(\.reason), [.fire], "the next fire is its own")
    }

    /// The state on disk is what a restarted background item reads: the wait survives it, and a
    /// retry that has started is spent even when the run behind it never came back.
    func testARestartNeitherLosesNorRepeatsTheRetry() async throws {
        let file = root.appendingPathComponent("tick-state.json")
        var (_, state) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        try state.save(url: file)
        state = TickState.load(url: file)
        XCTAssertEqual(due(state, at(7, 8, 5)).map(\.reason), [.retry])

        state.noteStarted(label, at: at(7, 8, 5), reason: .retry, paid: nil)
        try state.save(url: file)
        XCTAssertEqual(TickState.load(url: file).backupRetriedOn, [label: at(7, 8, 5)])
        XCTAssertTrue(due(TickState.load(url: file), at(7, 9, 30)).isEmpty)
    }

    /// The state is this Mac's own, so on a shared workspace a Mac whose run did not fail, or that
    /// ran none, tries nothing again.
    func testAnotherMacOnTheWorkspaceTriesNothing() {
        XCTAssertTrue(due(TickState(), at(7, 8, 5)).isEmpty)
        var fine = TickState()
        fine.noteStarted(label, at: at(7, 7), reason: .fire, paid: nil)
        fine.noteSucceeded(label, startedAt: at(7, 7))
        XCTAssertTrue(due(fine, at(7, 8, 5)).isEmpty)
    }

    func testAMissedRetryIsNotMadeUpTheNextDay() async {
        let (_, state) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        XCTAssertTrue(due(state, at(8, 6)).isEmpty)
    }

    /// The retry names the workspaces that failed, not the ones to leave out: one added or
    /// excluded within the hour must not make it run any other.
    func testARetryOfAllWorkspacesRunsOnlyTheOnesThatFailed() {
        var state = TickState()
        state.noteStarted(label, at: at(7, 7), reason: .fire, paid: nil)
        state.backupRetry[label] = BackupRetry(at: at(7, 8), profiles: ["two"])
        let run = due(state, at(7, 8, 5), all: true).first
        XCTAssertEqual(run?.reason, .retry)
        XCTAssertEqual(run?.onlyProfiles, ["two"])
    }

    /// A second fire on the day the retry ran: the clock set back, or the schedule moved later.
    func testASecondFireOnTheSameDayPlansNoSecondRetry() async throws {
        XCTAssertEqual(due(TickState(), at(7, 7)).first?.mayRetryBackup, true)
        var (_, state) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        (_, state) = await tick(state, at(7, 8, 5), ends: failed(retryAt: nil))
        state.lastStarted[label] = at(6, 7)
        let again = try XCTUnwrap(due(state, at(7, 7, 5)).first)
        XCTAssertEqual(again.reason, .fire)
        XCTAssertFalse(again.mayRetryBackup)
        XCTAssertEqual(due(state, at(14, 7)).first?.mayRetryBackup, true, "the next week's may")
    }

    func testARunNowThatMadeTheBackupDropsThePlannedRetryAndAnyOtherKeepsIt() async {
        let (_, planned) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        for (outcome, stays) in [
            (ScheduleRunOutcome(exitCode: 0, incomplete: false), false),
            (failed(retryAt: nil), true),
            (ScheduleRunOutcome(exitCode: 0, incomplete: false, outcome: .skipped), true),
        ] {
            nonisolated(unsafe) var saved = planned
            _ = await TickLoop.runDue(
                [TickScheduler.DueRun(schedule: backup(), reason: .runNow)], state: planned,
                runNowLabels: [label], clock: { self.at(7, 7, 30) }, save: { saved = $0 },
                clearRunNowMarker: { _ in }, perform: { _ in outcome },
                recordFailure: { _, _ in }, notifyOverdue: {})
            XCTAssertEqual(due(saved, at(7, 8, 5)).map(\.reason), stays ? [.retry] : [])
        }
    }

    func testARunNowOnceTheRetryIsDueRunsEveryWorkspace() async throws {
        let (_, state) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        let run = try XCTUnwrap(TickScheduler.due(
            schedules: [backup(all: true)], state: state, runNowLabels: [label],
            now: at(7, 8, 5)).first)
        XCTAssertEqual(run.reason, .retry)
        XCTAssertNil(run.onlyProfiles)
    }

    /// The card promised it, so a retry that could not be kept is not only a log line.
    func testARetryThatCannotBeSavedIsRecorded() async {
        struct Full: Error {}
        nonisolated(unsafe) var saves = 0
        nonisolated(unsafe) var recorded: [String] = []
        let code = await TickLoop.runDue(
            due(TickState(), at(7, 7)), state: TickState(), runNowLabels: [],
            clock: { self.at(7, 7) },
            save: { _ in saves += 1; if saves > 1 { throw Full() } },
            clearRunNowMarker: { _ in }, perform: { _ in self.failed(retryAt: self.at(7, 8)) },
            recordFailure: { recorded.append($1) }, notifyOverdue: {})
        XCTAssertEqual(code, 1)
        XCTAssertEqual(recorded.filter { $0.contains("will not run") }.count, 1, "\(recorded)")
    }

    /// The planned try is saved whether or not the run also changed what is known about its
    /// failure: a backup that fails the same way each week changes nothing there.
    func testAPlannedRetryIsSavedAlsoWhenNothingElseChanged() async {
        for known in [Set<String>(), [label]] {
            var state = TickState()
            state.retryWouldRepeat = known
            let (_, saved) = await tick(state, at(7, 7), ends: failed(retryAt: at(7, 8)))
            XCTAssertEqual(saved.backupRetry[label]?.at, at(7, 8), "\(known)")
        }
    }

    /// The card is sent once the tick knows whether the later try is on disk.
    func testTheCardIsSentAfterTheRetryIsSavedAndSaysWhetherItWas() async {
        struct Full: Error {}
        let label = label
        for fails in [false, true] {
            nonisolated(unsafe) var saved = TickState()
            nonisolated(unsafe) var saves = 0
            nonisolated(unsafe) var told: [Bool] = []
            nonisolated(unsafe) var onDisk: BackupRetry?
            var outcome = failed(retryAt: at(7, 8))
            outcome.retryCard = { told.append($0); onDisk = saved.backupRetry[label] }
            let ends = outcome
            _ = await TickLoop.runDue(
                due(TickState(), at(7, 7)), state: TickState(), runNowLabels: [],
                clock: { self.at(7, 7) },
                save: { saves += 1; if fails, saves > 1 { throw Full() }; saved = $0 },
                clearRunNowMarker: { _ in }, perform: { _ in ends },
                recordFailure: { _, _ in }, notifyOverdue: {})
            XCTAssertEqual(told, [!fails])
            XCTAssertEqual(onDisk != nil, !fails)
        }
    }

    /// A second try that could not be saved is said not to run, so the next save of the same wake
    /// must not bring it to disk.
    func testARetryThatCouldNotBeSavedIsNotKeptByALaterSave() async {
        struct Full: Error {}
        nonisolated(unsafe) var saved = TickState()
        nonisolated(unsafe) var saves = 0
        var other = backup()
        other.launchAgentLabel = label + ".other"
        let ends = failed(retryAt: at(7, 8)), first = label
        let runs = [backup(), other].map {
            TickScheduler.DueRun(schedule: $0, reason: .fire, mayRetryBackup: true)
        }
        _ = await TickLoop.runDue(
            runs, state: TickState(), runNowLabels: [], clock: { self.at(7, 7) },
            save: { saves += 1; if saves == 2 { throw Full() }; saved = $0 },
            clearRunNowMarker: { _ in },
            perform: { run in
                run.schedule.launchAgentLabel == first
                    ? ends : ScheduleRunOutcome(exitCode: 0, incomplete: false)
            },
            recordFailure: { _, _ in }, notifyOverdue: {})
        XCTAssertGreaterThan(saves, 2, "the other schedule saved after it")
        XCTAssertNil(saved.backupRetry[first])
    }

    func testAStateFileWithNoRetryOrADamagedOneKeepsItsStamps() throws {
        for extra in ["", #","backupRetry":"junk","backupRetriedOn":7"#] {
            let text = #"{"lastStarted":{"x":"2026-09-07T07:00:00Z"}\#(extra)}"#
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let state = try decoder.decode(TickState.self, from: Data(text.utf8))
            XCTAssertNotNil(state.lastStarted["x"])
            XCTAssertTrue(state.backupRetry.isEmpty && state.backupRetriedOn.isEmpty)
        }
    }

    // MARK: - The day after a retry that worked

    /// The retry's success is the schedule's result, and the failure stays as its own row.
    func testASuccessfulRetryIsTheResultAndTheFailureStaysInRunHistory() async throws {
        var (_, state) = await tick(TickState(), at(7, 7), ends: failed(retryAt: at(7, 8)))
        (_, state) = await tick(
            state, at(7, 8, 5), ends: ScheduleRunOutcome(exitCode: 0, incomplete: false))
        XCTAssertEqual(state.lastSucceeded[label], at(7, 8, 5))
        XCTAssertTrue(state.backupRetry.isEmpty)

        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
        let first = try XCTUnwrap(ScheduledRunRecorder(workspace: folder, label: label, now: at(7, 7)))
        first.finish(outcome: .failed, exitCode: 1, failureCause: .timedOut)
        let second = try XCTUnwrap(
            ScheduledRunRecorder(workspace: folder, label: label, now: at(7, 8, 5)))
        second.finish(outcome: .ok)
        XCTAssertEqual(
            RunHistoryService.list(profile: workspaceName).map(\.status), [.ok, .fail])
        let status = try Data(contentsOf: folder.appendingPathComponent(
            "automation/\(label)_status.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: status) as? [String: Any])
        XCTAssertEqual(json["success"] as? Bool, true)
    }

    func testABackupTheRetryMadeClearsTheStaleItem() throws {
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
        try "profiles:\n  jamf_pro: \(workspaceName)\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        func keep(_ name: String, _ made: Date) throws {
            let backup = folder.appendingPathComponent("backups/\(name)")
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: made)
            try #"{"label":"scheduled-x","created_at":"\#(stamp)","file_count":3}"#.write(
                to: backup.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        }
        func item() -> AttentionItem? {
            BackupFreshness.item(
                profile: workspaceName, logins: .init([]), now: at(28, 9), schedules: [backup()],
                tickState: TickState())
        }
        try keep("old", at(7, 7))
        XCTAssertNotNil(item())
        try keep("retried", at(28, 8, 5))
        XCTAssertNil(item())
    }

    // MARK: - The card

    private func card(
        triedAgain: Bool, error: String = "Scheduled backup timed out", sentAfter: TimeInterval = 0
    ) async throws {
        let config = try ConfigLoader.load(from: try XCTUnwrap(
            ProfileService.workspaceURL(for: workspaceName)).appendingPathComponent("config.yaml"))
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: config, profile: workspaceName, mode: .backup,
            errorDescription: error, recorder: nil, scheduleKey: label,
            isTriedAgain: triedAgain, cardDay: Date.testNoon,
            stateRoot: root.appendingPathComponent("cards"),
            now: Date.testNoon.addingTimeInterval(sentAfter))
    }

    func testTheFirstCardNamesTheRetryAndTheRetrysSameFailureSendsNoSecondOne() async throws {
        try await card(triedAgain: true)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(
            WebhookCapture.posted[0].contains(ScheduledRunSignals.triedAgainFact),
            WebhookCapture.posted[0])
        try await card(triedAgain: false)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "the retry failed the same way")
    }

    func testACardWithNoRetryPromisesNoneAndADifferentSecondFailureIsSent() async throws {
        try await card(triedAgain: false)
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
        try await card(triedAgain: false, error: "Scheduled backup failed: permission denied")
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    /// A retry that ends past midnight belongs to the day its run started.
    func testARetryThatFailsPastMidnightSendsNoSecondCard() async throws {
        try await card(triedAgain: true)
        try await card(triedAgain: false, sentAfter: 14 * 3600)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    // MARK: - jamf-cli's own words

    /// stderr lines of jamf-cli 1.40.0's `pro backup`, captured with a made-up host and login.
    /// Each run exited 1.
    private enum Captured {
        static let noSuchHost = "WARNING: failed to list classic-policies: getting auth token: "
            + #"token exchange request failed: Post "https://jamf.example.invalid/api/oauth/token": "#
            + "dial tcp: lookup jamf.example.invalid: no such host"
        static let refusedConnection = "WARNING: failed to list scripts: fetching page 0: "
            + "getting auth token: token exchange request failed: "
            + #"Post "https://127.0.0.1:9/api/oauth/token": "#
            + "dial tcp 127.0.0.1:9: connect: connection refused"
        static let rejectedSignIn = "WARNING: failed to list classic-policies: getting auth token: "
            + "OAuth2 token exchange failed: invalid client credentials, "
            + "verify your client-id and client-secret are correct"
    }

    /// `pro backup --resources scripts` against an untrusted certificate, with each login.
    /// Both exited 1; HOST stands for the address.
    private enum Untrusted {
        static let token = "WARNING: failed to list scripts: fetching page 0: request failed "
            + #"after 3 retries: Get "https://HOST/api/v1/scripts?page=0&page-size=2000": "#
            + "tls: failed to verify certificate: x509: certificate signed by unknown authority\n"
            + "Backup complete: 0 objects exported, 1 failures (see _failures.yaml)"
        static let client = "WARNING: failed to list scripts: fetching page 0: getting auth "
            + "token: token exchange request failed: "
            + #"Post "https://HOST/api/oauth/token": "#
            + "tls: failed to verify certificate: x509: certificate signed by unknown authority\n"
            + "Backup complete: 0 objects exported, 1 failures (see _failures.yaml)"
    }

    func testACertificateFaultWithATokenIsAServerNotReached() async throws {
        try await assertNotReached(Untrusted.token)
    }

    func testACertificateFaultAtTheTokenExchangeIsAServerNotReached() async throws {
        try await assertNotReached(Untrusted.client)
    }

    private func assertNotReached(_ text: String) async throws {
        let before = Date()
        let outcome = try await run(backup(), says: text, exits: 1)
        let expected = BackupRetry.time(failedAt: Date(), startedAt: before) != nil
        XCTAssertEqual(outcome.backupRetry != nil, expected)
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("could not reach the server"), card)
        XCTAssertFalse(card.contains("sign-in was rejected"), card)
    }

    func testJamfCLI140sLinesForAServerNotReachedAreKnownAndARejectedSignInIsNotOne() {
        XCTAssertTrue(FailureCause.mentionsUnreachableServer(Captured.noSuchHost))
        XCTAssertTrue(FailureCause.mentionsUnreachableServer(Captured.refusedConnection))
        XCTAssertFalse(FailureCause.mentionsUnreachableServer(Captured.rejectedSignIn))
    }

    /// 1.40.0's backup exits 1, not 3, for a server it cannot reach.
    func testAnyFailedBackupWhoseTextSaysOutageRecordsTheOutage() {
        func cause(_ exit: Int32, outage: Bool) -> RunFailureCause? {
            CLIBridge.BackupRun(exit: exit, folder: nil, outage: outage).cause
        }
        XCTAssertEqual(cause(1, outage: true), .serverUnreachable)
        XCTAssertEqual(cause(3, outage: true), .serverUnreachable)
        XCTAssertNil(cause(7, outage: true), "a partial export reached the server")
        XCTAssertNil(cause(0, outage: true))
        XCTAssertNil(cause(1, outage: false))
    }

    /// 1.40.0's backup exits 1 for a refused sign-in too, and says which.
    func testARefusedSignInIsNamedOnlyFromJamfCLIsOwnReport() {
        var named = ConnectionSignals()
        named.read(#"exported policy "HTTP 401 alerts""#)
        XCTAssertFalse(named.rejectedSignIn, "a name it lists is no refusal")
        named.read(
            #"WARNING: failed to list scripts: request failed (HTTP 503): {"message":"Unauthorized"}"#)
        XCTAssertFalse(named.rejectedSignIn, "what the server wrote is no refusal")
        named.read(Captured.rejectedSignIn)
        XCTAssertTrue(named.rejectedSignIn)

        func cause(_ exit: Int32) -> RunFailureCause? {
            CLIBridge.BackupRun(exit: exit, folder: nil, refusedSignIn: true).cause
        }
        XCTAssertEqual(cause(1), .signInRejected)
        XCTAssertNil(cause(7), "a partial export signed in")
        XCTAssertNil(cause(0))
    }

    // MARK: - Whole runs, with a script in jamf-cli's place

    /// Runs `schedule` with jamf-cli replaced by a script that says `text` and exits `code`; for
    /// a workspace named in `fine` it writes a backup and exits 0.
    private func run(
        _ schedule: Schedule, says text: String, exits code: Int32, fine: String = "none",
        mayRetry: Bool = true, only: Set<String>? = nil, startedAt: Date = Date(),
        onStdout: Bool = false, asTheBackgroundItem: Bool = false, retrySaved: Bool? = true
    ) async throws -> ScheduleRunOutcome {
        let script = root.appendingPathComponent("stand-in-cli")
        let words = root.appendingPathComponent("stand-in-says")
        try (text + "\n").write(to: words, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        case "$*" in
          *"-p \(fine) "*)
            while [ $# -gt 0 ]; do [ "$1" = "--output" ] && out="$2"; shift; done
            mkdir -p "$out"; echo "a: 1" > "$out/scripts.yaml"; exit 0;;
        esac
        cat "\(words.path)"\(onStdout ? "" : " >&2")
        exit \(code)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: script.path)
        let probe = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { nil }
        defer { JamfCLIInstaller.installedVersionProbe = probe }
        let outcome = await ExecutableLocator.$standIn.withValue(script) {
            if asTheBackgroundItem {
                return await TickEnvironment().perform(
                    TickScheduler.DueRun(schedule: schedule, reason: .fire, mayRetryBackup: mayRetry))
            }
            return await runSchedule(
                schedule, verbose: false, only: only, triesBackupAgain: mayRetry,
                startedAt: startedAt)
        }
        // As the tick does, once it has saved the retry; nil sends none yet.
        if let retrySaved { await outcome.retryCard?(retrySaved) }
        return outcome
    }

    /// jamf-cli exits 1 both for a server it could not reach and for a rejected sign-in; its text
    /// tells them apart, and the card promises a retry for the first only.
    func testAServerThatWasNotReachedIsTriedAgain() async throws {
        try moveToMidday()
        let away = try await run(backup(), says: Captured.noSuchHost, exits: 1)
        XCTAssertEqual(away.backupRetry?.profiles, [workspaceName])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(WebhookCapture.posted[0].contains("tried once more"))
    }

    /// Near this Mac's midnight no failure plans a retry, so the test runs in a zone where it is
    /// midday now.
    private func moveToMidday() throws {
        // Worked out once for all tests, in the zone of its first use.
        _ = Date.testNoon
        let saved = NSTimeZone.default
        addTeardownBlock { NSTimeZone.default = saved }
        let hour = Int(Date().timeIntervalSince1970) / 3600 % 24
        NSTimeZone.default = try XCTUnwrap(TimeZone(secondsFromGMT: (12 - hour) * 3600))
        XCTAssertTrue((12...13).contains(Calendar.current.component(.hour, from: Date())))
    }

    func testARejectedSignInWithTheSameExitCodeIsNot() async throws {
        try moveToMidday()
        let refused = try await run(backup(), says: Captured.rejectedSignIn, exits: 1)
        XCTAssertEqual(refused.exitCode, 1)
        XCTAssertNil(refused.backupRetry)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(
            WebhookCapture.posted[0].contains("sign-in was rejected"), WebhookCapture.posted[0])
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
    }

    /// A Mac that wakes: the first requests fail on the network, the rest on the credentials.
    func testARejectedSignInAfterANetworkErrorIsNotTriedAgain() async throws {
        try moveToMidday()
        let outcome = try await run(
            backup(), says: Captured.noSuchHost + "\n" + Captured.rejectedSignIn, exits: 1)
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertNil(outcome.backupRetry)
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
    }

    func testASignInRefusedAsUnauthorizedAfterANetworkErrorIsNotTriedAgain() async throws {
        try moveToMidday()
        let outcome = try await run(
            backup(),
            says: Captured.noSuchHost + "\nWARNING: failed to list scripts: HTTP 401 Unauthorized",
            exits: 1)
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertNil(outcome.backupRetry)
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
    }

    /// The card promises the later try only when it was saved, and waits to be told. What the
    /// webhook answers then still reaches Needs attention.
    func testACardPromisesNoRetryThatWasNotSaved() async throws {
        try moveToMidday()
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Jamf-Reports/\(workspaceName)/automation"),
            withIntermediateDirectories: true)
        let outcome = try await run(
            backup(), says: Captured.noSuchHost, exits: 1, retrySaved: nil)
        XCTAssertNotNil(outcome.backupRetry)
        XCTAssertEqual(WebhookCapture.posted.count, 0, "not before the retry is saved")
        WebhookCapture.respond(with: 500)
        await outcome.retryCard?(false)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertFalse(try XCTUnwrap(WebhookCapture.posted.first).contains("tried once more"))
        let item = try XCTUnwrap(
            AttentionLog.openItems(profile: workspaceName).first { $0.code == .webhookRejected })
        XCTAssertNotNil(item.runLog, "it still opens the run that failed")
    }

    /// A run of several workspaces saves its one retry at the end, so each card goes out when its
    /// workspace has failed and names no later try.
    func testEachWorkspacesCardGoesOutBeforeTheRunEndsAndPromisesNothing() async throws {
        try moveToMidday()
        for name in ["away-1", "away-2"] {
            try addWorkspace(name)
            let config = root.appendingPathComponent("Jamf-Reports/\(name)/config.yaml")
            let text = try String(contentsOf: config, encoding: .utf8)
                + "notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
            try text.write(to: config, atomically: true, encoding: .utf8)
        }
        let outcome = try await run(
            backup(all: true), says: Captured.noSuchHost, exits: 1, retrySaved: nil)
        XCTAssertEqual(outcome.backupRetry?.profiles, [workspaceName, "away-1", "away-2"])
        XCTAssertNil(outcome.retryCard)
        XCTAssertEqual(WebhookCapture.posted.count, 3)
        XCTAssertFalse(WebhookCapture.posted.contains { $0.contains("tried once more") })
    }

    /// A server that takes the connection and never answers is tried again like one that is not
    /// reached.
    func testAServerThatNeverAnswersIsTriedAgain() async throws {
        try moveToMidday()
        for line in RejectedSignInPrecedenceTests.unanswered {
            let outcome = try await run(
                backup(), says: RejectedSignInPrecedenceTests.smallerPage + "\n" + line, exits: 1)
            XCTAssertEqual(outcome.backupRetry?.profiles, [workspaceName], line)
        }
        let paged = try await run(
            backup(), says: RejectedSignInPrecedenceTests.smallerPage, exits: 1)
        XCTAssertNil(paged.backupRetry)
    }

    /// The background item hands its run the leave to plan a second try, and only that leave.
    func testTheBackgroundItemsRunPlansTheRetryOnlyWithLeave() async throws {
        try moveToMidday()
        for may in [true, false] {
            let outcome = try await run(
                backup(), says: Captured.noSuchHost, exits: 1, mayRetry: may,
                asTheBackgroundItem: true)
            XCTAssertEqual(outcome.exitCode, 1)
            XCTAssertEqual(outcome.backupRetry != nil, may)
        }
    }

    /// A run of every workspace that passes midnight: a workspace that fails after it has no
    /// "today" left, whenever its own part started.
    func testAWorkspaceThatFailsPastMidnightIsPromisedNoRetry() async throws {
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: Date()))
        for all in [false, true] {
            let outcome = try await run(
                backup(all: all), says: Captured.noSuchHost, exits: 1, startedAt: yesterday)
            XCTAssertNil(outcome.backupRetry, "all workspaces: \(all)")
        }
        XCTAssertFalse(WebhookCapture.posted.isEmpty)
        XCTAssertFalse(WebhookCapture.posted.contains { $0.contains("tried once more") })
    }

    /// A later jamf-cli may word it differently: that costs the retry, never the alert.
    func testWordingTheAppDoesNotKnowStillSendsTheCardAndPromisesNoRetry() async throws {
        let outcome = try await run(
            backup(), says: "WARNING: failed to list scripts: the server is away", exits: 1)
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertNil(outcome.backupRetry)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
    }

    /// A Run now, the retry itself and a CLI run pass no leave to plan one.
    func testARunThatMayNotRetryPlansNoneAndPromisesNone() async throws {
        let outcome = try await run(
            backup(), says: Captured.refusedConnection, exits: 1, mayRetry: false)
        XCTAssertNotEqual(outcome.exitCode, 0)
        XCTAssertNil(outcome.backupRetry)
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
    }

    /// The client login exits 3 as "authentication" for a certificate fault. A scheduled
    /// collect words it as a server not reached, never as a refused sign-in.
    func testACollectOnAnUntrustedCertificateIsNotCalledARefusedSignIn() async throws {
        var schedule = backup()
        schedule.mode = .snapshotOnly

        let outcome = try await run(
            schedule, says: UntrustedCertificate.clientLogin, exits: 3, onStdout: true)

        XCTAssertEqual(outcome.exitCode, 1)
        // The workspace's alias is random hex, which can itself hold "401".
        let card = try XCTUnwrap(WebhookCapture.posted.first)
            .replacing(/workspace-[0-9a-f]{8}/, with: "workspace")
        XCTAssertTrue(card.contains("server unreachable"), card)
        for wrong in ["sign-in", "401", "credentials", "Re-authenticate"] {
            XCTAssertFalse(card.contains(wrong), "\(wrong): \(card)")
        }
    }

    private func addWorkspace(_ name: String) throws {
        let folder = root.appendingPathComponent("Jamf-Reports/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: \(name)\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    func testARunOfEveryWorkspacePlansTheRetryForTheOnesThatFailed() async throws {
        try addWorkspace("fine")
        try addWorkspace("away")
        try moveToMidday()
        let outcome = try await run(
            backup(all: true), says: Captured.refusedConnection, exits: 1, fine: "fine")
        XCTAssertEqual(outcome.profiles.filter { $0.exitCode == 0 }.map(\.profile), ["fine"])
        XCTAssertEqual(outcome.backupRetry?.profiles, [workspaceName, "away"])

        let again = try await run(
            backup(all: true), says: Captured.refusedConnection, exits: 1, only: ["away"])
        XCTAssertEqual(again.profiles.map(\.profile), ["away"])
        let gone = try await run(
            backup(all: true), says: "not reached", exits: 1, only: ["excluded since"])
        XCTAssertEqual(gone.outcome, .skipped)
        XCTAssertTrue(gone.profiles.isEmpty, "none left to try again is not a run of them all")
    }

    /// With no jamf-cli to find: the run ends on an error no retry can fix.
    func testAFailureNoRetryCanFixPlansNoneAndPromisesNone() async throws {
        let outcome = await runSchedule(backup(), verbose: false, triesBackupAgain: true)
        XCTAssertNotEqual(outcome.exitCode, 0)
        XCTAssertNil(outcome.backupRetry)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertFalse(WebhookCapture.posted[0].contains("tried once more"))
    }

    private func configure(_ more: String, withProtect: Bool = true) throws {
        try ("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
            + (withProtect ? "protect:\n  enabled: true\n  profile: \"protect-login\"\n" : "")
            + more)
            .write(
                to: root.appendingPathComponent("Jamf-Reports/\(workspaceName)/config.yaml"),
                atomically: true, encoding: .utf8)
    }

    /// A scheduled backup whose Protect part failed exits 0 and sends a card for the day it began.
    func testAScheduledBackupWithoutItsProtectPartSendsACard() async throws {
        try configure("")
        let now = Date()
        for (daysAgo, count) in [(1.0, 1), (0, 2), (0, 2)] {
            let outcome = try await run(
                backup(), says: "boom", exits: 3, fine: workspaceName,
                startedAt: now.addingTimeInterval(-daysAgo * 86_400))
            XCTAssertEqual(outcome.exitCode, 0)
            XCTAssertEqual(WebhookCapture.posted.count, count, "\(daysAgo)")
        }
        let card = try XCTUnwrap(WebhookCapture.posted.last)
        XCTAssertTrue(card.contains("Backup is missing a part"), card)
        XCTAssertTrue(card.contains("Jamf Protect: its backup failed"), card)
    }

    /// Jamf Pro backups turned off for this folder, by a mistyped value too, and Protect not
    /// allowed there or not connected: each scheduled backup keeps nothing and exits 0, and the
    /// first says so in a card.
    func testAScheduledBackupThatCanKeepNothingSendsOneCard() async throws {
        let now = Date()
        for (sent, value, withProtect, says) in [
            (1, "false", true, "turn on Protect backups for this folder"),
            (2, "yes please", false, "Jamf Protect is not connected"),
        ] {
            try configure(
                "shared_workspace:\n  enabled: true\n"
                    + "backup:\n  pro_on_synced_storage: \(value)\n", withProtect: withProtect)
            for daysAgo in [2.0, 1, 0] {
                let outcome = try await run(
                    backup(), says: "not reached", exits: 3, fine: workspaceName,
                    startedAt: now.addingTimeInterval(-daysAgo * 86_400))
                XCTAssertEqual(outcome.exitCode, 0)
                XCTAssertEqual(outcome.outcome, .skipped)
                XCTAssertEqual(WebhookCapture.posted.count, sent, "\(value) \(daysAgo)")
            }
            let card = try XCTUnwrap(WebhookCapture.posted.last)
            XCTAssertTrue(card.contains("the backup kept nothing"), card)
            XCTAssertTrue(card.contains(says), card)
        }
    }

    /// With a webhook this Mac has not confirmed the log says that no card is sent, though the run
    /// that kept nothing did not fail.
    func testAScheduledBackupThatKeptNothingSaysThatNoCardIsSent() async throws {
        let off = "shared_workspace:\n  enabled: true\nbackup:\n  pro_on_synced_storage: false\n"
        let said = "[warn] no card about this is sent for '\(workspaceName)'"
        let folder = root.appendingPathComponent("Jamf-Reports/\(workspaceName)")
        for (hook, count) in [("", 0), ("/other", 1)] {
            try configure(off)
            let config = folder.appendingPathComponent("config.yaml")
            try String(contentsOf: config, encoding: .utf8)
                .replacingOccurrences(
                    of: WebhookCapture.webhookURL, with: WebhookCapture.webhookURL + hook)
                .write(to: config, atomically: true, encoding: .utf8)
            let outcome = try await run(
                backup(), says: "not reached", exits: 3, fine: workspaceName)
            XCTAssertEqual(outcome.outcome, .skipped)
            let logs = folder.appendingPathComponent("automation/logs")
            let text = try FileManager.default.contentsOfDirectory(atPath: logs.path)
                .map { try String(contentsOf: logs.appendingPathComponent($0), encoding: .utf8) }
                .joined(separator: "\n")
            XCTAssertEqual(text.components(separatedBy: said).count - 1, count, text)
            XCTAssertEqual(WebhookCapture.posted.count, 1, "the first run's card only")
        }
    }
}
