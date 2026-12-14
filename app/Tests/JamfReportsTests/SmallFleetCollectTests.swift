import XCTest
@testable import JamfReports

/// The large-fleet changes (scan passes, slow sources last, early summary, run stops, add-on
/// cadence) seen from a SMALL fleet: 0 to 250 Macs must behave as they did before the passes.
/// The stub is not named `jamf-cli` (codesign gate) and answers every device call from files.
final class SmallFleetCollectTests: XCTestCase {

    private var root: URL!
    private var workspacesRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Small-\(UUID().uuidString)", isDirectory: true)
        workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    private let cleanHistory = #"{"commands":{"completed":"","failed":"","pending":""}}"#
    private let ddmPayload =
        #"{"statusItems":[{"key":"device.operating-system.version","value":"27.0","#
        + #""lastUpdateTime":"2026-09-04T07:00:00.000"}]}"#

    enum Sites { case one, none, perMac }

    /// A workspace named `profile` with a `computers` snapshot of `count` Macs (every other
    /// one DDM-enabled) and a stub that answers each Mac; ids in `failing` exit 1.
    private func workspace(
        _ profile: String, count: Int, sites: Sites = .none, failing: Set<String> = []
    ) throws -> URL {
        let ws = workspacesRoot.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: \"\(profile)\"\n".write(
            to: ws.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let rows = (0..<count).map { i -> String in
            let site: String
            switch sites {
            case .one: site = #","site":{"id":"7"}"#
            case .none: site = #","site":{"id":"-1"}"#
            case .perMac: site = #","site":{"id":"\#(i + 1)"}"#
            }
            return #"{"id":"\#(i + 1)","general":{"name":"M\#(i + 1)","managementId":"m\#(i + 1)","#
                + #""declarativeDeviceManagementEnabled":\#(i % 2 == 0)\#(site)}}"#
        }
        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try ("[" + rows.joined(separator: ",") + "]").write(
            to: dir.appendingPathComponent("computers_20260904T120000.json"),
            atomically: true, encoding: .utf8)

        let answers = ws.appendingPathComponent("answers", isDirectory: true)
        try FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
        for id in failing {
            try "1".write(to: answers.appendingPathComponent("fail-\(id)"),
                          atomically: true, encoding: .utf8)
        }
        let stub = ws.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        A="\(answers.path)"
        case "$*" in
          *" classic-computer-history get "*)
            id=$(echo "$*" | sed -E 's/.*classic-computer-history get ([^ ]+).*/\\1/')
            [ -f "$A/fail-$id" ] && exit 1
            printf '%s' '\(cleanHistory)'; exit 0 ;;
          *" status-items "*) printf '%s' '\(ddmPayload)'; exit 0 ;;
          *) printf '[]'; exit 0 ;;
        esac
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return stub
    }

    /// An unforced scan-tier collect, as the background item runs it.
    private func scan(_ profile: String, stub: URL, force: Bool = false) async throws -> [String] {
        let lines = Lines()
        try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile),
            profile: profile, workspacePaths: WorkspacePaths.self,
            tiers: [.scan], force: force, authConfirmationProbe: { _, _ in true },
            locateJamfCLI: { stub }, now: .testNoon, onLine: lines.add)
        return lines.all
    }

    private func rows(_ profile: String, _ kind: String) throws -> Int? {
        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent(kind, isDirectory: true)
        guard let url = FileManager.newestJSONFile(in: dir) else { return nil }
        return try JSONDecoder().decode([MDMCommandHealthRecord].self, from: Data(contentsOf: url))
            .count
    }

    // MARK: - 1. Scan: one pass, as before

    func testSmallFleetsFinishTheScanInOnePassForEverySiteLayout() async throws {
        for count in [1, 2, 5, 25, 250] {
            for sites in [Sites.one, .none, .perMac] {
                let profile = "small-\(count)-\(sites)"
                let stub = try workspace(profile, count: count, sites: sites)
                let lines = try await scan(profile, stub: stub)
                let tag = "\(count) Macs, \(sites) sites"
                XCTAssertFalse(lines.contains { $0.contains("left for the next pass") },
                               "\(tag): \(lines)")
                XCTAssertTrue(lines.contains("[ok] mdm-command-health: \(count) device(s)"),
                              "\(tag): \(lines)")
                let ddm = "[ok] ddm-device-status: \((count + 1) / 2) device(s)"
                XCTAssertTrue(lines.contains(ddm), "\(tag): \(lines)")
                XCTAssertFalse(lines.contains {
                    $0.hasPrefix("[partial] mdm-command-health")
                        || $0.hasPrefix("[partial] ddm-device-status")
                }, "\(tag): \(lines)")
                XCTAssertEqual(try rows(profile, "mdm-command-health"), count, tag)
                let stateDir = try WorkspacePaths.stateDir(for: profile)
                let state = StateFileStore(directory: stateDir)
                XCTAssertNotNil(state.lastRun(report: "mdm-command-health"), tag)
                XCTAssertNotNil(state.lastRun(report: "ddm-device-status"), tag)
                XCTAssertNil(state.deviceScanRound(), "\(tag): no round left open")
                XCTAssertFalse(DeviceScanPasses.scanInProgress(state, now: .testNoon), tag)
                XCTAssertNil(DeviceScanPasses.roundProgress(
                    dataDir: try WorkspacePaths.dataDir(for: profile), stateDir: stateDir), tag)
            }
        }
    }

    func testAnEmptyComputersSnapshotSkipsTheScanAsBefore() async throws {
        let stub = try workspace("small-0", count: 0)
        let lines = try await scan("small-0", stub: stub)
        XCTAssertTrue(lines.contains("[skip] device scan: no computers snapshot"), "\(lines)")
        let state = StateFileStore(directory: try WorkspacePaths.stateDir(for: "small-0"))
        XCTAssertNil(state.deviceScanRound())
        XCTAssertNil(state.failures(report: "mdm-command-health"))
    }

    // MARK: - 1b. The 25% rule on a small fleet (unchanged from origin/dev/2-12-0)

    /// One or two Macs that do not answer on a tiny fleet. The rule is
    /// `exceedsFailureBudget` (`failed * 4 > total`), the same on the base branch; a fleet
    /// that fits in one pass judges the round over that one pass, so the verdict is the same
    /// as before passes. A failed kind writes nothing and holds the scan for its weekly
    /// cadence, as before.
    func testOneOrTwoSilentMacsOnATinyFleetFollowTheUnchangedQuarterRule() async throws {
        let cases: [(failing: Set<String>, total: Int, fails: Bool)] = [
            (["1"], 2, true), (["1"], 3, true), (["1"], 4, false), (["1", "2"], 5, true),
        ]
        for c in cases {
            let profile = "quarter-\(c.failing.count)-of-\(c.total)"
            let stub = try workspace(profile, count: c.total, failing: c.failing)
            let lines = try await scan(profile, stub: stub)
            let state = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
            let tag = "\(c.failing.count) of \(c.total)"
            XCTAssertEqual(
                DeviceScanBuilders.exceedsFailureBudget(failed: c.failing.count, total: c.total),
                c.fails, tag)
            XCTAssertNil(state.deviceScanRound(), tag)
            if c.fails {
                XCTAssertTrue(lines.contains {
                    $0.hasPrefix("[partial] mdm-command-health: \(c.failing.count) of \(c.total) "
                        + "devices failed")
                }, "\(tag): \(lines)")
                XCTAssertNil(state.lastRun(report: "mdm-command-health"), tag)
                XCTAssertNil(try rows(profile, "mdm-command-health"), "\(tag): nothing written")
                // Held: the next day's unforced run does not scan; a week on, it does.
                let held = ReportEngine.planDeviceScan(
                    tiers: [.scan], skipExpensive: false, force: false, stateStore: state,
                    now: Date.testNoon.addingTimeInterval(86_400))
                XCTAssertNotEqual(held, .due, tag)
                let later = ReportEngine.planDeviceScan(
                    tiers: [.scan], skipExpensive: false, force: false, stateStore: state,
                    now: Date.testNoon.addingTimeInterval(8 * 86_400))
                XCTAssertEqual(later, .due, tag)
            } else {
                XCTAssertNotNil(state.lastRun(report: "mdm-command-health"), tag)
                XCTAssertEqual(try rows(profile, "mdm-command-health"), c.total - 1, tag)
            }
            // The DDM kind is unaffected by history failures.
            XCTAssertNotNil(state.lastRun(report: "ddm-device-status"), tag)
        }
    }

    // MARK: - 2. Collect planning

    func testWithNoSlowSourceThePlanKeepsTheMatrixOrder() {
        let matrix = ReportEngine.collectCommandMatrix(profile: "p", staleDays: 30)
        let plan = matrix.map { ReportEngine.PlannedKind(args: $0.args, kind: $0.kind, skip: nil) }
        XCTAssertEqual(ReportEngine.slowLast(plan, lastDuration: { _ in nil }).map(\.kind),
                       matrix.map(\.kind))
        // Every source fast (a small fleet), none over the 120 s threshold.
        XCTAssertEqual(ReportEngine.slowLast(plan, lastDuration: { _ in 120 }).map(\.kind),
                       matrix.map(\.kind))
        XCTAssertNil(ReportEngine.slowLastLine(plan, lastDuration: { _ in 30 }))
    }

    /// Stub for the refresh tier: every source returns `[]`, `pro report security` a 3-Mac
    /// summary, `computers` a 3-Mac list, so today's summary can be built.
    private func refreshStub(_ profile: String) throws -> URL {
        let ws = workspacesRoot.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: \"\(profile)\"\n".write(
            to: ws.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let stub = ws.appendingPathComponent("stub-cli")
        try """
        #!/bin/sh
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        case "$*" in
          *"report security"*)
            printf '%s' '[{"section":"summary","data":{"total_devices":3,"filevault_encrypted":3,\
        "gatekeeper_enabled":3,"sip_enabled":3,"firewall_enabled":3}}]'
            exit 0 ;;
        esac
        printf '[]'
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return stub
    }

    func testNoEarlySummaryWhenNothingIsSlowAndNoScanIsDue() async throws {
        let stub = try refreshStub("early")
        let lines = Lines()
        _ = try? await ReportEngine.collect(
            workspace: WorkspaceID(validating: "early"),
            profile: "early", workspacePaths: WorkspacePaths.self, tiers: [.refresh],
            force: true, authConfirmationProbe: { _, _ in true },
            locateJamfCLI: { stub }, refreshSOFA: { _ in (.empty, []) }, onLine: lines.add)
        XCTAssertFalse(lines.all.contains("[info] summary written before the slow sources"),
                       "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.hasPrefix("[plan] running last") })
    }

    /// A scheduled run stopped for a manual refresh before its first source, on a workspace
    /// that collected earlier today: it says so, names what is left, records no failure, keeps
    /// today's summary and is not Partial. (With no snapshots at all the run logs
    /// `[partial] summary not written`, which is true: Trends did not advance.)
    func testAStopAtTheVeryFirstSourceIsNotPartial() async throws {
        let stub = try refreshStub("firststop")
        _ = try? await ReportEngine.collect(
            workspace: WorkspaceID(validating: "firststop"),
            profile: "firststop", workspacePaths: WorkspacePaths.self, tiers: [.refresh],
            force: true, authConfirmationProbe: { _, _ in true },
            locateJamfCLI: { stub }, refreshSOFA: { _ in (.empty, []) }, onLine: { _ in })
        let summaries = try WorkspacePaths.summariesDir(for: "firststop")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: summaries.path).isEmpty)
        let lines = Lines()
        let watcher = CollectHonestyWatcher()
        _ = try? await ReportEngine.$runStop.withValue({
            .manualRefresh(sameWorkspaceFull: true)
        }) {
            try await ReportEngine.collect(
                workspace: WorkspaceID(validating: "firststop"),
                profile: "firststop", workspacePaths: WorkspacePaths.self, tiers: [.refresh],
                force: true, authConfirmationProbe: { _, _ in true },
                locateJamfCLI: { stub }, refreshSOFA: { _ in (.empty, []) },
                onLine: { lines.add($0); watcher.observe($0.text) })
        }
        XCTAssertEqual(lines.all.filter { $0.hasPrefix(ReportEngine.stoppedEarlyMarker) }.count, 1,
                       "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.hasPrefix("[info] collecting ") }, "\(lines.all)")
        XCTAssertFalse(
            watcher.incomplete, "a run that was only stopped is not Partial: \(lines.all)")
        XCTAssertTrue(watcher.retryCouldHelp(profile: "firststop"))
        let state = StateFileStore(directory: try WorkspacePaths.stateDir(for: "firststop"))
        for kind in ReportEngine.collectCommandMatrix(profile: "firststop", staleDays: 30)
            .map(\.kind) {
            XCTAssertNil(state.failures(report: kind), kind)
        }
    }

    // MARK: - 3. Add-on products

    /// The same day's rebuild of the summary from a run that skipped Protect (not due inside
    /// 12 hours) keeps the Protect figures the first run recorded.
    func testASameDayRebuildKeepsTheProtectFigures() {
        let first = DailySummary(
            date: "2026-06-15", totalDevices: 4, fileVaultPct: 100, compliancePct: nil,
            staleCount: 0, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", protectComputerCount: 4, protectOpenAlerts: 1,
            protectAlertCounts: ["high": 1])
        let rebuilt = DailySummary(
            date: "2026-06-15", totalDevices: 4, fileVaultPct: 75, compliancePct: nil,
            staleCount: 1, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        let merged = rebuilt.filling(from: first)
        XCTAssertEqual(merged.protectComputerCount, 4)
        XCTAssertEqual(merged.protectOpenAlerts, 1)
        XCTAssertEqual(merged.protectAlertCounts, ["high": 1])
        XCTAssertEqual(merged.fileVaultPct, 75, "the new run's own figures win")
    }

    // MARK: - A cold workspace stopped at its first source

    /// On a workspace with no snapshots yet, a scheduled run stopped for a manual refresh before
    /// its first source is not Partial: a stop is never Partial, even with no summary to write.
    func testAStopAtTheFirstSourceOnAColdWorkspaceIsNotPartial() async throws {
        let stub = try refreshStub("coldstop")
        let lines = Lines()
        let watcher = CollectHonestyWatcher()
        _ = try? await ReportEngine.$runStop.withValue({
            .manualRefresh(sameWorkspaceFull: true)
        }) {
            try await ReportEngine.collect(
                workspace: WorkspaceID(validating: "coldstop"),
                profile: "coldstop", workspacePaths: WorkspacePaths.self, tiers: [.refresh],
                force: true, authConfirmationProbe: { _, _ in true },
                locateJamfCLI: { stub }, refreshSOFA: { _ in (.empty, []) },
                onLine: { lines.add($0); watcher.observe($0.text) })
        }
        XCTAssertTrue(lines.all.contains { $0.hasPrefix(ReportEngine.stoppedEarlyMarker) })
        XCTAssertFalse(
            watcher.incomplete, "a run that was only stopped is not Partial: \(lines.all)")
    }

    // MARK: - 3b. Add-on products, unforced, same day

    /// The second unforced Protect collect of a local day, inside 12 hours, runs no Protect
    /// command and logs nothing Partial; the first collects every Protect source.
    func testAnUnforcedProtectCollectRunsOnceADay() async throws {
        let profile = "protect-small"
        let ws = workspacesRoot.appendingPathComponent(profile, isDirectory: true)
        let data = ws.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let calls = ws.appendingPathComponent("calls")
        let stub = ws.appendingPathComponent("stub-cli")
        // The version probe answers a version every gated Protect source accepts and is not
        // counted as a collect call.
        try """
        #!/bin/sh
        [ "$1" = "--version" ] && { echo "jamf-cli version 1.38.0"; exit 0; }
        echo x >> '\(calls.path)'
        # The settings kinds are objects; a list is a wrong shape they never land with.
        case "$4" in
          data-forwarding) printf '{"forward":{"s3":{"enabled":false}}}' ;;
          data-retention) printf '{"database":{"log":{"numberOfDays":3}}}' ;;
          config-freeze) printf '{"configFreeze":false}' ;;
          *) printf '[]' ;;
        esac
        """
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        func run() async throws -> [String] {
            let lines = Lines()
            _ = try await ReportEngine.$addOnCollectForced.withValue(false) {
                try await ReportEngine.protectCollect(
                    profile: profile, dataDir: data, locateJamfCLI: { stub }, onLine: lines.add)
            }
            return lines.all
        }
        func callCount() -> Int {
            ((try? String(contentsOf: calls, encoding: .utf8)) ?? "")
                .split(separator: "\n").count
        }
        let matrix = ReportEngine.protectCommandMatrix(profile: profile)
        let first = try await run()
        XCTAssertEqual(callCount(), matrix.count, "\(first)")
        let second = try await run()
        XCTAssertEqual(callCount(), matrix.count, "no Protect call the second time: \(second)")
        XCTAssertFalse(second.contains { $0.hasPrefix("[partial]") }, "\(second)")
    }

    // MARK: - 2b. A timed-out source on a small fleet

    func testASourceThatTimedOutTwiceIsHeldOnAnUnforcedRunOnly() throws {
        let dir = root.appendingPathComponent("hold-state", isDirectory: true)
        let store = StateFileStore(directory: dir)
        let now = Date()
        for back in [7_200.0, 3_600] {
            store.record(.failed(exitCode: CLIBridge.exitCodeTimedOut),
                         report: "patch-status", at: now.addingTimeInterval(-back))
        }
        let matrix = ReportEngine.collectCommandMatrix(profile: "p", staleDays: 30)
        func plan(force: Bool) -> [ReportEngine.PlannedKind] {
            ReportEngine.planCollect(
                commands: matrix,
                inputs: ReportEngine.CollectPlanInputs(
                    tiers: [.refresh], force: force, skipExpensive: false, nonPlatformAuth: nil,
                    tenantLevel: false, collectSkip: [],
                    installedVersion: "1.29.0", now: now),
                timeoutHold: { store.timeoutHoldUntil(report: $0) },
                lastRun: { store.lastRun(report: $0) })
        }
        let held = plan(force: false)
        XCTAssertNotNil(held.first { $0.kind == "patch-status" }?.skip)
        XCTAssertNil(held.first { $0.kind == "overview" }?.skip, "other sources still run")
        XCTAssertNil(plan(force: true).first { $0.kind == "patch-status" }?.skip,
                     "Collect now still tries it")
    }
}
