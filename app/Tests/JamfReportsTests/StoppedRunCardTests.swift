import Foundation
import XCTest
@testable import JamfReports

/// A scheduled run that stops with sources left, and that nothing will continue, is told: Partial,
/// exit 7 and a card with the count. The stop here is another workspace's refresh request, which
/// takes the same path as the run budget.
@MainActor
final class StoppedRunCardTests: XCTestCase {
    private let profile = "stopped"
    nonisolated(unsafe) private var root: URL!
    private var workspace: URL {
        root.appendingPathComponent("Jamf-Reports/\(profile)", isDirectory: true)
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stopped-run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
        let config = "jamf_cli:\n  profile: \(profile)\nnotify:\n  enabled: true\n"
            + "  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        WebhookCapture.start()
    }

    override func tearDown() async throws {
        ManualRefreshRequest.clear()
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private static let oneMac = #"[{"id":"1","general":{"name":"Mac-1"}}]"#

    private func standIn(onData: String = ":", computers: String = oneMac) throws -> URL {
        let url = root.appendingPathComponent("stand-in-cli")
        let logins = #"[{"name": "stopped", "url": "https://jamf.example.invalid", "#
            + #""auth-method": "oauth2"}]"#
        let security = #"[{"section":"summary","data":{"total_devices":1,"#
            + #""filevault_encrypted":1,"gatekeeper_enabled":1,"sip_enabled":1,"#
            + #""firewall_enabled":1}}]"#
        try """
        #!/bin/sh
        case "$*" in
          *"config list"*) echo '\(logins)'; exit 0 ;;
          *"computers list"*) \(onData); echo '\(computers)'; exit 0 ;;
          *"report security"*) \(onData); echo '\(security)'; exit 0 ;;
          *) echo '[]' ;;
        esac
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func schedule(_ mode: Schedule.RunMode = .jamfCLIFull) -> Schedule {
        Schedule(
            name: "nightly", profile: profile, schedule: "Daily 07:00", cadence: "daily",
            mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.\(profile).nightly")
    }

    private func withStandIn<T: Sendable>(
        onData: String = ":", computers: String = oneMac, _ body: @Sendable () async -> T
    ) async throws -> T {
        let stub = try standIn(onData: onData, computers: computers)
        let probe = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { nil }
        defer { JamfCLIInstaller.installedVersionProbe = probe }
        ProfileAuthMethod.invalidateCache()
        return await ExecutableLocator.$standIn.withValue(stub) { await body() }
    }

    private var cards: [String] {
        WebhookCapture.posted.filter { $0.contains("Sources not collected") }
    }

    private func assertTold(
        _ outcome: ScheduleRunOutcome, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(outcome.outcome, .partial, "\(outcome)", file: file, line: line)
        XCTAssertEqual(outcome.processExitCode, 7, "\(outcome)", file: file, line: line)
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)", file: file, line: line)
        XCTAssertTrue(
            cards.first?.contains("Partial") == true, "\(cards)", file: file, line: line)
    }

    private func stopOnAnotherWorkspaceRefresh() {
        ManualRefreshRequest.post(workspace: "another", full: true)
    }

    func testAStoppedRunWithNothingSavedIsPartialAndSaysHowManySourcesAreLeft() async throws {
        _ = useTemporaryTickLock()
        stopOnAnotherWorkspaceRefresh()
        let run = schedule()

        let outcome = try await withStandIn { await runSchedule(run, verbose: false) }

        assertTold(outcome)
    }

    func testAStoppedSnapshotOnlyRunIsToldToo() async throws {
        _ = useTemporaryTickLock()
        stopOnAnotherWorkspaceRefresh()
        let run = schedule(.snapshotOnly)

        let outcome = try await withStandIn { await runSchedule(run, verbose: false) }

        assertTold(outcome)
    }

    func testAStoppedRunThatStillWritesAReportFromCacheSaysSoOnItsCard() async throws {
        _ = useTemporaryTickLock()
        let run = schedule()
        _ = try await withStandIn { await runSchedule(run, verbose: false) }
        try forgetFetches()
        WebhookCapture.start()
        stopOnAnotherWorkspaceRefresh()

        // The tick's bypass of the once-a-day skip, so the second run of the day runs.
        let outcome = try await withStandIn {
            await ReportEngine.$isSameDayRetry.withValue(true) {
                await runSchedule(run, verbose: false)
            }
        }

        assertTold(outcome)
        XCTAssertTrue(cards.first?.contains(".xlsx") == true, "\(cards)")
    }

    /// The background item continues its own fire, so it holds the card; a Run now does not.
    func testOnlyTheRunsTheItemContinuesHoldTheirCard() async throws {
        _ = useTemporaryTickLock()
        stopOnAnotherWorkspaceRefresh()
        let env = TickEnvironment(
            lock: TickLock(url: root.appendingPathComponent(".tick.lock")),
            blockedURL: root.appendingPathComponent(".tick.blocked"),
            stateURL: root.appendingPathComponent("tick-state.json"),
            markerDir: root.appendingPathComponent("markers"),
            scheduleStore: ScheduleStore(), profiles: { [] })
        let fire = TickScheduler.DueRun(schedule: schedule(), reason: .fire)
        let held = try await withStandIn { await env.perform(fire) }
        XCTAssertEqual(held.outcome, .ok, "\(held)")
        XCTAssertEqual(cards, [])

        let now = TickScheduler.DueRun(schedule: schedule(), reason: .runNow)
        let told = try await withStandIn { await env.perform(now) }
        assertTold(told)
    }

    /// A peer's live claim, written to a file for `cp`, and the command that puts it in force.
    private func peerClaim() throws -> String {
        let config = workspace.appendingPathComponent("config.yaml")
        let text = try String(contentsOf: config, encoding: .utf8)
        try (text + "shared_workspace:\n  enabled: true\n")
            .write(to: config, atomically: true, encoding: .utf8)
        let folder = workspace.appendingPathComponent("automation", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = root.appendingPathComponent("peer-claim.json")
        try encoder.encode(SharedWorkspace.Claim(
            host: SharedWorkspace.Host(id: "PEER-BUSY", name: "busy-mac"),
            operation: "collect", startedAt: Date(),
            expiresAt: Date().addingTimeInterval(600), pid: 99, appVersion: "3.0.0"
        )).write(to: file)
        return "cp '\(file.path)' '\(folder.appendingPathComponent(".workspace-claim.json").path)'"
    }

    /// The command that asks the collect to stop for another workspace, once it has started.
    private func refreshRequest() throws -> String {
        stopOnAnotherWorkspaceRefresh()
        let file = root.appendingPathComponent("request.json")
        try FileManager.default.moveItem(at: ManualRefreshRequest.url(), to: file)
        return "cp '\(file.path)' '\(ManualRefreshRequest.url().path)'"
    }

    private func history() throws -> String {
        let logs = try WorkspacePaths.runHistoryDir(for: profile)
        let files = try FileManager.default.contentsOfDirectory(
            at: logs, includingPropertiesForKeys: nil)
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    func testAStoppedRunWhoseReportDefersToAPeerIsStillTold() async throws {
        _ = useTemporaryTickLock()
        let onData = try peerClaim() + "; " + refreshRequest()
        let run = schedule()

        let outcome = try await withStandIn(onData: onData) {
            await runSchedule(run, verbose: false)
        }

        XCTAssertTrue(try history().contains("busy-mac"), "the report stood down for the peer")
        assertTold(outcome)
    }

    /// A split with `left` still to collect, and the state the tick holds it in.
    private func openSplit(
        left: [String] = ["computers"], finished: TimeInterval = 0
    ) -> (SplitDay, TickState) {
        let now = Date()
        let split = SplitDay(
            day: Calendar.current.startOfDay(for: now),
            profiles: ["": SplitDay.ProfileProgress(
                planned: ["overview"] + left, left: left,
                lastFinished: now.addingTimeInterval(finished))],
            failed: false, opened: now)
        var state = TickState()
        let label = schedule().launchAgentLabel!
        state.lastStarted[label] = now
        state.lastSucceeded[label] = now
        state.splitDay[label] = split
        return (split, state)
    }

    /// What the tick says about the split once the continuation's run has ended with `outcome`.
    private func toldAfterContinuation(
        _ outcome: ScheduleRunOutcome, state: TickState
    ) async -> [String] {
        WebhookCapture.start()
        let (reasons, split) = await Self.wake(of: schedule(), state: state, outcome: outcome)
        XCTAssertEqual(reasons, [.continuation])
        XCTAssertNil(split, "the split is cleared")
        return cards
    }

    private nonisolated static func wake(
        of schedule: Schedule, state: TickState, outcome: ScheduleRunOutcome
    ) async -> ([TickScheduler.Reason], SplitDay?) {
        let sim = TickSimulation(schedule: schedule, state: state)
        sim.outcome = { _ in outcome }
        let reasons = await sim.run(wakes: [Date().addingTimeInterval(1)]).map(\.reason)
        return (reasons, sim.state.splitDay[schedule.launchAgentLabel ?? ""])
    }

    /// The Overview reads the run's status record as a success and raises nothing.
    private func assertNoHealthIssue(file: StaticString = #filePath, line: UInt = #line) {
        let inputs = LaunchAgentService.healthInputs(
            schedules: [schedule()], statusProfile: profile,
            refusal: { _ in nil }, warning: { _ in nil },
            agentsDir: root.appendingPathComponent("agents"))
        XCTAssertEqual(inputs.map(\.lastRunSuccess), [true], file: file, line: line)
        XCTAssertEqual(
            AutomationHealth.evaluate(inputs: inputs, wantsTicker: false), [],
            file: file, line: line)
    }

    private func continuation(
        _ split: SplitDay, onData: String, computers: String = oneMac,
        mode: Schedule.RunMode = .jamfCLIFull
    ) async throws -> ScheduleRunOutcome {
        let env = TickEnvironment(
            lock: TickLock(url: root.appendingPathComponent(".tick.lock")),
            blockedURL: root.appendingPathComponent(".tick.blocked"),
            stateURL: root.appendingPathComponent("tick-state.json"),
            markerDir: root.appendingPathComponent("markers"),
            scheduleStore: ScheduleStore(), profiles: { [] })
        let due = TickScheduler.DueRun(
            schedule: schedule(mode), reason: .continuation, continuing: split)
        return try await withStandIn(onData: onData, computers: computers) {
            await env.perform(due)
        }
    }

    func testAContinuationThatCollectedEverythingButDefersItsReportTellsNothing() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit()
        let onData = try peerClaim()

        let outcome = try await continuation(split, onData: onData)

        XCTAssertTrue(try history().contains("busy-mac"), "the report stood down for the peer")
        XCTAssertEqual(outcome.left, [], "\(outcome)")
        let told = await toldAfterContinuation(outcome, state: state)
        XCTAssertEqual(told, [])
    }

    func testAContinuationThatNeverCollectsBecauseOfAPeerIsTold() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit()
        _ = try peerClaim()
        try FileManager.default.copyItem(
            at: root.appendingPathComponent("peer-claim.json"),
            to: workspace.appendingPathComponent("automation/.workspace-claim.json"))

        let outcome = try await continuation(split, onData: ":")

        let told = await toldAfterContinuation(outcome, state: state)
        XCTAssertEqual(told.count, 1, "\(told)")
    }

    /// A peer that finished its collect a minute ago: a collect defers to it, a report does not.
    private func peerCollectedJustNow() throws {
        let folder = workspace.appendingPathComponent("automation/hosts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(SharedWorkspace.HostActivity(
            host: SharedWorkspace.Host(id: "PEER-BUSY", name: "busy-mac"),
            lastCollectAt: Date().addingTimeInterval(-60), appVersion: "3.0.0"
        )).write(to: folder.appendingPathComponent("busy-mac.json"))
    }

    /// A run that collects, then a peer's collect finished a minute ago, so the next
    /// continuation leaves its collect to it.
    private func collectedThenAPeerDid(_ split: SplitDay) async throws {
        _ = try peerClaim()
        let started = Date()
        _ = try await continuation(split, onData: ":", computers: "[]")
        // A source's record is stamped with the run's start, not the day's.
        let stamped = try XCTUnwrap(StateFileStore(
            directory: try WorkspacePaths.stateDir(for: profile)).lastRun(report: "computers"))
        XCTAssertGreaterThan(stamped, started.addingTimeInterval(-2))
        // The stand-in's answer is no shape the report reads, which would make it partial.
        try FileManager.default.removeItem(at: WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("update-device-failures", isDirectory: true))
        try peerCollectedJustNow()
        WebhookCapture.start()
    }

    private func forgetFetch(_ source: String) throws {
        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .clearRun(report: source)
    }

    /// One partial card with `count` sources, exit 7, the names in Run History, and no second
    /// line or card from the tick.
    private func assertNotCovered(
        _ names: String, count: Int, outcome: ScheduleRunOutcome, state: TickState,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertEqual(outcome.outcome, .partial, "\(outcome)", file: file, line: line)
        XCTAssertEqual(outcome.processExitCode, 7, file: file, line: line)
        let posted = WebhookCapture.posted
        XCTAssertEqual(posted.count, 1, "\(posted)", file: file, line: line)
        XCTAssertTrue(
            posted.first?.contains(#""Sources not collected","value":"\#(count)""#) == true,
            "\(posted)", file: file, line: line)
        let log = try history()
        XCTAssertTrue(
            log.contains("Sources not collected: \(count): \(names)"), log,
            file: file, line: line)
        let told = await toldAfterContinuation(outcome, state: state)
        XCTAssertEqual(told, [], file: file, line: line)
    }

    func testAPeerThatJustCollectedEverySourceLeftMakesTheRunOK() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit(left: ["computers", "security"])
        try await collectedThenAPeerDid(split)

        let outcome = try await continuation(split, onData: ":", computers: "[]")

        XCTAssertEqual(outcome.outcome, .ok, "\(outcome)")
        XCTAssertEqual(outcome.processExitCode, 0)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(cards, [], "the run's success card only")
        let log = try history()
        XCTAssertTrue(log.contains("the sources left (2) were collected by busy-mac"), log)
        let told = await toldAfterContinuation(outcome, state: state)
        XCTAssertEqual(told, [], "\(outcome)")
    }

    func testAPeerCollectThatMissedASourceLeftTellsThatOne() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit(left: ["computers", "security"])
        try await collectedThenAPeerDid(split)
        try forgetFetch("security")

        let outcome = try await continuation(split, onData: ":", computers: "[]")

        try await assertNotCovered("security", count: 1, outcome: outcome, state: state)
    }

    func testAnAddOnSourceThePeerNeverCollectedIsTold() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit(left: ["computers", "protect-overview"])
        try await collectedThenAPeerDid(split)

        let outcome = try await continuation(split, onData: ":", computers: "[]")

        try await assertNotCovered("protect-overview", count: 1, outcome: outcome, state: state)
    }

    func testAPeerStampWithNoSourceRecordTellsEverySourceLeft() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit(left: ["computers", "security"])
        try await collectedThenAPeerDid(split)
        try forgetFetches()

        let outcome = try await continuation(split, onData: ":", computers: "[]")

        try await assertNotCovered(
            "computers, security", count: 2, outcome: outcome, state: state)
    }

    /// The collect defers to a peer that just finished and the report to one writing it now.
    func testADeferredReportOverSourcesAPeerCollectedTellsNothing() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit()
        try await collectedThenAPeerDid(split)
        try FileManager.default.copyItem(
            at: root.appendingPathComponent("peer-claim.json"),
            to: workspace.appendingPathComponent("automation/.workspace-claim.json"))

        let outcome = try await continuation(split, onData: ":")

        XCTAssertEqual(outcome.outcome, .skipped, "\(outcome)")
        XCTAssertEqual(WebhookCapture.posted, [])
        let told = await toldAfterContinuation(outcome, state: state)
        XCTAssertEqual(told, [], "\(outcome)")
    }

    func testADeferredReportOverSourcesNoPeerCollectedIsTold() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit()
        try await collectedThenAPeerDid(split)
        try forgetFetch("computers")
        try FileManager.default.copyItem(
            at: root.appendingPathComponent("peer-claim.json"),
            to: workspace.appendingPathComponent("automation/.workspace-claim.json"))

        let outcome = try await continuation(split, onData: ":")

        try await assertNotCovered("computers", count: 1, outcome: outcome, state: state)
    }

    func testASnapshotOnlyContinuationTellsWhatThePeerMissed() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit(left: ["computers", "security"])
        try await collectedThenAPeerDid(split)
        try forgetFetch("security")

        let outcome = try await continuation(
            split, onData: ":", computers: "[]", mode: .snapshotOnly)

        try await assertNotCovered("security", count: 1, outcome: outcome, state: state)
    }

    /// A stood-down snapshot run wrote no summary, so it posts no success card.
    func testASnapshotOnlyContinuationThePeerCoveredReadsOKWithNoCard() async throws {
        _ = useTemporaryTickLock()
        let (split, state) = openSplit()
        try await collectedThenAPeerDid(split)

        let outcome = try await continuation(
            split, onData: ":", computers: "[]", mode: .snapshotOnly)

        // Read before assertCovered, which starts the capture again.
        XCTAssertEqual(WebhookCapture.posted, [])
        try await assertCovered(1, outcome: outcome, state: state)
    }

    private func stamp(_ source: String, at date: Date) throws {
        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .record(.landed, report: source, at: date)
    }

    func testOnlyASourceItsOwnSuccessStillAnswersForIsCovered() throws {
        let morning = try XCTUnwrap(
            Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: Date()))
        func ago(_ hours: Double) -> Date { morning.addingTimeInterval(-hours * 3600) }
        let stamps = [
            "overview": ago(8), "computers": ago(30), "school-users": ago(10),
            "protect-alerts": ago(1), "sofa": ago(1),
            // Within cadence yet due: yesterday's (patch titles, an add-on), past cadence,
            // a feed fetched before this Mac left it, and a stamp from the future.
            "patch-title-configurations": ago(8), "protect-overview": ago(8),
            "school-groups": ago(13), "policies": ago(50), "patch-release-dates": ago(3),
            "security": ago(-72),
        ]
        for (source, date) in stamps { try stamp(source, at: date) }
        // A pass of a round that had a scan kind off, so not this Mac's scan.
        try StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .recordDeviceScanRound(DeviceScanRound(
                started: ago(3), lastPass: ago(1), attempted: ["1"], remaining: 1,
                turnedOff: [ReportEngine.mdmCommandHealthKind]))
        let left = stamps.keys.sorted() + ["device scan", "scripts"]

        let rest = ReportEngine.notCovered(
            left, since: ago(2), now: morning, collectSkip: [], profile: profile)

        XCTAssertEqual(Set(rest), [
            "patch-title-configurations", "protect-overview", "school-groups", "policies",
            "patch-release-dates", "security", "device scan", "scripts"])
    }

    /// Jamf School stamps its device scan when it starts, so a scan cut short has a stamp and
    /// no snapshot.
    func testAStartedSchoolScanIsNotACollectedOne() throws {
        let since = Date().addingTimeInterval(-3_600)
        let kind = ReportEngine.schoolDeviceDetailKind
        try stamp(kind, at: Date().addingTimeInterval(-60))
        func rest() -> [String] {
            ReportEngine.notCovered(
                ["device scan"], since: since, now: Date(), collectSkip: [], profile: profile)
        }

        XCTAssertEqual(rest(), ["device scan"])

        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        try "[]".write(
            to: dir.appendingPathComponent("\(kind)_\(formatter.string(from: Date())).json"),
            atomically: true, encoding: .utf8)
        XCTAssertEqual(rest(), [])

        StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            .record(.failed(exitCode: 1), report: kind, at: Date().addingTimeInterval(-30))
        XCTAssertEqual(rest(), ["device scan"], "a later attempt failed")
    }

    /// Only a snapshot dates the School scan, not another file in its folder.
    func testAnotherFileInTheSchoolScanFolderIsNotASnapshot() throws {
        let since = Date().addingTimeInterval(-3_600)
        let kind = ReportEngine.schoolDeviceDetailKind
        try stamp(kind, at: Date().addingTimeInterval(-60))
        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "note".write(
            to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        XCTAssertEqual(
            ReportEngine.notCovered(
                ["device scan"], since: since, now: Date(), collectSkip: [], profile: profile),
            ["device scan"])
    }

    private static let scanKinds = [
        ReportEngine.ddmDeviceStatusKind, ReportEngine.mdmCommandHealthKind,
    ]
    private static let feedKinds = [ReportEngine.sofaKind, ReportEngine.patchReleaseDatesKind]

    /// What a peer's collect leaves in the shared state folder: a success, or a failed attempt.
    private func peerRecords(
        _ sources: [String], _ outcome: StateFileStore.KindOutcome = .landed,
        ago: TimeInterval = 0
    ) throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        for source in sources {
            store.record(outcome, report: source, at: Date().addingTimeInterval(-ago))
        }
    }

    private func forget(_ sources: [String]) throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        for source in sources {
            store.clearRun(report: source)
            store.clearFailures(report: source)
        }
        store.clearDeviceScanRound()
    }

    /// A split this Mac left an hour ago with `left`, then a peer's collect a minute ago.
    private func leftAnHourAgo(
        _ left: [String], peer: () throws -> Void
    ) async throws -> (ScheduleRunOutcome, TickState) {
        try await collectedThenAPeerDid(openSplit(finished: -3_600).0)
        let (split, state) = openSplit(left: left, finished: -3_600)
        try forget(Self.scanKinds + Self.feedKinds)
        try peer()
        let outcome = try await continuation(split, onData: ":", computers: "[]")
        return (outcome, state)
    }

    private func assertCovered(
        _ count: Int, outcome: ScheduleRunOutcome, state: TickState,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertEqual(outcome.outcome, .ok, "\(outcome)", file: file, line: line)
        XCTAssertEqual(outcome.processExitCode, 0, file: file, line: line)
        XCTAssertEqual(cards, [], file: file, line: line)
        let log = try history()
        XCTAssertTrue(
            log.contains("the sources left (\(count)) were collected by busy-mac"), log,
            file: file, line: line)
        assertNoHealthIssue(file: file, line: line)
        let told = await toldAfterContinuation(outcome, state: state)
        XCTAssertEqual(told, [], file: file, line: line)
    }

    func testAPeersFullCollectCoversWhatADefaultScheduleLeft() async throws {
        _ = useTemporaryTickLock()
        let left = ["computers", "security", "sofa", "patch-release-dates", "device scan"]

        let (outcome, state) = try await leftAnHourAgo(left) {
            try peerRecords(Self.scanKinds + Self.feedKinds)
        }

        try await assertCovered(5, outcome: outcome, state: state)
    }

    func testAPeersFailedScanIsTold() async throws {
        _ = useTemporaryTickLock()

        let (outcome, state) = try await leftAnHourAgo(["computers", "device scan"]) {
            try peerRecords(Self.scanKinds, ago: 86_400)
            try peerRecords(Self.scanKinds, .failed(exitCode: 1))
        }

        try await assertNotCovered("device scan", count: 1, outcome: outcome, state: state)
    }

    func testOnePassOfAnOpenRoundCoversTheScan() async throws {
        _ = useTemporaryTickLock()

        let (outcome, state) = try await leftAnHourAgo(["computers", "device scan"]) {
            let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            try store.recordDeviceScanRound(DeviceScanRound(
                started: Date().addingTimeInterval(-7_200), lastPass: Date(),
                attempted: ["1"], remaining: 1))
        }

        try await assertCovered(2, outcome: outcome, state: state)
    }

    func testAPeersFailedFeedFetchIsTold() async throws {
        _ = useTemporaryTickLock()

        let (outcome, state) = try await leftAnHourAgo(["computers"] + Self.feedKinds) {
            try peerRecords(Self.feedKinds, ago: 86_400)
            try peerRecords(Self.feedKinds, .failed(exitCode: 1))
        }

        try await assertNotCovered(
            "sofa, patch-release-dates", count: 2, outcome: outcome, state: state)
    }

    func testAStampFromAheadOfNowOrBeforeThisPartIsTold() async throws {
        _ = useTemporaryTickLock()

        let (outcome, state) = try await leftAnHourAgo(["computers"] + Self.feedKinds) {
            try peerRecords([ReportEngine.sofaKind], ago: -3_600)
            try peerRecords([ReportEngine.patchReleaseDatesKind], ago: 3_660)
        }

        try await assertNotCovered(
            "sofa, patch-release-dates", count: 2, outcome: outcome, state: state)
    }

    /// Both Macs stopped, and each stamped its stopped collect, so each continuation defers to
    /// the other. Neither fetched the sources left, so each tells what is still due.
    func testTwoMacsThatBothStoppedEachTellWhatIsStillDue() async throws {
        _ = useTemporaryTickLock()
        _ = try peerClaim()
        stopOnAnotherWorkspaceRefresh()
        let run = schedule()
        _ = try await withStandIn { await runSchedule(run, verbose: false) }
        ManualRefreshRequest.clear()
        // The premise: a stopped collect stamps this Mac, so the other Mac defers to it too.
        let hosts = workspace.appendingPathComponent("automation/hosts", isDirectory: true)
        let own = try FileManager.default.contentsOfDirectory(
            at: hosts, includingPropertiesForKeys: nil)
        XCTAssertFalse(own.isEmpty, "the stopped collect stamped this Mac")
        WebhookCapture.start()
        let (split, state) = openSplit(left: ["computers", "security"], finished: -3_600)
        try peerRecords(["computers", "security"], ago: 3 * 86_400)
        try peerCollectedJustNow()

        let outcome = try await continuation(split, onData: ":", computers: "[]")

        try await assertNotCovered(
            "computers, security", count: 2, outcome: outcome, state: state)
    }

    private func forgetFetches() throws {
        let stateDir = try WorkspacePaths.stateDir(for: profile)
        let stamps = try FileManager.default.contentsOfDirectory(
            at: stateDir, includingPropertiesForKeys: nil)
        for stamp in stamps where stamp.pathExtension == "last" {
            try FileManager.default.removeItem(at: stamp)
        }
    }
}
