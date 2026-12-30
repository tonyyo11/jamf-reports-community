import XCTest
@testable import JamfReports

/// A scheduled collect that exits 0 is read by everything downstream — Run
/// History, the freshness banner, the webhook digest — as "the fleet was polled
/// today". These pin the three ways that used to be false: jamf-cli never
/// launched, this Mac stood down for a peer, and the day's summary never
/// reached disk.
final class CollectHonestyTests: XCTestCase {

    private var root: URL!
    private var binDir: URL!
    private let profile = "honesty"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Honesty-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true
        )
        binDir = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func writeConfig(_ yaml: String) throws {
        let ws = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try yaml.write(to: ws.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    /// A file that exists but cannot be executed, so `Process.run()` throws for
    /// every invocation — the launch-failure shape, not a non-zero exit. NOT
    /// named `jamf-cli`: `CLIBridge.codesignGate` keys on exactly that filename
    /// and would refuse before the launch is even attempted.
    private func makeUnlaunchableStub() throws -> URL {
        let url = binDir.appendingPathComponent("stub-cli")
        try "not an executable\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: url.path
        )
        return url
    }

    /// A launchable stub with a fixed exit code. Same naming constraint as above.
    private func makeStub(exitCode: Int, stdout: String = "[]") throws -> URL {
        let url = binDir.appendingPathComponent("stub-cli")
        let script = """
        #!/bin/sh
        printf '%s' '\(stdout)'
        exit \(exitCode)
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path
        )
        return url
    }

    // MARK: - M3: a launch outage is an outage

    /// Before the sentinel outcome, a run where jamf-cli failed to launch for
    /// EVERY kind appended nothing to `outcomes` — and an empty outcome set is
    /// not "dead", so the run fell through to the summary step and recorded a
    /// clean exit 0 while having fetched nothing at all.
    ///
    /// Scoped to the scan tier (two kinds) so the one-retry-with-3s-backoff per
    /// kind does not make this a two-minute test.
    func testEveryKindFailingToLaunchIsReportedAsADeadCollect() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let stub = try makeUnlaunchableStub()
        let collector = LogTextCollector()

        do {
            try await ReportEngine.collect(
                workspace: WorkspaceID(validating: profile),
                profile: profile,
                workspacePaths: WorkspacePaths.self,
                tiers: [.scan],
                force: true,
                locateJamfCLI: { stub },
                onLine: collector.append
            )
            XCTFail("a run that could not launch jamf-cli at all must not succeed")
        } catch ReportEngineError.collectDead(_, let failedCount, _) {
            XCTAssertEqual(failedCount, 2, "both scan-tier kinds must count as failures")
        }

        XCTAssertTrue(
            collector.texts.contains { $0.contains("launch failed") },
            "the launch failure must be visible in the run log; got: \(collector.texts)"
        )
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: summaries.path)) ?? []
        XCTAssertTrue(written.isEmpty,
                      "no summary may be written from a run that fetched nothing: \(written)")
    }

    /// The counter has to survive the run too, and with no exit code — the
    /// process never ran, so there is none to record.
    func testLaunchFailureIsPersistedWithNoExitCode() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let stub = try makeUnlaunchableStub()

        _ = try? await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile,
            workspacePaths: WorkspacePaths.self,
            tiers: [.scan],
            force: true,
            locateJamfCLI: { stub },
            onLine: { _ in }
        )

        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        XCTAssertEqual(store.failures(report: "patch-device-failures")?.count, 1)
        XCTAssertNil(store.lastFailureExitCode(for: "patch-device-failures"),
                     "a process that never launched has no exit code to remember")
    }

    /// The sentinel has to be a value every downstream verdict reads correctly:
    /// not success, not a usage error the outage guard forgives, and not an
    /// auth signal.
    func testLaunchFailureSentinelIsNeitherSuccessNorAuthNorUsage() {
        let sentinel = ReportEngine.launchFailureExitCode
        XCTAssertNotEqual(sentinel, 0)
        XCTAssertNotEqual(sentinel, CLIBridge.exitCodePartialFailure)
        XCTAssertNotEqual(sentinel, CLIBridge.exitCodeUsage)
        XCTAssertNotEqual(sentinel, CLIBridge.exitCodeUnauthorized)

        let launchFailed = [ReportEngine.CollectOutcome(kind: "security", exitCode: sentinel)]
        XCTAssertTrue(ReportEngine.isCollectDead(launchFailed, savedKinds: []),
                      "an all-launch-failure run is a total outage")
        XCTAssertFalse(ReportEngine.isCollectAuthDead(launchFailed, savedKinds: []),
                       "a launch failure says nothing about credentials")
        XCTAssertFalse(
            ReportEngine.isCollectDead(launchFailed, savedKinds: [], skippedNotDueCount: 1),
            "the not-due veto must still apply"
        )
    }

    /// Every command exited 0 and printed nothing, so nothing was saved: the run fetched no
    /// data and must not read as healthy.
    func testExitZeroWithNothingSavedIsADeadCollect() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let stub = try makeStub(exitCode: 0, stdout: "")

        do {
            try await ReportEngine.collect(
                workspace: WorkspaceID(validating: profile),
                profile: profile, workspacePaths: WorkspacePaths.self, tiers: [.scan],
                force: true, locateJamfCLI: { stub }, onLine: { _ in })
            XCTFail("a run that saved nothing must not succeed")
        } catch ReportEngineError.collectDead(_, let failedCount, _) {
            XCTAssertEqual(failedCount, 2)
        }
    }

    /// A 401 alongside a launch failure is still auth-dead: the sentinel must
    /// not be mistaken for a success that would prove credentials are alive.
    func testLaunchFailureDoesNotMaskAnAuthFailure() {
        let outcomes = [
            ReportEngine.CollectOutcome(
                kind: "security", exitCode: ReportEngine.launchFailureExitCode),
            ReportEngine.CollectOutcome(
                kind: "computers", exitCode: CLIBridge.exitCodeUnauthorized),
        ]
        XCTAssertTrue(ReportEngine.isCollectAuthDead(outcomes, savedKinds: []))
    }

    /// S3: the `[partial]` line names every kind whose data did not land, and a
    /// launch-failed kind is one of those — it has an outcome but nothing saved.
    func testLaunchFailedKindIsNamedAmongTheDegradedSources() {
        let outcomes = [
            ReportEngine.CollectOutcome(kind: "security", exitCode: 0),
            ReportEngine.CollectOutcome(
                kind: "patch-status", exitCode: ReportEngine.launchFailureExitCode),
        ]
        XCTAssertEqual(
            ReportEngine.degradedKinds(outcomes: outcomes, savedKinds: ["security"]),
            ["patch-status"]
        )
    }

    /// A School or Protect collect that lands some sources and not others says so, in the
    /// line the watcher and Run History read; one that lands everything says nothing.
    func testReportUnlandedReadsAsPartialToTheWatcher() {
        let collector = LogTextCollector()
        ReportEngine.reportUnlanded(["protect-alerts"], attempted: 4, onLine: collector.append)
        let watcher = CollectHonestyWatcher()
        collector.texts.forEach(watcher.observe)
        XCTAssertEqual(collector.texts.count, 1)
        XCTAssertTrue(watcher.incomplete, "got: \(collector.texts)")

        let clean = LogTextCollector()
        ReportEngine.reportUnlanded([], attempted: 4, onLine: clean.append)
        XCTAssertTrue(clean.texts.isEmpty)
    }

    // MARK: - S1: standing down is not a success

    func testStandDownLineCarriesThePartialMarker() {
        let line = ReportEngine.standDownLine(
            reason: "[info] skipping collect — peer-mac collected 4 minutes ago"
        )
        XCTAssertTrue(line.hasPrefix("[partial] stood down: "), "got: \(line)")
        XCTAssertTrue(line.contains("peer-mac collected 4 minutes ago"),
                      "the operator still needs the reason; got: \(line)")
        XCTAssertFalse(line.contains("[info]"),
                       "one level tag per line, or LogLevel.from reads the wrong one")
    }

    func testStandDownLineWithoutAnInnerTagIsLeftAlone() {
        let line = ReportEngine.standDownLine(reason: "another machine is working here")
        XCTAssertEqual(line, "[partial] stood down: another machine is working here")
    }

    /// A collect that stood down for a peer and then rendered a report from the cache: with
    /// every sheet written the row stays skipped as before, but a sheet that failed to write is
    /// not the stand-down's to hide (`HeadlessRun`'s generate half, `CLIRunSignals.finishSuccess`).
    func testAStandDownKeepsItsRowOnlyWhenEverySheetWasWritten() {
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.standDownLine(reason: "[info] peer collected recently"))
        XCTAssertEqual(watcher.reportOutcome(sheetFailures: 0), .skipped)
        let failed = watcher.reportOutcome(sheetFailures: 2)
        XCTAssertEqual(failed, .partial)
        XCTAssertEqual(failed.exitCode(passthrough: 0), 7)

        let plain = CollectHonestyWatcher()
        XCTAssertEqual(plain.reportOutcome(sheetFailures: 0), .ok)
        XCTAssertEqual(plain.reportOutcome(sheetFailures: 1), .partial)
        // A collect that wrote no sheets (the app's refresh, the first-collect flow) passes its
        // own exit code through the same rule.
        XCTAssertEqual(plain.reportOutcome(exitCode: 1), .failed)
        XCTAssertEqual(watcher.reportOutcome(exitCode: 0), .skipped)
    }

    /// A report written without a source it could not read is partial, and a stand-down does not
    /// hide it: no sheet failed, so the count stays 0 and the flag carries it.
    func testAReportWrittenWithoutASourceIsPartialEvenAfterAStandDown() {
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.standDownLine(reason: "[info] peer collected recently"))
        let outcome = watcher.reportOutcome(reportIncomplete: true)
        XCTAssertEqual(outcome, .partial)
        XCTAssertEqual(outcome.exitCode(passthrough: 0), 7)
        XCTAssertEqual(watcher.reportOutcome(), .skipped)

        let plain = CollectHonestyWatcher()
        XCTAssertEqual(plain.reportOutcome(reportIncomplete: true), .partial)
        XCTAssertEqual(plain.reportOutcome(), .ok)
    }

    /// The marker only earns its keep if Run History downgrades the run.
    func testRunHistoryReadsAStandDownAsPartial() {
        let line = ReportEngine.standDownLine(reason: "[info] peer collected recently")
        let logURL = root.appendingPathComponent("no-such-workspace/automation/logs/x.log")
        XCTAssertTrue(
            RunHistoryService.isPartialRun(logTailText: line + "\nexit 0 after 2s")
        )
    }

    /// End to end: a peer that collected minutes ago makes this Mac stand down,
    /// and the run says so on the stream. The gate runs before any jamf-cli work, so a peer already
    /// working is a reason to defer whether or not this Mac could have collected.
    func testCollectStandsDownForARecentPeerAndSaysSo() async throws {
        try writeConfig("shared_workspace:\n  enabled: true\n")
        try writePeerCollect(at: Date())
        let collector = LogTextCollector()

        let disposition = try ReportEngine.environmentGate(
            workspace: WorkspaceID(validating: profile), workspacePaths: WorkspacePaths.self,
            tiers: Set(CollectionTier.allCases), force: false, now: Date(),
            onLine: collector.append)

        XCTAssertEqual(disposition, .stop(.stoodDown),
                       "CollectRouter keys Protect on this; a stand-down is not a collect")
        let standDown = collector.texts.filter { $0.hasPrefix(ReportEngine.standDownMarker) }
        XCTAssertEqual(standDown.count, 1, "got: \(collector.texts)")
        XCTAssertTrue(try XCTUnwrap(standDown.first).contains("peer-mac"),
                      "the line must name who collected; got: \(standDown)")
    }

    /// The watcher is what carries those facts to the scheduled-run caller,
    /// since `CollectRouter.run`, which the scheduled path calls, returns Void.
    func testWatcherRecognizesBothDishonestyMarkers() {
        let standDown = CollectHonestyWatcher()
        standDown.observe("[info] collecting security for prod")
        XCTAssertTrue(standDown.producedFreshSnapshot)

        standDown.observe(ReportEngine.standDownLine(reason: "[info] peer collected recently"))
        XCTAssertTrue(standDown.stoodDown)
        XCTAssertFalse(standDown.producedFreshSnapshot)

        let summaryFailed = CollectHonestyWatcher()
        summaryFailed.observe("\(ReportEngine.summaryNotWrittenMarker) permission denied")
        XCTAssertTrue(summaryFailed.summaryWriteFailed)
        XCTAssertFalse(summaryFailed.stoodDown,
                       "the two markers are different problems and must not be conflated")
        XCTAssertFalse(summaryFailed.producedFreshSnapshot)
    }

    /// The flag the scheduled snapshot-only path gates its success card on.
    ///
    /// A snapshot-only run's entire product is the day's summary — it renders no
    /// workbook — so a card from a run that wrote none names an artifact that
    /// does not exist. Gating on the stand-down alone (which is what this
    /// started as) leaves the summary-write failure posting a clean success, so
    /// this pins that EITHER marker is enough to suppress it.
    func testEitherMarkerSuppressesTheSuccessCard() {
        for marker in [ReportEngine.standDownLine(reason: "[info] peer collected recently"),
                       "\(ReportEngine.summaryNotWrittenMarker) permission denied"] {
            let watcher = CollectHonestyWatcher()
            watcher.observe("[info] collecting security for prod")
            watcher.observe(marker)
            XCTAssertFalse(watcher.producedFreshSnapshot,
                           "a success card must not be posted after: \(marker)")
        }
    }

    /// A healthy run must leave the watcher silent, or every run reads as
    /// degraded and the markers stop meaning anything.
    func testWatcherIsQuietOnAHealthyRun() {
        let watcher = CollectHonestyWatcher()
        for line in ["[info] collecting security for prod",
                     "[ok] security: 1024 bytes",
                     "[partial] 1 of 30 source(s) did not land this run: groups — earlier "
                        + "snapshots are used where they exist",
                     "[ok] wrote summary_2026-09-02.json — trend chart and StaleDataBanner "
                        + "will reflect this run"] {
            watcher.observe(line)
        }
        XCTAssertFalse(watcher.stoodDown)
        XCTAssertFalse(watcher.summaryWriteFailed)
        XCTAssertTrue(watcher.producedFreshSnapshot)
    }

    /// "Trends updated" needs the summary-written line from this run: a run that kept the
    /// summary already there (nothing due, or stopped for a refresh) moved nothing.
    func testOnlyARunThatWroteTheSummaryAdvancesTrends() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("trends-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wrote = CollectHonestyWatcher()
        XCTAssertTrue(ReportEngine.writeSummaryFile(
            DailySummary(
                date: "2026-11-28", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli"),
            to: dir.appendingPathComponent("summary_2026-11-28.json"),
            onLine: { wrote.observe($0.text) }))
        XCTAssertTrue(wrote.advancedTrends)

        let kept = CollectHonestyWatcher()
        for line in ["[info] collecting overview for prod",
                     "\(ReportEngine.stoppedEarlyMarker)stopped for a manual refresh; 6 sources "
                        + "left for the next run: security",
                     "[info] summary_2026-11-28.json already exists — leaving existing file in place"] {
            kept.observe(line)
        }
        XCTAssertTrue(kept.producedFreshSnapshot, "nothing failed")
        XCTAssertFalse(kept.advancedTrends)

        // A summary written before the slow sources counts, though the run then stopped and
        // the end of it kept that file.
        let early = CollectHonestyWatcher()
        for line in [ReportEngine.earlySummaryWrittenLine,
                     "\(ReportEngine.stoppedEarlyMarker)run budget used (45 minutes); 1 source "
                        + "left for the next run: patch-status",
                     "[info] summary_2026-11-28.json already exists — leaving existing file in place"] {
            early.observe(line)
        }
        XCTAssertTrue(early.advancedTrends)

        wrote.observe(ReportEngine.standDownLine(reason: "[info] peer collected recently"))
        XCTAssertFalse(wrote.advancedTrends)
    }

    /// Drives the background item's same-day retry: a source or summary that did not land
    /// is incomplete; a stand-down or a report's sheet failures are not.
    func testWatcherFlagsOnlyMissingDataAsIncomplete() {
        let degraded = CollectHonestyWatcher()
        degraded.observe("[ok] security: 1024 bytes")
        XCTAssertFalse(degraded.incomplete)
        degraded.observe("[partial] 1 of 30 source(s) did not land this run: groups")
        XCTAssertTrue(degraded.incomplete)
        XCTAssertTrue(degraded.producedFreshSnapshot, "a degraded source still advances Trends")

        let lostSummary = CollectHonestyWatcher()
        lostSummary.observe("\(ReportEngine.summaryNotWrittenMarker) no source landed this run")
        XCTAssertTrue(lostSummary.incomplete)

        let stoodDown = CollectHonestyWatcher()
        stoodDown.observe(ReportEngine.standDownLine(reason: "[info] peer collected recently"))
        XCTAssertFalse(stoodDown.incomplete, "another Mac collected; there is nothing to retry")

        // A peer's live claim ends; the same-day retry can collect after it.
        let liveClaim = CollectHonestyWatcher()
        liveClaim.observe(ReportEngine.standDownLine(
            reason: "[warn] peer-mac is running collect in this workspace until shortly — "
                + ReportEngine.liveClaimStandDownSuffix))
        XCTAssertTrue(liveClaim.stoodDown)
        XCTAssertTrue(liveClaim.incomplete)
        XCTAssertTrue(liveClaim.retryCouldHelp { _ in false })
        XCTAssertFalse(liveClaim.producedFreshSnapshot)

        let sheets = CollectHonestyWatcher()
        sheets.observe(partialRunMarker(sheetFailures: 2))
        XCTAssertFalse(sheets.incomplete, "sheet failures are a report problem, not missing data")
    }

    /// A device scan that landed with a few devices missing is a landed kind, and a same-day
    /// retry would find the scan not due. Over budget or stopped, nothing was written: that
    /// is missing data and stays incomplete.
    func testWatcherDoesNotRetryADeviceScanThatLandedWithGaps() {
        let gaps = CollectHonestyWatcher()
        gaps.observe("[partial] mdm-command-health: 1 of 4 devices did not respond")
        XCTAssertFalse(gaps.incomplete, "the snapshot landed; a retry cannot rescan it")

        let overBudget = CollectHonestyWatcher()
        overBudget.observe("[partial] ddm-device-status: 2 of 4 devices failed — not written")
        XCTAssertTrue(overBudget.incomplete)

        let stopped = CollectHonestyWatcher()
        stopped.observe("[partial] mdm-command-health: stopped after exit 5 — not written")
        XCTAssertTrue(stopped.incomplete)
    }

    // MARK: - Same-day retry and failures a retry repeats (#207)

    private func noSourceLandedLine(
        _ reason: String = ReportEngine.noSourceLandedReason
    ) -> String {
        "\(ReportEngine.summaryNotWrittenMarker) \(reason) — Trends did not advance"
    }

    /// The field case: a freshness run attempted only update-status, which failed because
    /// Managed Software Update Plans is off. A retry repeats that, so the run counts as
    /// complete for the retry, and is still Partial everywhere else.
    func testARunMissingOnlyPermanentlyFailingSourcesIsNotRetried() throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        let cause = FailureCause.classify(
            exitCode: 0, stdout: Data(), sawSoftwareUpdatePlansOffOnStderr: true)
        store.record(.failed(exitCode: 0), report: "update-status", at: Date(), cause: cause)

        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.unlandedSourcesLine(["update-status"], attempted: 1))
        watcher.observe(noSourceLandedLine())
        XCTAssertTrue(watcher.incomplete, "Run History still reads the run as Partial")
        XCTAssertFalse(watcher.retryCouldHelp(profile: profile))
    }

    /// The Jamf Pro wording (Platform kinds landed, Jamf Pro did not) is read the same way.
    func testTheJamfProWordingIsClassifiedLikeTheFirst() throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        store.record(.failed(exitCode: CLIBridge.exitCodeUsage), report: "computers", at: Date())
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.unlandedSourcesLine(["computers"], attempted: 1))
        watcher.observe(noSourceLandedLine(ReportEngine.noJamfProSourceLandedReason))
        XCTAssertTrue(watcher.incomplete)
        XCTAssertFalse(watcher.retryCouldHelp(profile: profile),
                       "an unexplained [partial] would make the retry worthwhile")
    }

    /// Exit 2 and 8 repeat on a retry too: the self-remediation rule.
    func testUsageAndPolicyExitsAreNotRetried() throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        let codes = [CLIBridge.exitCodeUsage, CLIBridge.exitCodeRefusedByPolicy]
        for code in codes {
            store.record(.failed(exitCode: code), report: "kind-\(code)", at: Date())
        }
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.unlandedSourcesLine(codes.map { "kind-\($0)" }, attempted: 5))
        XCTAssertFalse(watcher.retryCouldHelp(profile: profile))
    }

    /// Unlike self-remediation, the same-day retry still reaches an exit-3 kind, so it lands
    /// once someone re-authenticates (#226 5a).
    func testRejectedCredentialsStillGetTheSameDayRetry() throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        store.record(
            .failed(exitCode: CLIBridge.exitCodeUnauthorized), report: "groups", at: Date())
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.unlandedSourcesLine(["groups"], attempted: 5))
        XCTAssertTrue(watcher.retryCouldHelp(profile: profile))
    }

    /// A School or Protect source that failed with exit 5 (missing permission) is classified
    /// as Pro kinds are, so the retry leaves it alone.
    func testAProtectKindThatFailedForAMissingPermissionIsNotRetried() throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        store.record(
            .failed(exitCode: CLIBridge.exitCodePermissionDenied), report: "protect-alerts",
            at: Date(),
            cause: FailureCause.classify(
                exitCode: CLIBridge.exitCodePermissionDenied, stdout: Data()))
        let watcher = CollectHonestyWatcher()
        let collector = LogTextCollector()
        ReportEngine.reportUnlanded(["protect-alerts"], attempted: 4, onLine: collector.append)
        collector.texts.forEach(watcher.observe)
        XCTAssertTrue(watcher.incomplete)
        XCTAssertFalse(watcher.retryCouldHelp(profile: profile))
    }

    func testAProtectCollectThatThrewIsNotRetriedUnlessSomethingElseCouldBe() {
        let alone = CollectHonestyWatcher()
        alone.observe("\(ReportEngine.protectCollectFailedMarker)jamf-cli not found")
        XCTAssertTrue(alone.incomplete)
        XCTAssertFalse(alone.retryCouldHelp { _ in false })

        let withOther = CollectHonestyWatcher()
        withOther.observe(ReportEngine.unlandedSourcesLine(["groups"], attempted: 9))
        withOther.observe("\(ReportEngine.protectCollectFailedMarker)jamf-cli not found")
        XCTAssertTrue(withOther.retryCouldHelp { _ in false })
        XCTAssertFalse(withOther.retryCouldHelp { _ in true })
    }

    func testOneMissingSourceARetryCouldFetchStillRetries() throws {
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        store.record(
            .failed(exitCode: CLIBridge.exitCodeRefusedByPolicy), report: "ddm-status", at: Date())
        store.record(.failed(exitCode: 1), report: "groups", at: Date())
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.unlandedSourcesLine(["ddm-status", "groups"], attempted: 9))
        XCTAssertTrue(watcher.retryCouldHelp(profile: profile))
    }

    /// A summary that failed for a reason of its own is not explained by the missing sources.
    func testASummaryFailureOfItsOwnStillRetries() {
        let watcher = CollectHonestyWatcher()
        watcher.observe(ReportEngine.unlandedSourcesLine(["update-status"], attempted: 3))
        watcher.observe("\(ReportEngine.summaryNotWrittenMarker) the summaries directory "
            + "could not be created — Trends did not advance")
        XCTAssertTrue(watcher.retryCouldHelp { _ in true })
    }

    /// A device-scan kind that was not written is judged by its own last failure.
    func testAStoppedDeviceScanKindIsJudgedByItsOwnFailure() {
        let watcher = CollectHonestyWatcher()
        watcher.observe("[partial] mdm-command-health: stopped after exit 8 — not written")
        XCTAssertFalse(watcher.retryCouldHelp { $0 == "mdm-command-health" })
        XCTAssertTrue(watcher.retryCouldHelp { _ in false })
    }

    func testACompleteRunNeverAsksForARetry() {
        let watcher = CollectHonestyWatcher()
        watcher.observe("[ok] security: 1024 bytes")
        watcher.observe(partialRunMarker(sheetFailures: 1))
        XCTAssertFalse(watcher.retryCouldHelp { _ in false })
    }

    /// The real lines of a collect whose sources all exited 2: the rule reads the kinds back
    /// from them and finds nothing a retry could fetch.
    func testAUsageOnlyCollectIsNotRetriedTheSameDay() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let stub = try makeStub(exitCode: 2, stdout: "")
        let collector = LogTextCollector()
        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self, tiers: [.scan],
            force: true, locateJamfCLI: { stub }, onLine: collector.append)

        let watcher = CollectHonestyWatcher()
        collector.texts.forEach(watcher.observe)
        XCTAssertTrue(watcher.incomplete, "\(collector.texts)")
        XCTAssertFalse(watcher.retryCouldHelp(profile: profile), "\(collector.texts)")
    }

    // MARK: - S2: a summary that never landed

    /// The write failure used to be a plain `[warn]`, so a run whose trend point
    /// never reached disk still printed "— Trends updated" and recorded a clean
    /// run. Now it carries the `[partial]` marker and the emitter reports false.
    func testFailedSummaryWriteIsMarkedPartialAndReported() throws {
        try XCTSkipIf(getuid() == 0, "a read-only directory does not stop root")
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeJSON(
            GoldenFleetWorkspace.securitySummaryPayload(
                total: 10, filevault: 10, sip: 10, firewall: 10, gatekeeper: 10),
            to: dataDir.appendingPathComponent("security", isDirectory: true)
                .appendingPathComponent("security_\(GoldenFleetClock.stamp(anchor)).json"))

        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        // Readable and traversable but not writable, so the atomic write's temp
        // file cannot be created — the shape of a locked-down or full volume.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: summariesDir.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: summariesDir.path)
        }

        let collector = LogTextCollector()
        let outcome = ReportEngine(config: ReportConfig(), dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summariesDir, day: anchor, onLine: collector.append)

        XCTAssertEqual(outcome, .writeFailed)
        XCTAssertNil(outcome.partialReason,
                     "the writer already emitted the marker — the caller must not double-report")
        let marker = collector.texts.filter {
            $0.hasPrefix(ReportEngine.summaryNotWrittenMarker)
        }
        XCTAssertEqual(marker.count, 1, "got: \(collector.texts)")
        XCTAssertTrue(
            RunHistoryService.isPartialRun(
                logTailText: try XCTUnwrap(marker.first)
            ),
            "a run that lost its summary must not read as a clean success"
        )
    }

    /// A collect that starts on one day and ends on the next dates its summary by the start,
    /// the day its once-a-day guard checked.
    func testSummaryIsDatedByTheDayPassedIn() throws {
        let dataDir = root.appendingPathComponent("data3", isDirectory: true)
        let summariesDir = root.appendingPathComponent("summaries3", isDirectory: true)
        try GoldenFleetWorkspace.writeJSON(
            GoldenFleetWorkspace.securitySummaryPayload(
                total: 10, filevault: 10, sip: 10, firewall: 10, gatekeeper: 10),
            to: dataDir.appendingPathComponent("security", isDirectory: true)
                .appendingPathComponent(
                    "security_\(GoldenFleetClock.stamp(GoldenFleetClock.anchorNoon())).json"))
        let started = Date(timeIntervalSinceNow: -2 * 86_400)

        let outcome = ReportEngine(config: ReportConfig(), dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summariesDir, day: started)

        XCTAssertEqual(outcome, .wrote)
        let day = SummaryJSONParser.dateFormatter.string(from: started)
        let names = try FileManager.default.contentsOfDirectory(atPath: summariesDir.path)
        XCTAssertEqual(names, ["summary_\(day).json"])
    }

    /// The success path still reports true, or the gate above would suppress
    /// "Trends updated" on every healthy run instead.
    func testSuccessfulSummaryWriteIsReported() throws {
        let dataDir = root.appendingPathComponent("data2", isDirectory: true)
        let summariesDir = root.appendingPathComponent("summaries2", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeJSON(
            GoldenFleetWorkspace.securitySummaryPayload(
                total: 10, filevault: 10, sip: 10, firewall: 10, gatekeeper: 10),
            to: dataDir.appendingPathComponent("security", isDirectory: true)
                .appendingPathComponent("security_\(GoldenFleetClock.stamp(anchor)).json"))

        let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        let first = engine.emitSummaryJSON(summariesDir: summariesDir, day: anchor)
        XCTAssertEqual(first, .wrote)
        XCTAssertNil(first.partialReason)
        // Second call the same day keeps the first run's file — today's point is
        // still on disk, which is the question the outcome answers.
        let second = engine.emitSummaryJSON(summariesDir: summariesDir, day: anchor)
        XCTAssertEqual(second, .keptExisting)
        XCTAssertNil(second.partialReason, "a kept summary is not a partial run")
    }

    /// The reachable hole the first pass left open: an all-exit-2 collect (a
    /// pre-1.23 binary against a newer command matrix) is deliberately NOT
    /// `isCollectDead`, so it runs to completion, writes nothing, and used to
    /// report `[ok] scheduled snapshot complete — Trends updated`.
    func testAllUsageErrorCollectSaysTheSummaryWasNotWritten() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let stub = try makeStub(exitCode: 2, stdout: "")
        let collector = LogTextCollector()

        // Must NOT throw: exit 2 says nothing about server reachability, which
        // is exactly why this run reaches the summary step at all.
        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile,
            workspacePaths: WorkspacePaths.self,
            tiers: [.scan],
            force: true,
            locateJamfCLI: { stub },
            onLine: collector.append
        )

        let marker = collector.texts.filter {
            $0.hasPrefix(ReportEngine.summaryNotWrittenMarker)
        }
        XCTAssertEqual(marker.count, 1, "got: \(collector.texts)")
        XCTAssertTrue(try XCTUnwrap(marker.first).contains("no source landed"),
                      "got: \(marker)")

        let summaries = try WorkspacePaths.summariesDir(for: profile)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: summaries.path)) ?? []
        XCTAssertTrue(written.isEmpty,
                      "nothing was collected, so nothing may be summarized: \(written)")

        let watcher = CollectHonestyWatcher()
        collector.texts.forEach(watcher.observe)
        XCTAssertFalse(watcher.producedFreshSnapshot,
                       "the scheduled caller must not claim Trends updated for this run")
    }

    /// The seam `collect(now:)` adds, through the whole collect and a stub jamf-cli that answers
    /// the security report: a run started 30 s before local midnight dates its summary by that
    /// start, whatever the wall clock says when the summary is written.
    func testCollectDatesItsSummaryByTheStartTimeItIsGiven() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let report = binDir.appendingPathComponent("security.json")
        try JSONSerialization.data(withJSONObject: GoldenFleetWorkspace.securitySummaryPayload(
            total: 10, filevault: 10, sip: 10, firewall: 10, gatekeeper: 10)).write(to: report)
        let stub = binDir.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        case "$*" in
          *"config list"*) printf '%s' '[{"name":"\(profile)"}]' ;;
          *--version*) echo "jamf-cli version 1.31.1" ;;
          *"report security"*) cat "\(report.path)" ;;
          *) printf '[]' ;;
        esac
        exit 0
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let lateEvening = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2026, month: 6, day: 15, hour: 23, minute: 59, second: 30)))
        let collector = LogTextCollector()

        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self, tiers: [.refresh],
            force: true, locateJamfCLI: { stub }, now: lateEvening, onLine: collector.append)

        let summaries = try WorkspacePaths.summariesDir(for: profile)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: summaries.path),
                       ["summary_2026-06-15.json"], "\(collector.texts)")
    }

    /// A snapshot from yesterday sits on disk and every attempted source fails: writing a
    /// summary would chart yesterday's numbers as today's trend point.
    func testNothingLandedDoesNotStampCachedDataAsToday() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let secDir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)
        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = stampFormatter.string(from: Date().calendarDays(ago: 1))
        let payload: [[String: Any]] = [["section": "summary", "data": [
            "total_devices": 250, "filevault_encrypted": 240, "gatekeeper_enabled": 250,
            "sip_enabled": 249, "firewall_enabled": 245,
        ]]]
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: secDir.appendingPathComponent("security_\(stamp).json"))
        let stub = try makeStub(exitCode: 2, stdout: "")
        let collector = LogTextCollector()

        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self, tiers: [.scan],
            force: true, locateJamfCLI: { stub }, onLine: collector.append
        )

        XCTAssertTrue(collector.texts.contains {
            $0.hasPrefix(ReportEngine.summaryNotWrittenMarker) && $0.contains("no source landed")
        }, "got: \(collector.texts)")
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: summaries.path)) ?? []
        XCTAssertTrue(written.isEmpty, "a cache-only summary must not be written: \(written)")
    }

    /// Same run with a cached `computers` snapshot: the device scan then lands an EMPTY
    /// ddm-device-status for a fleet with no DDM-enabled Mac. That comes from cached
    /// inventory, not from a source landing, so it must not let the summary be written.
    func testEmptyDeviceScanSnapshotDoesNotCountAsASourceLanding() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        let dataDir = try WorkspacePaths.dataDir(for: profile)
        let secDir = dataDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)
        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = stampFormatter.string(from: Date().calendarDays(ago: 1))
        let payload: [[String: Any]] = [["section": "summary", "data": [
            "total_devices": 250, "filevault_encrypted": 240, "gatekeeper_enabled": 250,
            "sip_enabled": 249, "firewall_enabled": 245,
        ]]]
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: secDir.appendingPathComponent("security_\(stamp).json"))
        let computersDir = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(
            at: computersDir, withIntermediateDirectories: true)
        let computers = #"[{"id":"1","general":{"name":"Mac-1","managementId":"m1","#
            + #""declarativeDeviceManagementEnabled":false}}]"#
        try Data(computers.utf8)
            .write(to: computersDir.appendingPathComponent("computers_\(stamp).json"))
        let stub = try makeStub(exitCode: 2, stdout: "")
        let collector = LogTextCollector()

        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self, tiers: [.scan],
            force: true, locateJamfCLI: { stub }, onLine: collector.append
        )

        XCTAssertTrue(collector.texts.contains { $0 == "[ok] ddm-device-status: 0 device(s)" },
                      "the scan must have landed its empty snapshot; got: \(collector.texts)")
        XCTAssertTrue(collector.texts.contains {
            $0.hasPrefix(ReportEngine.summaryNotWrittenMarker) && $0.contains("no source landed")
        }, "got: \(collector.texts)")
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: summaries.path)) ?? []
        XCTAssertTrue(written.isEmpty, "a cache-only summary must not be written: \(written)")
    }

    /// A workspace with no config.yaml skips the emit entirely — also a run that
    /// did not advance Trends, and also silent before this.
    func testCollectWithoutConfigSaysTheSummaryWasNotWritten() async throws {
        let stub = try makeStub(exitCode: 2, stdout: "")
        let collector = LogTextCollector()

        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile,
            workspacePaths: WorkspacePaths.self,
            tiers: [.scan],
            force: true,
            locateJamfCLI: { stub },
            onLine: collector.append
        )

        XCTAssertTrue(
            collector.texts.contains {
                $0.hasPrefix(ReportEngine.summaryNotWrittenMarker) && $0.contains("config.yaml")
            },
            "got: \(collector.texts)"
        )
    }

    /// A scheduled run that collected and generated does not evaluate metric alerts on a summary
    /// it did not write: a stand-down and a failed write both leave an earlier run's file as the
    /// day's, and the alert would read it as this run's measure. The run's digest is another gate.
    func testAScheduledFullRunHoldsAlertsAfterEitherMarker() {
        for marker in [ReportEngine.standDownLine(reason: "[info] peer collected recently"),
                       "\(ReportEngine.summaryNotWrittenMarker) permission denied"] {
            let honesty = CollectHonestyWatcher()
            honesty.observe("[info] collecting security")
            honesty.observe(marker)
            XCTAssertFalse(
                ScheduledRunSignals.evaluatesAlertsAfterRun(mode: .jamfCLIFull, honesty: honesty),
                "no alerts after: \(marker)")
        }
        let healthy = CollectHonestyWatcher()
        healthy.observe("[info] collecting security")
        XCTAssertTrue(
            ScheduledRunSignals.evaluatesAlertsAfterRun(mode: .jamfCLIFull, honesty: healthy))
        XCTAssertFalse(
            ScheduledRunSignals.evaluatesAlertsAfterRun(mode: .jamfCLIOnly, honesty: healthy),
            "jamf-cli-only generates from cache: its summary is not just produced")
    }

    /// A write that fails after this run wrote the summary (the early one, the collect's,
    /// generate's rebuild) leaves this run's own file on disk, so its alerts run; an overlay
    /// rewrite after a failed write is in `AlertsEveryRunTests`.
    /// A stand-down after a write is still a run with nothing new to alert on.
    func testAScheduledFullRunKeepsAlertsWhenAWriteFailsAfterItsOwn() {
        for written in [ReportEngine.earlySummaryWrittenLine,
                        "\(ReportEngine.summaryWrittenMarker)summary_2026-12-22.json — trend chart"] {
            let failedLater = CollectHonestyWatcher()
            failedLater.observe(written)
            failedLater.observe("\(ReportEngine.summaryNotWrittenMarker) disk full")
            XCTAssertTrue(
                ScheduledRunSignals.evaluatesAlertsAfterRun(
                    mode: .jamfCLIFull, honesty: failedLater),
                "this run wrote the file the alerts read: \(written)")
            let failedFirst = CollectHonestyWatcher()
            failedFirst.observe("\(ReportEngine.summaryNotWrittenMarker) disk full")
            failedFirst.observe(written)
            XCTAssertTrue(
                ScheduledRunSignals.evaluatesAlertsAfterRun(
                    mode: .jamfCLIFull, honesty: failedFirst),
                "a later write that landed makes the file this run's: \(written)")
            let stood = CollectHonestyWatcher()
            stood.observe(written)
            stood.observe(ReportEngine.standDownLine(reason: "[info] peer collected recently"))
            XCTAssertFalse(
                ScheduledRunSignals.evaluatesAlertsAfterRun(mode: .jamfCLIFull, honesty: stood))
        }
    }

    /// The three places that start a metric alert evaluation are the three this class knows:
    /// the scheduled snapshot-only run, the scheduled full run and the included CLI's collect,
    /// and all three ask the function above. A fourth, or the snapshot-only run's gate put back
    /// to the success card's, fails here; each hold says so in the run log through
    /// `alertsHeldLine`.
    func testEveryAlertEvaluationSiteIsGatedAndSaysWhenItHolds() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let headless = try String(
            contentsOf: sources.appendingPathComponent("App/HeadlessRun.swift"), encoding: .utf8)
        let signals = try String(
            contentsOf: sources.appendingPathComponent("Services/ScheduledRunSignals.swift"),
            encoding: .utf8)
        let evaluation = #"ScheduledRunSignals\.notifyMetricAlerts\("#
        XCTAssertEqual(try RunActivityCallerScanTests.calls(evaluation, in: headless), 2)
        XCTAssertEqual(try RunActivityCallerScanTests.calls(evaluation, in: signals), 1)
        XCTAssertEqual(
            try RunActivityCallerScanTests.calls(
                #"if ScheduledRunSignals\.evaluatesAlertsAfterRun\(mode: mode, honesty: honesty\) "#
                    + #"\{\s+await ScheduledRunSignals\.notifyMetricAlerts\("#, in: headless), 2,
            "the snapshot-only run and the full run ask the function before they evaluate")
        XCTAssertEqual(
            try RunActivityCallerScanTests.calls(
                #"if honesty\.producedFreshSnapshot \{\s+if postsCard"#, in: headless), 0,
            "the success card's gate does not hold the alert rules back")
        // A sibling, not a block inside the card's: same indentation as the card's `if`.
        XCTAssertEqual(
            try RunActivityCallerScanTests.calls(
                #"(?m)^( +)if outcome != \.failed, postsCard, honesty\.producedFreshSnapshot "#
                    + #"\|\| left > 0 \{\n(?:\1 .*\n)+?\1\}\n"#
                    + #"\1if ScheduledRunSignals\.evaluatesAlertsAfterRun\("#, in: headless), 1,
            "the snapshot-only run's alert gate is a sibling of the card's")
        XCTAssertEqual(
            try RunActivityCallerScanTests.calls(
                #"ScheduledRunSignals\.evaluatesAlertsAfterRun\("#, in: signals), 1,
            "the CLI collect asks it too")
        let held = #"alertsHeldLine\(config:"#
        XCTAssertEqual(try RunActivityCallerScanTests.calls(held, in: headless), 2)
        XCTAssertEqual(
            try RunActivityCallerScanTests.calls(held, in: signals), 2,
            "the definition and the CLI collect's hold")
    }

    /// The scheduled run has no seam to run, so its two success cards are read from its source.
    func testBothScheduledSuccessCardsSayWhetherTheRunWasPartial() throws {
        let headless = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/HeadlessRun.swift"),
            encoding: .utf8)
        XCTAssertEqual(
            try RunActivityCallerScanTests.calls(
                #"notifyScheduledRun\([^)]*partial: outcome == \.partial"#, in: headless), 2)
    }

    // MARK: - I1: the included CLI answers to the same gate

    /// `wiki/07-Command-Line` presents `jamf-reports collect` as a supported way
    /// to schedule a run, so a cron-driven collect that stood down — or lost the
    /// day's summary — must not post the success digest or evaluate alerts
    /// either. Exercised through the wiring itself (`teeing` feeds the watcher,
    /// `announcesSuccess` is the gate), so no subprocess and no webhook.
    func testCLICollectRefusesToAnnounceSuccessAfterEitherMarker() {
        for marker in [ReportEngine.standDownLine(reason: "[info] peer collected recently"),
                       "\(ReportEngine.summaryNotWrittenMarker) permission denied"] {
            let signals = makeCLISignals(.collect)
            let tee = signals.teeing { _ in }
            tee(.init(timestamp: Date(), level: .info, text: "[info] collecting security"))
            tee(.init(timestamp: Date(), level: .warn, text: marker))
            XCTAssertFalse(signals.announcesSuccess,
                           "the CLI must not announce success after: \(marker)")
        }
    }

    /// The gate must stay open for a healthy CLI collect, or it suppresses every
    /// digest instead of the dishonest ones.
    func testCLICollectStillAnnouncesSuccessOnAHealthyRun() {
        let signals = makeCLISignals(.collect)
        let tee = signals.teeing { _ in }
        for text in ["[info] collecting security for prod", "[ok] security: 1024 bytes"] {
            tee(.init(timestamp: Date(), level: .info, text: text))
        }
        XCTAssertTrue(signals.announcesSuccess)
    }

    /// `ReportEngine.generate` emits the summary marker too — it writes the
    /// day's summary after the workbook. The workbook is still real, and the
    /// scheduled twin posts its card regardless (`HeadlessRun.swift`), so the CLI
    /// must not suppress a generate digest over a summary write it never
    /// promised. Gating `generate` on `producedFreshSnapshot` is the mistake
    /// this pins against.
    func testCLIGenerateStillAnnouncesSuccessWhenOnlyTheSummaryWriteFailed() {
        let signals = makeCLISignals(.generate)
        let tee = signals.teeing { _ in }
        tee(.init(timestamp: Date(), level: .info, text: "[info] writing sheets"))
        tee(.init(timestamp: Date(), level: .warn,
                  text: "\(ReportEngine.summaryNotWrittenMarker) permission denied"))
        XCTAssertTrue(signals.announcesSuccess,
                      "the workbook rendered — its digest names an artifact that exists")
    }

    /// The kind mapping itself, both markers by both kinds, so a future edit
    /// cannot collapse the two rules back into one.
    func testAnnounceGateDiffersByKindOnlyForTheSummaryMarker() {
        for kind in [CLIRunSignals.Kind.collect, .generate] {
            let stoodDown = CollectHonestyWatcher()
            stoodDown.observe(ReportEngine.standDownLine(reason: "[info] peer is working"))
            XCTAssertFalse(CLIRunSignals.announcesSuccess(for: kind, honesty: stoodDown),
                           "a run that stood down produced nothing, whatever its kind")

            let lostSummary = CollectHonestyWatcher()
            lostSummary.observe("\(ReportEngine.summaryNotWrittenMarker) disk full")
            XCTAssertEqual(
                CLIRunSignals.announcesSuccess(for: kind, honesty: lostSummary),
                kind == .generate,
                "only a generate has a product that survives a lost summary"
            )
        }
    }

    /// No workspace, config or recorder: this pins the decision, not the I/O.
    private func makeCLISignals(_ kind: CLIRunSignals.Kind) -> CLIRunSignals {
        CLIRunSignals(
            profile: profile, workspace: nil, config: nil,
            mode: CLIRunSignals.mode(for: kind), kind: kind,
            recorder: nil, honesty: CollectHonestyWatcher()
        )
    }

    // MARK: - Helpers

    /// Another Mac's activity record in the shared workspace.
    private func writePeerCollect(at date: Date) throws {
        let ws = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let dir = ws.appendingPathComponent("automation", isDirectory: true)
            .appendingPathComponent("hosts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        let json = """
        {"host": {"id": "PEER-0000-0000-0000", "name": "peer-mac"},
         "lastCollectAt": "\(iso.string(from: date))",
         "appVersion": "2.7.0"}
        """
        try json.write(to: dir.appendingPathComponent("peer.json"),
                       atomically: true, encoding: .utf8)
    }

    // MARK: - Platform-only kinds

    /// The counterpart to the oauth2 skip: when the auth method cannot be
    /// resolved — no jamf-cli config to read, as here — nothing may be
    /// skipped. Getting this backwards would silently stop collecting four
    /// kinds on a platform profile whose probe merely failed, so this pins
    /// that the Platform-only kinds are still attempted and still recorded.
    func testUnknownAuthMethodSkipsNothing() async throws {
        try writeConfig("jamf_cli:\n  profile: \"\(profile)\"\n")
        ProfileAuthMethod.invalidateCache()
        // Exit 4 (not found) rather than a launch failure: it is not in
        // `retryableExitCodes`, so the whole inventory tier runs without the
        // 3s retry sleep a launch failure incurs per kind.
        let stub = try makeStub(exitCode: 4)
        let collector = LogTextCollector()

        _ = try? await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile,
            workspacePaths: WorkspacePaths.self,
            tiers: [.inventory],
            force: true,
            locateJamfCLI: { stub },
            onLine: collector.append
        )

        XCTAssertFalse(
            collector.texts.contains { $0.contains("requires a Platform API profile") },
            "an unresolved auth method must not skip anything"
        )
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        // audit-platform follows the route instead: the workspace's own profile runs it in `audit`.
        for kind in ReportEngine.platformOnlyKinds.subtracting([ReportEngine.platformAuditKind]) {
            XCTAssertEqual(
                store.failures(report: kind)?.count, 1,
                "\(kind) must still be attempted when the auth method is unknown"
            )
        }
    }
}

/// Thread-safe collector for streamed log-line text — `onLine` is `@Sendable`,
/// so a plainly captured `var` is not.
private final class LogTextCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    /// Usable directly as an `onLine` handler.
    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in
            self.lock.lock(); defer { self.lock.unlock() }
            self.lines.append(line.text)
        }
    }

    var texts: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }
}
