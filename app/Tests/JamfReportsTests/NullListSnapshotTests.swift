import XCTest
@testable import JamfReports

/// A command can print `null` for an empty list (captured for Jamf School; Jamf Pro's computer
/// list printed `[]`, so each command is its own case). A listing reader of a command with no
/// capture still treats a saved `null` as no rows, as it treats `[]`, until a registry of the
/// commands captured printing it replaces that default; a reader of an object, of an audit or
/// of a file the app wrote keeps it unreadable. Foundation refuses a top-level `null` unless
/// `.fragmentsAllowed` is passed, so each test here saves the bytes `null` and reads them back
/// the way a screen or a collect does.
class NullListSnapshotCase: XCTestCase {

    fileprivate var root: URL!

    override func setUp() {
        super.setUp()
        root = GoldenFleetWorkspace.freshRoot()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    var dataDir: URL { root.appendingPathComponent("data", isDirectory: true) }

    /// A snapshot of `kind` holding exactly `text`, stamped 2026-12-01.
    func save(_ kind: String, _ text: String, stamp: String = "20261201T060000") throws {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
    }
}

final class NullListSnapshotLoaderTests: NullListSnapshotCase {

    private func dashboard() throws -> CoreDashboard {
        CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
    }

    /// Every section that loads a saved list through the dashboard's loader read a `null` file
    /// as a failed section (`[fail] <sheet>: unexpected error`, the run `[partial]`).
    func testTheDashboardLoaderReadsASavedNullAsNoRows() throws {
        try save("computers", "null")
        let object = try dashboard().loadLatestJSON(names: ["computers"])
        XCTAssertEqual((object as? [Any])?.count, 0, "\(object)")
    }

    func testTheLoaderParsesANullFileOnceLikeAnyOther() throws {
        try save("computers", "null")
        let dash = try dashboard()
        _ = try dash.loadLatestJSON(names: ["computers"])
        _ = try dash.loadLatestJSON(names: ["computers", "computers-list"])
        XCTAssertEqual(dash.snapshotLoadCounts.parses, 1)
    }

    /// A file that is not JSON at all is still the parser's own error.
    func testTheLoaderStillRefusesTextThatIsNotJSON() throws {
        try save("computers", "nul")
        XCTAssertThrowsError(try dashboard().loadLatestJSON(names: ["computers"]))
    }

    /// The kinds whose empty list is `[]`: the app writes the file, or saves the command's empty
    /// answer as `[]`. A `null` there is a damaged file, so the loader refuses it as it did before
    /// `null` read as no rows, and its sheet fails instead of showing a clean scan. The same
    /// bytes are refused by the readers of these kinds (`PatchStatusService`, the scan services).
    func testTheLoaderRefusesANullFileOfAKindTheAppWrites() throws {
        for kind in ReportEngine.emptyIsNeverNullKinds.sorted() {
            try save(kind, "null")
            XCTAssertThrowsError(
                try dashboard().loadLatestJSON(names: [kind]), "\(kind): null is not no rows"
            ) { error in
                XCTAssertTrue(error is SnapshotHoldsNullError, "\(kind): \(error)")
                // A skipped sheet is an info line; a damaged file is a failed sheet.
                XCTAssertFalse(error is SheetSkippable, "\(kind): \(error)")
            }
            try save(kind, "[]", stamp: "20261202T060000")
            XCTAssertEqual(
                (try dashboard().loadLatestJSON(names: [kind]) as? [Any])?.count, 0,
                "\(kind): [] is no rows")
        }
    }

    /// The five kinds the layer-32 review named, and the two a failed check scan and an audit save,
    /// are all in the set: a kind added to the app's writers joins it or is argued out of it here.
    func testTheKindsTheAppWritesAreInTheStrictSet() {
        XCTAssertEqual(
            ReportEngine.emptyIsNeverNullKinds,
            ["patch-device-failures", "update-device-failures", "ddm-device-status",
             "mdm-command-health", "compliance-devices", "compliance-rules", "audit",
             ReportEngine.platformAuditKind])
    }

    func testTheTypedLoaderRefusesANullFileOfAKindTheAppWrites() throws {
        for kind in ReportEngine.emptyIsNeverNullKinds.sorted() {
            try save(kind, "null")
            XCTAssertNil(
                try dashboard().loadLatestTyped(names: [kind], as: [DeviceComplianceRow].self),
                "\(kind): null is not no rows")
            try save(kind, "[]", stamp: "20261202T060000")
            XCTAssertEqual(
                try dashboard().loadLatestTyped(names: [kind], as: [DeviceComplianceRow].self)?
                    .count, 0, "\(kind): [] is no rows")
        }
    }

    /// The Audit Summary tab: a `null` newest audit fails the sheet (a partial run) instead of
    /// reading as an audit that found nothing or leaving the tab out with an info line.
    func testANullAuditFailsTheAuditSummaryTab() throws {
        try save("audit", "null")
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
        XCTAssertThrowsError(try dash.writeAuditSummary()) { error in
            XCTAssertFalse(error is SheetSkippable, "\(error)")
        }
    }

    /// The HTML audit section says a `null` newest audit was not read, and shows no findings; an
    /// audit that saved `[]` is a clean audit and carries no such note.
    func testTheHtmlAuditNamesANullAuditAsNotRead() throws {
        try save("audit", "null")
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.auditNotRead)
        XCTAssertTrue(inputs.auditFindings.isEmpty)
        XCTAssertEqual(
            report.buildAuditEvidence(auditFindings: [], auditNotRead: true).omission,
            "the audit snapshot was not read")
        let findings: [[String: Any]] = [["name": "No FileVault", "severity": "WARNING"]]
        XCTAssertTrue(
            report.buildAuditEvidence(auditFindings: findings, auditNotRead: true).html
                .contains(AuditRows.auditNotReadNote))

        try save("audit", "[]", stamp: "20261202T060000")
        let clean = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertFalse(clean.auditNotRead)
    }

    /// `rows` reads the newest audit across both spellings, so "not read" asks the same question:
    /// an older `audit-findings` that is not a list is not the newest file, and a newer clean
    /// `audit` is a clean audit. The newest one unreadable, in either spelling, is still not read.
    func testTheHtmlAuditNotReadIsAskedOfTheNewestFileAcrossBothSpellings() throws {
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        func notRead() -> Bool { report.loadInputs(for: Set(SectionID.allCases)).auditNotRead }
        try save("audit-findings", "{}", stamp: "20261201T060000")
        try save("audit", "[]", stamp: "20261202T060000")
        XCTAssertFalse(notRead(), "the older audit-findings file is not the newest")
        try save("audit-findings", "null", stamp: "20261203T060000")
        XCTAssertTrue(notRead(), "the newest file, in the other spelling, is not a list")
        try save("audit", "[]", stamp: "20261204T060000")
        XCTAssertFalse(notRead())
        try save("audit", "null", stamp: "20261205T060000")
        XCTAssertTrue(notRead())
    }

    /// The Devices table's patch-failure source: `null` is a damaged file named in the load's
    /// warnings, not a scan with no failures; `[]` is a clean scan.
    func testTheDevicesPatchFailureReaderRefusesANullFile() throws {
        let file = dataDir.appendingPathComponent("patch-device-failures_20261201T060000.json")
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        for (text, reads) in [("null", false), ("[]", true)] {
            try Data(text.utf8).write(to: file)
            var merger = DeviceRecordMerger()
            var warnings: [String] = []
            XCTAssertEqual(
                DeviceInventoryService.loadPatchFailures(
                    file, root: dataDir, into: &merger, warnings: &warnings),
                reads, text)
            XCTAssertEqual(warnings.isEmpty, reads, "\(text): \(warnings)")
        }
    }

    /// The scan the HTML report reads: a `null` patch or update failures file is a damaged one,
    /// named as unreadable, not a scan that found no failures.
    func testTheHtmlFailureScansNameANullFileAsUnreadable() throws {
        try save("patch-device-failures", "null")
        try save("update-device-failures", "null")
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.patchFailures.isEmpty)
        XCTAssertEqual(Set(inputs.unreadableFailureScans), ["patch", "update"])
    }

    /// The tab says the scan could not be read, as it does for a file a read refused, and shows no
    /// failure rows.
    func testTheWorkbookSaysTheFailureScansCouldNotBeReadForANullFile() throws {
        try save("patch-device-failures", "null")
        try save("update-device-failures", "null")
        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: workbook)
        for sheet in ["Patch Failures", "Update Failures"] {
            XCTAssertTrue(try dash.writeFailureTab(sheet), sheet)
            let cells = (workbook.sheet(named: sheet)?.dedupedCells ?? []).compactMap {
                if case let .string(text) = $0.value { return text } else { return nil }
            }
            XCTAssertTrue(cells.contains(CoreDashboard.scanUnreadableText), sheet)
        }
    }
}

/// The readers that take a saved list as a fact: the fleet sides, the scope keys, the site check
/// and the CSV export each read `null` as an empty list, the answer `[]` already gives.
final class NullListSnapshotReaderTests: NullListSnapshotCase {

    private func overviewRows(computers: Int, mobile: Int) -> [[String: Any]] {
        [("Managed Computers", computers), ("Unmanaged Computers", 0),
         ("Managed Devices", mobile), ("Unmanaged Devices", 0)].map {
            ["section": "Fleet", "resource": $0.0, "value": $0.1]
        }
    }

    func testASavedNullMacListSkipsAMacSideThatTheOverviewCountsEmpty() throws {
        let now = Date()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dataDir, at: now.addingTimeInterval(-3600),
            rows: overviewRows(computers: 0, mobile: 3))
        try save(FleetSide.mac.listKind, "null",
                 stamp: GoldenFleetClock.stamp(now.addingTimeInterval(-60)))
        XCTAssertEqual(FleetState.load(dataDir: dataDir, now: now).skipped, [.mac])
    }

    func testASavedNullMobileListSkipsAMobileSideThatTheOverviewCountsEmpty() throws {
        let now = Date()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dataDir, at: now.addingTimeInterval(-3600),
            rows: overviewRows(computers: 5, mobile: 0))
        try save(FleetSide.mobile.listKind, "null",
                 stamp: GoldenFleetClock.stamp(now.addingTimeInterval(-60)))
        XCTAssertEqual(FleetState.load(dataDir: dataDir, now: now).skipped, [.mobile])
    }

    func testTheMobileCountReadsNullAsNoDevicesAndStillRefusesText() {
        XCTAssertEqual(MobileFleetService.deviceCount(fromMobileDevicesListData: Data("null".utf8)), 0)
        XCTAssertNil(MobileFleetService.deviceCount(fromMobileDevicesListData: Data("nul".utf8)))
    }

    func testTheScopeReadersTakeNullAsNoRows() throws {
        try save("overview", "null")
        try save("computers", "null")
        XCTAssertEqual(SummaryScopeRun.overviewRows(dataDir: dataDir)?.count, 0)
        XCTAssertEqual(ReportEngine.snapshotRows(Data("null".utf8))?.count, 0)
        XCTAssertEqual(ReportEngine.snapshotRows(object: NSNull())?.count, 0)
        XCTAssertNil(ReportEngine.snapshotRows(Data("nul".utf8)), "unreadable is not empty")
    }

    func testASiteScopeCheckReadsANullComputersListAsNoComputers() throws {
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dataDir, at: Date(),
            rows: overviewRows(computers: 4, mobile: 0))
        try save("computers", "null")
        ReportEngine.recordSiteScope(
            workspacePaths: WorkspacePaths.self, profile: "testonly-null-site",
            auth: .other("password"), dataDir: dataDir, savedKinds: ["overview", "computers"],
            onLine: { _ in })
        let record = SiteScopeRecord.loadRecord(
            stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        XCTAssertNotNil(record?.scope.summary, "0 of 4 Macs seen is a site-limited login")
    }

    func testTheSafetyNetJudgesANullComputersListAsAnEmptyInventory() throws {
        let stamp = GoldenFleetClock.stamp(Date())
        try save(ReportEngine.adeDevicesKind, #"{"instances":1,"rows":[]}"#, stamp: stamp)
        let stateDir = dataDir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try SiteScopeRecord(scope: .whole, collectedAt: Date(), profile: "p", computersCompared: true)
            .save(stateDir: stateDir)
        func net(_ computers: String) throws -> EnrollmentSafetyNet {
            try save("computers", computers, stamp: stamp)
            let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
            return try XCTUnwrap(report.loadInputs(for: [.needsAttention]).safetyNet)
        }
        let empty = try net("[]")
        XCTAssertEqual(empty.section, .judged, "an empty inventory is judged")
        XCTAssertEqual(try net("null").section, empty.section)
    }

    /// The safety net asks whether the computers list the report read was a list, of the same
    /// snapshot the report picked: the newest of any spelling. A newest list that is not a list is
    /// not judged against an older spelling's readable one.
    func testTheSafetyNetIsNotJudgedWhenTheNewestComputersListOfAnotherSpellingIsUnreadable()
        throws {
        let stamp = GoldenFleetClock.stamp(Date())
        let day = String(stamp.prefix(9))
        try save(ReportEngine.adeDevicesKind, #"{"instances":1,"rows":[]}"#, stamp: stamp)
        let stateDir = dataDir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try SiteScopeRecord(
            scope: .whole, collectedAt: Date(), profile: "p", computersCompared: true
        ).save(stateDir: stateDir)
        try save("computers", "[]", stamp: day + "000000")
        try save("computers-list", #"{"not":"a list"}"#, stamp: day + "235959")
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let net = try XCTUnwrap(report.loadInputs(for: [.needsAttention]).safetyNet)
        XCTAssertNotEqual(net.section, .judged, "an unread newest list is not an empty inventory")
    }

    func testTheInventoryCSVOfANullListIsTheCSVOfAnEmptyOne() async throws {
        let workspaces = root.appendingPathComponent("workspaces", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        func csv(_ text: String, profile: String) async throws -> String {
            let computers = try WorkspacePaths.dataDir(for: profile)
                .appendingPathComponent("computers", isDirectory: true)
            try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
            try Data(text.utf8).write(
                to: computers.appendingPathComponent("computers_20261201T060000.json"))
            let output = root.appendingPathComponent("\(profile).csv")
            try await ReportEngine.inventoryCSV(
                profile: profile, workspacePaths: WorkspacePaths.self, outputURL: output)
            return try String(contentsOf: output, encoding: .utf8)
        }
        let empty = try await csv("[]", profile: "testonly-null-csv-a")
        let null = try await csv("null", profile: "testonly-null-csv-b")
        XCTAssertEqual(null, empty)
    }
}

/// The text a jamf-cli list command prints, read before it is saved or acted on.
final class NullListCollectOutputTests: XCTestCase {

    private func data(_ text: String) -> Data { Data(text.utf8) }

    func testANullPatchTitleListIsNoTitles() {
        XCTAssertEqual(ReportEngine.patchTitleIDs(from: data("null")), [])
        XCTAssertEqual(ReportEngine.patchTitleIDs(from: data("[]")), [])
        XCTAssertNil(ReportEngine.patchTitleIDs(from: data("{}")), "an object is not the list")
    }

    func testANullBenchmarkListIsNoBenchmarksAndANullReportAddsNoRows() throws {
        let empty = try XCTUnwrap(ReportEngine.benchmarkSelection(
            fromListOutput: data("[]"), configured: []))
        let null = try XCTUnwrap(ReportEngine.benchmarkSelection(
            fromListOutput: data("null"), configured: []))
        XCTAssertEqual(null.titles, empty.titles)
        let merged = try XCTUnwrap(
            ReportEngine.mergedBenchmarkPayload([(title: "CIS", data: data("null"))]))
        XCTAssertEqual(String(decoding: merged, as: UTF8.self), "[]")
    }
}
