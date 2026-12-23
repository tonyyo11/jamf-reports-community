import XCTest
@testable import JamfReports

/// The Platform audit checks (`audit-platform`): collected only when the Platform kinds run as
/// another profile, and read beside `audit` once, with their own drift.
final class AuditRowsTests: XCTestCase {

    private func finding(_ category: String, _ name: String) -> AuditFinding {
        AuditFinding(name: name, affected: 1, category: category, recommendation: "", severity: "WARNING")
    }

    // MARK: - Merge

    func testPlatformRowsJoinTheAuditOnce() {
        let audit: [[String: Any]] = [
            ["category": "security", "name": "No FileVault"],
            ["category": "platform", "name": "Undeployed blueprints"],
        ]
        let platform: [[String: Any]] = [
            ["category": "Platform ", "name": "undeployed blueprints"],
            ["category": "platform", "name": "Empty platform scope"],
        ]
        let merged = AuditRows.merged(audit, platform: platform)
        XCTAssertEqual(merged.map { $0["name"] as? String },
                       ["No FileVault", "Undeployed blueprints", "Empty platform scope"])
    }

    func testTypedMergeUsesTheSameKey() {
        let merged = AuditRows.merged(
            [finding("security", "No FileVault")],
            platform: [finding("security", "no filevault"), finding("platform", "Empty platform scope")])
        XCTAssertEqual(merged.map(\.name), ["No FileVault", "Empty platform scope"])
    }

    // MARK: - Drift

    /// The first Platform snapshot after pairing has nothing to compare with: none of its rows is new.
    func testTheFirstPlatformSnapshotIsNotAllNew() {
        let drift = AuditRows.drift(
            audit: [], before: [], platform: [finding("platform", "Empty platform scope")],
            platformBefore: nil)
        XCTAssertTrue(drift.new.isEmpty)
        XCTAssertTrue(drift.resolved.isEmpty)
    }

    func testPlatformDriftAgainstItsOwnPreviousSnapshot() {
        let scope = finding("platform", "Empty platform scope")
        let blueprints = finding("platform", "Undeployed blueprints")
        let monitor = finding("platform", "Compliance benchmarks in MONITOR mode")
        let drift = AuditRows.drift(
            audit: [], before: [], platform: [scope, monitor], platformBefore: [scope, blueprints])
        XCTAssertEqual(drift.new, [monitor.driftKey])
        XCTAssertEqual(drift.resolved.map(\.name), ["Undeployed blueprints"])
    }

    /// After merging a Platform API workspace, the earlier `audit` snapshots (its own) hold the
    /// Platform rows and the newer one (the Jamf Pro login's) does not. While `audit-platform`
    /// still has them, they are neither resolved nor new.
    func testMergedHistoryDoesNotResolveRowsThePlatformChecksStillHold() {
        let fileVault = finding("security", "Unencrypted devices")
        let scope = finding("platform", "Empty platform scope")
        let drift = AuditRows.drift(
            audit: [fileVault], before: [fileVault, scope], platform: [scope], platformBefore: nil)
        XCTAssertTrue(drift.resolved.isEmpty, "\(drift.resolved.map(\.name))")
        XCTAssertTrue(drift.new.isEmpty)
    }

    func testAuditDriftIsUnchanged() {
        let a = finding("security", "Unencrypted devices")
        let b = finding("hygiene", "Empty smart groups")
        let drift = AuditRows.drift(audit: [a], before: [b], platform: [], platformBefore: nil)
        XCTAssertEqual(drift.new, [a.driftKey])
        XCTAssertEqual(drift.resolved.map(\.name), ["Empty smart groups"])
        let none = AuditRows.drift(audit: [a], before: nil, platform: [], platformBefore: nil)
        XCTAssertTrue(none.new.isEmpty, "no previous audit, nothing is new")
    }

    /// A finding both kinds held earlier is resolved once.
    func testAFindingResolvedInBothKindsIsListedOnce() {
        let scope = finding("platform", "Empty platform scope")
        let drift = AuditRows.drift(
            audit: [], before: [scope], platform: [], platformBefore: [scope])
        XCTAssertEqual(drift.resolved.count, 1)
    }

    // MARK: - Not read

    /// The Platform checks run separately but their snapshot is missing or unreadable: their
    /// rows, and the Platform rows an earlier audit held, are unknown, not resolved.
    func testPlatformChecksNotReadResolveNothingOfTheirs() {
        let fileVault = finding("security", "Unencrypted devices")
        let scope = finding("platform", "Empty platform scope")
        let blueprints = finding("platform", "Undeployed blueprints")
        let drift = AuditRows.drift(
            audit: [fileVault], before: [fileVault, scope], platform: nil,
            platformBefore: [blueprints])
        XCTAssertTrue(drift.resolved.isEmpty, "\(drift.resolved.map(\.name))")
        XCTAssertTrue(drift.new.isEmpty)
    }

    func testAuditRowsStillResolveWhenThePlatformChecksWereNotRead() {
        let smart = finding("hygiene", "Empty smart groups")
        let drift = AuditRows.drift(
            audit: [], before: [smart, finding(" Platform ", "Empty platform scope")],
            platform: nil, platformBefore: nil)
        XCTAssertEqual(drift.resolved.map(\.name), ["Empty smart groups"])
    }

    // MARK: - When the kind applies

    /// Turned off on a merged workspace: the earlier audit's Platform rows are unknown, so they
    /// are not resolved, and nothing about them is said.
    func testATurnedOffSourceIsUnknownNotEmpty() {
        let kind = ReportEngine.platformAuditKind
        let route = PlatformRoute.profile("example-platform")
        XCTAssertEqual(
            AuditRows.platformSource(route: route, workspace: "example", collectSkip: [kind]),
            .turnedOff)
        XCTAssertEqual(
            AuditRows.platformSource(route: route, workspace: "example", collectSkip: []),
            .snapshot)
        XCTAssertEqual(
            AuditRows.platformSource(route: .workspaceProfile, workspace: "example", collectSkip: [kind]),
            .inAudit)
        let scope = finding("platform", "Empty platform scope")
        let off = AuditRows.platformFindings(.turnedOff) { [scope] }
        XCTAssertNil(off)
        XCTAssertEqual(AuditRows.platformFindings(.inAudit) { nil }?.count, 0)
        XCTAssertEqual(AuditRows.platformFindings(.snapshot) { [scope] }?.count, 1)
        let drift = AuditRows.drift(
            audit: [], before: [scope], platform: off, platformBefore: nil)
        XCTAssertTrue(drift.resolved.isEmpty)
    }

    /// A config.yaml that is there and does not load says nothing about where the Platform checks
    /// run: their earlier rows are unknown, as for a source turned off, not resolved.
    func testAnUnreadConfigMakesThePlatformChecksUnknown() {
        let scope = finding("platform", "Empty platform scope")
        XCTAssertEqual(
            AuditRows.platformSource(read: (nil, true), workspace: "example"), .unknown)
        XCTAssertEqual(
            AuditRows.platformSource(read: (nil, false), workspace: "example"), .inAudit)
        let now = AuditRows.platformFindings(.unknown) { [scope] }
        XCTAssertNil(now)
        let drift = AuditRows.drift(
            audit: [], before: [scope], platform: now, platformBefore: nil)
        XCTAssertTrue(drift.resolved.isEmpty)
    }

    /// A Platform profile that is named and unusable here (invalid, or changed by a peer and not
    /// confirmed) is not "no findings"; only no Platform profile at all leaves nothing to run.
    func testAnUnusablePlatformProfileMakesThePlatformChecksUnknown() {
        for reason in [PlatformUnavailable.invalidName, .held] {
            XCTAssertEqual(
                AuditRows.platformSource(
                    route: .unavailable(reason), workspace: "example", collectSkip: []),
                .unknown, reason.reason)
        }
        XCTAssertEqual(
            AuditRows.platformSource(
                route: .unavailable(.noProfile),
                workspace: "example", collectSkip: []),
            .inAudit)
    }

    func testTurningTheSourceOffLeavesThePlatformChecksOut() {
        let route = PlatformRoute.profile("example-platform")
        XCTAssertTrue(AuditRows.includesPlatform(route: route, workspace: "example", collectSkip: []))
        XCTAssertFalse(AuditRows.includesPlatform(
            route: route, workspace: "example", collectSkip: [ReportEngine.platformAuditKind]))
        XCTAssertFalse(AuditRows.includesPlatform(
            route: .workspaceProfile, workspace: "example", collectSkip: []))
    }

    func testOnlyAnotherProfileRunsThePlatformChecksSeparately() {
        XCTAssertTrue(PlatformRoute.profile("example-platform").runsSeparately(from: "example"))
        XCTAssertFalse(PlatformRoute.profile("example").runsSeparately(from: "example"))
        XCTAssertFalse(PlatformRoute.workspaceProfile.runsSeparately(from: "example"))
        XCTAssertFalse(PlatformRoute.unavailable(.noProfile).runsSeparately(from: "example"))
    }

    /// A Platform API workspace (both slots its own profile) and one with no block take no
    /// `audit-platform` rows, so a snapshot left from an earlier pairing is not shown.
    func testAWorkspaceThatRunsThePlatformChecksItselfTakesNoPlatformRows() throws {
        let own = try ConfigLoader.loadFromString(
            "profiles:\n  jamf_pro: example\n  platform: example\n")
        XCTAssertFalse(AuditRows.includesPlatform(config: own, workspace: "example"))
        XCTAssertFalse(AuditRows.includesPlatform(config: nil, workspace: "example"))
        let noSlot = try ConfigLoader.loadFromString("profiles:\n  jamf_pro: example\n")
        XCTAssertFalse(AuditRows.includesPlatform(config: noSlot, workspace: "example"))
    }

    // MARK: - Collect plan

    private func plan(platformRunsSeparately: Bool) -> ReportEngine.CollectSkipReason? {
        var inputs = ReportEngine.CollectPlanInputs(
            tiers: Set(CollectionTier.allCases), force: true, skipExpensive: false,
            nonPlatformAuth: nil, tenantLevel: false, collectSkip: [],
            installedVersion: nil, now: Date())
        inputs.platformRunsSeparately = platformRunsSeparately
        let commands = ReportEngine.collectCommandMatrix(profile: "example", staleDays: 30)
        let planned = ReportEngine.planCollect(
            commands: commands, inputs: inputs, lastRun: { _ in nil })
        return planned.first { $0.kind == ReportEngine.platformAuditKind }?.skip
    }

    func testThePlanRunsThePlatformChecksOnlyForAnotherProfile() {
        XCTAssertEqual(plan(platformRunsSeparately: false), .platformChecksInAudit)
        XCTAssertNil(plan(platformRunsSeparately: true))
    }

    func testTheCommandRunsThePlatformChecksAsThePlatformProfile() throws {
        let commands = ReportEngine.collectCommandMatrix(
            profile: "example", platformProfile: "example-platform", staleDays: 30)
        let args = try XCTUnwrap(commands.first { $0.kind == ReportEngine.platformAuditKind }?.args)
        XCTAssertEqual(Array(args.prefix(4)), ["-p", "example-platform", "pro", "audit"])
        XCTAssertTrue(args.contains("--checks"))
        XCTAssertEqual(args[(args.firstIndex(of: "--checks") ?? 0) + 1], "platform")
    }

    func testFreshnessExpectsThePlatformChecksOnlyForAnotherProfile() {
        XCTAssertFalse(WorkspaceStore.expectedKinds(skipExpensive: false, authMethod: "platform")
            .contains(ReportEngine.platformAuditKind))
        XCTAssertTrue(WorkspaceStore.expectedKinds(
            skipExpensive: false, authMethod: "platform", platformRunsSeparately: true)
            .contains(ReportEngine.platformAuditKind))
    }
}

/// The readers of `audit-platform` on a workspace whose Platform kinds run as another profile:
/// a missing snapshot is said, an empty one is the checks all passing, a turned-off source is
/// left out.
final class PlatformAuditReadTests: XCTestCase {

    nonisolated(unsafe) private var root: URL!
    private let workspace = "platformauditread"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-PlatformAuditRead-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Jamf-Reports/\(workspace)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
        try write(config: "")
        try snapshot("audit", [["category": "security", "name": "No FileVault",
                                "severity": "WARNING", "affected": 2, "recommendation": "r"]])
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var folder: URL {
        root.appendingPathComponent("Jamf-Reports/\(workspace)", isDirectory: true)
    }
    private var dataDir: URL { folder.appendingPathComponent("jamf-cli-data", isDirectory: true) }

    private func write(config extra: String) throws {
        try Data("""
            profiles:
              jamf_pro: \(workspace)
              platform: \(workspace)-platform
            \(extra)
            """.utf8).write(to: folder.appendingPathComponent("config.yaml"))
    }

    private func snapshot(_ kind: String, _ rows: [[String: Any]]) throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: dir.appendingPathComponent("\(kind)_20261201T060000.json"))
    }

    private func config() throws -> ReportConfig {
        try ConfigLoader.load(from: folder.appendingPathComponent("config.yaml"))
    }

    private func htmlInputs() throws -> HtmlReport.Inputs {
        var report = HtmlReport(config: try config(), dataDir: dataDir)
        report.workspace = WorkspaceID(workspace)
        return report.loadInputs(for: Set(SectionID.allCases))
    }

    func testADamagedPlatformAuditIsOnRecordAsNotRead() throws {
        let kind = ReportEngine.platformAuditKind
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"a":1}"#.utf8)
            .write(to: dir.appendingPathComponent("\(kind)_20261201T060000.json"))
        BoundedFile.resetSizeRefusals()
        XCTAssertTrue(try htmlInputs().platformAuditUnreadable)
        XCTAssertEqual(BoundedFile.allOtherRefusals.map(\.kind), [kind])
    }

    /// The Audit Summary tab's text and what writing it threw, if anything.
    private func auditSheetWrite() throws -> (cells: [String], error: Error?) {
        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try config(), dataDir: dataDir, workbook: workbook,
            includesPlatformAudit: AuditRows.includesPlatform(
                config: try config(), workspace: workspace))
        var thrown: Error?
        do { try dash.writeAuditSummary() } catch { thrown = error }
        let cells = (workbook.sheet(named: "Audit Summary")?.dedupedCells ?? []).compactMap {
            if case let .string(text) = $0.value { return text } else { return nil }
        }
        return (cells, thrown)
    }

    private func auditSheet() throws -> [String] {
        let written = try auditSheetWrite()
        XCTAssertNil(written.error, "the tab was written without a failure")
        return written.cells
    }

    func testThePairedWorkspaceTakesThePlatformChecks() throws {
        XCTAssertTrue(AuditRows.includesPlatform(config: try config(), workspace: workspace))
    }

    func testAMissingSnapshotIsSaidNotReadAsNoFindings() throws {
        XCTAssertTrue(try htmlInputs().platformAuditNotRead)
        XCTAssertTrue(try auditSheet().contains(AuditRows.platformNotReadNote))
    }

    func testAnEmptySnapshotIsTheChecksAllPassing() throws {
        try snapshot(ReportEngine.platformAuditKind, [])
        let inputs = try htmlInputs()
        XCTAssertFalse(inputs.platformAuditNotRead)
        XCTAssertEqual(inputs.auditFindings.count, 1)
        XCTAssertFalse(try auditSheet().contains(AuditRows.platformNotReadNote))
    }

    private func saveRaw(_ text: String) throws {
        let dir = dataDir.appendingPathComponent(ReportEngine.platformAuditKind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent(
            "\(ReportEngine.platformAuditKind)_20261201T060000.json"))
    }

    /// The Platform audit's empty answer is `[]`. A saved `null` is a file nobody can read, so it
    /// is said as not read in the HTML report and the workbook, never as the checks all passing.
    /// The workbook writes the tab with the note and then fails the sheet, so the run is partial
    /// (decision log 2026-12-22); no snapshot at all keeps the note and fails nothing.
    func testASavedNullIsNotTheChecksAllPassing() throws {
        try saveRaw("null")
        let inputs = try htmlInputs()
        XCTAssertTrue(inputs.platformAuditNotRead)
        XCTAssertNil(inputs.platformAuditStamp)
        XCTAssertEqual(inputs.auditFindings.count, 1)
        let written = try auditSheetWrite()
        XCTAssertTrue(written.cells.contains(AuditRows.platformNotReadNote))
        XCTAssertTrue(written.cells.contains("No FileVault"), "the main findings are in the tab")
        let error = try XCTUnwrap(written.error, "the sheet fails, so the run is partial")
        XCTAssertTrue(error is SnapshotHoldsNullError, "\(error)")
        XCTAssertFalse(error is SheetSkippable, "\(error)")
    }

    func testATruncatedSnapshotWritesTheTabThenFailsTheSheet() throws {
        try saveRaw(#"[{"name": "Empty platform sc"#)
        let written = try auditSheetWrite()
        XCTAssertTrue(written.cells.contains(AuditRows.platformNotReadNote))
        XCTAssertTrue(written.cells.contains("No FileVault"))
        let error = try XCTUnwrap(written.error)
        XCTAssertTrue(error is UnreadableScanError, "\(error)")
        XCTAssertFalse(error is SheetSkippable, "\(error)")
        XCTAssertTrue("\(error.localizedDescription)".contains(ReportEngine.platformAuditKind),
                      "the failure names the Platform audit")
    }

    /// A newest file the loader refuses (here: no read permission) is there, not absent: the
    /// same tab, then the same failure, never the quiet note of a Platform audit nobody collected.
    func testARefusedSnapshotWritesTheTabThenFailsTheSheet() throws {
        try snapshot(ReportEngine.platformAuditKind, [["name": "x"]])
        let file = dataDir.appendingPathComponent(ReportEngine.platformAuditKind)
            .appendingPathComponent("\(ReportEngine.platformAuditKind)_20261201T060000.json")
        try withoutReadPermission(file) {
            let written = try auditSheetWrite()
            XCTAssertTrue(written.cells.contains(AuditRows.platformNotReadNote))
            XCTAssertTrue(written.cells.contains("No FileVault"))
            let error = try XCTUnwrap(written.error)
            XCTAssertEqual(
                (error as? UnreadableScanError)?.names, [ReportEngine.platformAuditKind])
        }
    }

    /// Mode 0 refuses the read for everyone but root, which this test cannot stand in for.
    private func withoutReadPermission(_ file: URL, _ body: () throws -> Void) throws {
        try XCTSkipIf(geteuid() == 0, "root reads a file with mode 0")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
        try body()
    }

    /// Anything the loader returns that is not the Platform audit's records (an error object, a
    /// list of strings, a bare string) is a file nobody can read: the tab and the failure of a
    /// truncated one. An envelope with its records under `results` is read, as the HTML report
    /// reads it, and its findings join the tab.
    func testAFileThatIsNoListOfRecordsWritesTheTabThenFailsTheSheet() throws {
        for text in ["{}", #"{"error": "forbidden"}"#, #"["x"]"#, #""x""#, "[1, 2]"] {
            try saveRaw(text)
            let written = try auditSheetWrite()
            XCTAssertTrue(written.cells.contains(AuditRows.platformNotReadNote), text)
            XCTAssertTrue(written.cells.contains("No FileVault"), text)
            let error = try XCTUnwrap(written.error, text)
            XCTAssertEqual(
                (error as? UnreadableScanError)?.names, [ReportEngine.platformAuditKind], text)
        }
    }

    func testAResultsEnvelopeIsReadAsTheHtmlReportReadsIt() throws {
        try saveRaw(#"{"results": [{"category": "platform", "name": "Empty platform scope","#
            + #" "severity": "WARNING", "affected": 1, "recommendation": "r"}]}"#)
        let written = try auditSheetWrite()
        XCTAssertNil(written.error)
        XCTAssertTrue(written.cells.contains("platform"))
        XCTAssertFalse(written.cells.contains(AuditRows.platformNotReadNote))
        XCTAssertEqual(try htmlInputs().auditFindings.count, 2)
    }

    private var mainAuditFile: URL {
        dataDir.appendingPathComponent("audit").appendingPathComponent("audit_20261201T060000.json")
    }

    /// The main audit is held to the rule the Platform checks are: a newest file that is there and
    /// cannot be read fails the sheet and says which scan, never the quiet skip of an audit nobody
    /// ran. A refused file, like an object or a `null` one, writes the tab with its note and then
    /// fails the sheet.
    func testARefusedMainAuditFailsTheSheetAndNamesIt() throws {
        try withoutReadPermission(mainAuditFile) {
            let written = try auditSheetWrite()
            let error = try XCTUnwrap(written.error)
            XCTAssertEqual((error as? UnreadableScanError)?.names, ["audit"])
            XCTAssertFalse(error is SheetSkippable, "\(error)")
            XCTAssertTrue(written.cells.contains(AuditRows.auditNotReadNote))
        }
    }

    func testAnObjectShapedMainAuditWritesTheNoteThenFailsTheSheet() throws {
        try Data("{}".utf8).write(to: mainAuditFile)
        let written = try auditSheetWrite()
        XCTAssertTrue(written.cells.contains(AuditRows.auditNotReadNote))
        let error = try XCTUnwrap(written.error)
        XCTAssertEqual((error as? UnreadableScanError)?.names, ["audit"])
    }

    /// Through the registry, as a run drives it: the sheet is a failure, not written and not
    /// skipped, which is what makes the run partial.
    func testTheRegistryRecordsAnUnreadableAuditAsAFailedSheet() throws {
        try saveRaw("{}")
        let dash = CoreDashboard(
            config: try config(), dataDir: dataDir, workbook: Workbook(),
            includesPlatformAudit: true)
        let result = SheetRegistry(plan: dash.sheetPlan).writeSelected(
            template: CustomTemplate(includedSheets: [.auditSummary]), onLine: { _ in })
        XCTAssertEqual(result.failures.map(\.sheet), ["Audit Summary"])
        XCTAssertTrue(result.failures.first?.error.contains("UnreadableScanError") ?? false)
        XCTAssertTrue(result.written.isEmpty)
    }

    func testAMissingSnapshotFailsNothing() throws {
        let written = try auditSheetWrite()
        XCTAssertNil(written.error)
        XCTAssertTrue(written.cells.contains(AuditRows.platformNotReadNote))
    }

    func testPlatformRowsJoinTheFindings() throws {
        try snapshot(ReportEngine.platformAuditKind, [
            ["category": "platform", "name": "Empty platform scope", "severity": "WARNING",
             "affected": 1, "recommendation": "r"]])
        XCTAssertEqual(try htmlInputs().auditFindings.count, 2)
        XCTAssertTrue(try auditSheet().contains("platform"))
    }

    func testATurnedOffSourceIsLeftOutAndNotNamed() throws {
        try write(config: "jamf_cli:\n  collect_skip: [audit-platform]")
        XCTAssertFalse(AuditRows.includesPlatform(config: try config(), workspace: workspace))
        XCTAssertFalse(try htmlInputs().platformAuditNotRead)
        XCTAssertFalse(try auditSheet().contains(AuditRows.platformNotReadNote))
    }

    private func failure(at date: Date) throws {
        let state = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        try state.recordFailure(report: ReportEngine.platformAuditKind, at: date, exitCode: 1)
    }

    /// The snapshot is stamped 2026-12-01T06:00 local (`snapshot`).
    func testASnapshotIsDatedAndAFailureNewerThanItIsSaid() throws {
        try snapshot(ReportEngine.platformAuditKind, [])
        XCTAssertTrue(try auditSheet().contains { $0.hasPrefix("Platform API checks as of ") })
        XCTAssertFalse(try auditSheet().contains { $0.contains("last run of them failed") })
        XCTAssertEqual(try htmlInputs().platformAuditStamp?.lastRunFailed, false)

        try failure(at: Date())
        XCTAssertTrue(try auditSheet().contains { $0.contains("last run of them failed") })
        XCTAssertEqual(try htmlInputs().platformAuditStamp?.lastRunFailed, true)
    }

    func testAFailureOlderThanTheSnapshotIsNotSaid() throws {
        try snapshot(ReportEngine.platformAuditKind, [])
        try failure(at: Date(timeIntervalSince1970: 1_000_000_000))
        XCTAssertEqual(try htmlInputs().platformAuditStamp?.lastRunFailed, false)
    }

    func testNoSnapshotMeansNoStamp() throws {
        XCTAssertNil(try htmlInputs().platformAuditStamp)
        XCTAssertNil(AuditRows.PlatformStamp(snapshot: nil, failedAt: Date()))
    }
}
