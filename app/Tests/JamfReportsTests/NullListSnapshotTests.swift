import XCTest
@testable import JamfReports

/// A command can print `null` for an empty list (captured for Jamf School; Jamf Pro's computer
/// list printed `[]`, so each command is its own case). A listing reader of a command with no
/// capture of its empty form treats a saved `null` as no rows, as it treats `[]`. A reader of a
/// kind in `ReportEngine.emptyIsNeverNullKinds` (an object, an audit, a file the app wrote, a
/// command captured printing `[]`: the Jamf Pro computers) keeps `null` unreadable, so a damaged
/// file is never a fleet of no Macs. Foundation refuses a top-level `null` unless
/// `.fragmentsAllowed` is passed, so each test here saves the bytes `null` and reads them back
/// the way a screen or a collect does.
class NullListSnapshotCase: XCTestCase {

    fileprivate var root: URL!

    override func setUp() {
        super.setUp()
        root = GoldenFleetWorkspace.freshRoot()
        BoundedFile.resetSizeRefusals()
    }

    override func tearDown() {
        BoundedFile.resetSizeRefusals()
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
    /// as a failed section (`[fail] <sheet>: unexpected error`, the run `[partial]`). Jamf School's
    /// devices list is captured printing `null` for an empty list, so it reads as no rows.
    func testTheDashboardLoaderReadsASavedNullAsNoRows() throws {
        try save("school-devices", "null")
        let object = try dashboard().loadLatestJSON(names: ["school-devices"])
        XCTAssertEqual((object as? [Any])?.count, 0, "\(object)")
    }

    func testTheLoaderParsesANullFileOnceLikeAnyOther() throws {
        try save("school-devices", "null")
        let dash = try dashboard()
        _ = try dash.loadLatestJSON(names: ["school-devices"])
        _ = try dash.loadLatestJSON(names: ["school-devices", "school-devices-list"])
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

    /// The five kinds the layer-32 review named, the two a failed check scan and an audit save, and
    /// the two listings captured printing `[]` for no rows (`jamf-cli-json-shapes.md:21`, "An
    /// empty list": the Jamf Pro computers under each spelling the app reads, captured
    /// 2026-12-20, and `pro report duplicate-serials`, captured 2026-12-21) are all in the set. A kind added to the app's writers, or
    /// captured printing `[]`, joins it or is argued out of it here; `group-tools-analyze` has no
    /// capture of its empty form, and Jamf School's devices list is captured printing `null`.
    func testTheKindsTheAppWritesAreInTheStrictSet() {
        XCTAssertEqual(
            ReportEngine.emptyIsNeverNullKinds,
            ["patch-device-failures", "update-device-failures", "ddm-device-status",
             "mdm-command-health", "compliance-devices", "compliance-rules", "audit",
             ReportEngine.platformAuditKind,
             "computers", "computers-list", "computers_list", "duplicate-serials"])
        XCTAssertEqual(
            Set(CoreDashboard.computersKinds).subtracting(ReportEngine.emptyIsNeverNullKinds), [],
            "every spelling the app reads the Mac list under is in the set")
    }

    /// A `null` where the computers list belongs is a damaged file for every reader of it: none
    /// reads a fleet of no Macs from it. `[]` is the empty answer and stays one.
    func testNoComputersReaderTakesANullFileAsAFleetOfNoMacs() throws {
        let null = Data("null".utf8), empty = Data("[]".utf8)
        XCTAssertNil(ReportEngine.snapshotRows(null, kinds: CoreDashboard.computersKinds))
        XCTAssertEqual(ReportEngine.snapshotRows(empty, kinds: CoreDashboard.computersKinds)?.count, 0)
        XCTAssertEqual(
            ReportEngine.snapshotRows(null, kinds: CoreDashboard.complianceKinds)?.count, 0,
            "device-compliance has no capture of its empty form")
        XCTAssertNil(ComputerDates.decodeSnapshot(null))
        XCTAssertEqual(ComputerDates.decodeSnapshot(empty)?.count, 0)
        XCTAssertNil(ComputerDateIndex(snapshot: null))
        XCTAssertNil(ComputerScoreFacts.decodeSnapshot(null))
        XCTAssertEqual(ComputerScoreFacts.decodeSnapshot(empty)?.count, 0)
        XCTAssertNil(DeviceInventoryService.rows(decoding: null, nullIsEmpty: false))
        XCTAssertEqual(DeviceInventoryService.rows(decoding: empty, nullIsEmpty: false)?.count, 0)
    }

    /// The Mac list read through the inventory loader of the Devices tab and the HTML report: a
    /// `null` file is named unreadable, not shown as a fleet with no Macs.
    func testTheDevicesLoadNamesANullComputersFileUnreadable() throws {
        let workspaces = root.appendingPathComponent("workspaces", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        let dir = try WorkspacePaths.dataDir(for: "testonly-null-devices")
            .appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("null".utf8).write(to: dir.appendingPathComponent("computers_20261201T060000.json"))
        let file = dir.appendingPathComponent("computers_20261201T060000.json")
        let loaded = DeviceInventoryService.load(profile: "testonly-null-devices", demoMode: false)
        XCTAssertNotNil(loaded.unreadable["computers"], "a null file is unreadable")
        XCTAssertTrue(loaded.devices.isEmpty)
        try Data("[]".utf8).write(to: file)
        let empty = DeviceInventoryService.load(profile: "testonly-null-devices", demoMode: false)
        XCTAssertNil(empty.unreadable["computers"], "an empty list is a fleet of no Macs")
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
        BoundedFile.resetSizeRefusals()  // as the next report run does
        let clean = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertFalse(clean.auditNotRead)
    }

    /// `rows` reads the newest audit across both spellings, so "not read" asks the same question:
    /// an older `audit-findings` that is not a list is not the newest file, and a newer clean
    /// `audit` is a clean audit. The newest one unreadable, in either spelling, is still not read.
    func testTheHtmlAuditNotReadIsAskedOfTheNewestFileAcrossBothSpellings() throws {
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        func notRead() -> Bool {
            BoundedFile.resetSizeRefusals()  // as each report run does
            return report.loadInputs(for: Set(SectionID.allCases)).auditNotRead
        }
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
        XCTAssertEqual(ReportEngine.snapshotRows(Data("null".utf8), kinds: [])?.count, 0)
        XCTAssertEqual(ReportEngine.snapshotRows(object: NSNull(), kinds: [])?.count, 0)
        XCTAssertNil(
            ReportEngine.snapshotRows(object: NSNull(), kinds: CoreDashboard.computersKinds))
        XCTAssertNil(
            ReportEngine.snapshotRows(Data("nul".utf8), kinds: []), "unreadable is not empty")
    }

    /// A `null` computers list is a damaged file, not a site that sees no Macs: the scope stays
    /// unknown and nothing is recorded, where it used to read "0 of 4 Macs seen".
    func testASiteScopeCheckDoesNotReadANullComputersListAsNoComputersSeen() throws {
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dataDir, at: Date(),
            rows: overviewRows(computers: 4, mobile: 0))
        try save("computers", "null")
        ReportEngine.recordSiteScope(
            workspacePaths: WorkspacePaths.self, profile: "testonly-null-site",
            auth: .other("password"), dataDir: dataDir, savedKinds: ["overview", "computers"],
            onLine: { _ in })
        let stateDir = dataDir.appendingPathComponent("state", isDirectory: true)
        XCTAssertNil(SiteScopeRecord.loadRecord(stateDir: stateDir), "nothing is recorded")
        try save("computers", "[]")
        ReportEngine.recordSiteScope(
            workspacePaths: WorkspacePaths.self, profile: "testonly-null-site",
            auth: .other("password"), dataDir: dataDir, savedKinds: ["overview", "computers"],
            onLine: { _ in })
        XCTAssertNotNil(
            SiteScopeRecord.loadRecord(stateDir: stateDir)?.scope.summary,
            "an empty list is a login that sees none of the 4 Macs")
    }

    /// Fleet Drift reads every computers file through `SnapshotFleetDrift.decode`: a `null` file is
    /// a day it cannot read (no snapshot, so no day of Macs that all left), `[]` an empty fleet.
    func testFleetDriftTakesANullComputersFileAsAnUnreadableDay() {
        let day = Date()
        XCTAssertNil(SnapshotFleetDrift.decode(
            Data("null".utf8), at: day, dataDir: dataDir, scope: .whole))
        XCTAssertEqual(
            SnapshotFleetDrift.decode(Data("[]".utf8), at: day, dataDir: dataDir, scope: .whole)?
                .rows.count, 0)
    }

    /// An unread newest computers list leaves the safety net unjudged, as a list that is not a
    /// list does; `[]` is an empty inventory, judged.
    func testTheSafetyNetIsNotJudgedOnANullComputersList() throws {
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
        let damaged = try net("null")
        guard case .notJudged = damaged.section else {
            return XCTFail("a null file is not an empty inventory: \(damaged.section)")
        }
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

    /// A `results` envelope is a list, so it is judged; a list that holds no records is not.
    func testTheSafetyNetReadsAResultsEnvelopeAndNotAListOfNoRecords() throws {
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
        XCTAssertEqual(try net(#"{"results":[]}"#).section, .judged)
        XCTAssertNotEqual(try net("[1]").section, .judged)
    }

    func testTheInventoryCSVOfANullComputersFileFailsInsteadOfExportingNoMacs() async throws {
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
        _ = try await csv("[]", profile: "testonly-null-csv-a")
        do {
            _ = try await csv("null", profile: "testonly-null-csv-b")
            XCTFail("a null computers file exported as a CSV of no Macs")
        } catch let error as SnapshotHoldsNullError {
            XCTAssertEqual(error.names, ["computers"])
        }
    }

    /// What the Reports screen's CSV button runs. A `null` computers file ends the export with
    /// exit 1, the workbook's own sentence in the `[error]` line, and no file at the chosen path;
    /// `[]` still writes the header-only file for a fleet of no Macs.
    func testTheCSVExportOfANullComputersFileExitsOneAndWritesNoFile() async throws {
        let workspaces = root.appendingPathComponent("workspaces", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        func export(_ text: String, profile: String) async throws -> (Int32, [String], URL) {
            let computers = try WorkspacePaths.dataDir(for: profile)
                .appendingPathComponent("computers", isDirectory: true)
            try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
            try Data(text.utf8).write(
                to: computers.appendingPathComponent("computers_20261201T060000.json"))
            let output = workspaces.appendingPathComponent("\(profile).csv")
            let lines = CSVLines()
            let code = try await CLIBridge().exportInventoryCSV(
                profile: profile, outFile: output.path, onLine: { lines.append($0.text) })
            return (code, lines.all, output)
        }
        let empty = try await export("[]", profile: "testonly-null-csv-c")
        XCTAssertEqual(empty.0, 0, "\(empty.1)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: empty.2.path))
        let null = try await export("null", profile: "testonly-null-csv-d")
        XCTAssertEqual(null.0, 1, "\(null.1)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: null.2.path))
        XCTAssertTrue(
            null.1.contains(
                "[error] inventory-csv failed: "
                    + "The newest computers snapshot holds null instead of a list"),
            "\(null.1)")
    }

    // MARK: - Sheets that skip on a `null` computers file

    /// With no Apple enrollment list beside it, a newest computers file that holds `null` skips
    /// the Management Health sheet with a warning that names the file, as a list that is not a
    /// list does. It is not an empty fleet and not a sheet of zeros.
    func testManagementHealthSkipsWithAWarningOnANullComputersFile() throws {
        try save("computers", "null")
        let lines = CSVLines()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            onLine: { lines.append($0.text) }, now: Date())
        XCTAssertThrowsError(try dash.writeManagementHealth()) { error in
            XCTAssertTrue(error is SheetSkippable, "\(error)")
        }
        XCTAssertNil(dash.workbook.sheet(named: "Management Health"))
        XCTAssertTrue(
            lines.all.contains {
                $0.hasPrefix("[warn] Management Health: the computers snapshot could not be read")
            }, "\(lines.all)")
    }

    /// The newest of two days' computers files holds `null`: Fleet Drift says the file could not
    /// be read, rather than "not collected" or a drift against no Macs.
    func testFleetDriftSaysANullNewestComputersFileCouldNotBeRead() throws {
        try save("computers", #"[{"id": "1", "general": {"name": "Mac-1"}}]"#,
                 stamp: "20261130T060000")
        try save("computers", "null", stamp: "20261201T060000")
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            now: Date())
        XCTAssertThrowsError(try dash.writeFleetDrift()) { error in
            guard case CoreDashboardError.nothingToShow(let text) = error else {
                return XCTFail("not a read that failed: \(error)")
            }
            XCTAssertTrue(text.contains("could not be read"), text)
        }
        XCTAssertNil(dash.workbook.sheet(named: "Fleet Drift"))
    }
}

private final class CSVLines: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    func append(_ line: String) { lock.lock(); storage.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return storage }
}

/// The run's own failure for a computers file that was read and gives no list (`null`, cut off,
/// not JSON, not a list of records), which no tab has to carry: the Asset template reads the file
/// through Fleet Drift (a skip) and the Executive template through no tab, and both ended clean on
/// it. A file the reader refused (a link, past the size limit, a folder) is not a failure of the
/// run: it keeps its own log line. The journey table rows B10 to B18 run both through the CLI.
final class ComputersListFailureTests: NullListSnapshotCase {

    private func dashboard() throws -> CoreDashboard {
        CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook())
    }

    private let nullSentence =
        "SnapshotHoldsNullError: The newest computers snapshot holds null instead of a list"
    private let unreadSentence =
        "SnapshotUnreadableError: The newest computers snapshot could not be read as a list"

    func testANullComputersFileIsTheRunsOwnFailure() throws {
        try save("computers", "null")
        let failure = try XCTUnwrap(dashboard().damagedComputersFailure(alreadyNamed: []))
        XCTAssertEqual(failure.sheet, "Computers snapshot")
        XCTAssertEqual(failure.error, nullSentence)
        XCTAssertEqual(failure.plain, "The newest computers snapshot holds null instead of a list")
    }

    /// Whatever the reason, the same failure in plain words: a file cut off mid-array, text that
    /// is not JSON, an object with no `results`, a list whose entries are not records.
    func testAFileThatDoesNotReadAsAListIsTheRunsOwnFailure() throws {
        let damaged = [
            #"[{"name":"Mac-1"},{"name":"Mac-2","serial"#, "not json", #"{"name":"Mac-1"}"#,
            #""text""#, "[1,2]", "", "   ",
        ]
        for text in damaged {
            try save("computers", text)
            let failure = try XCTUnwrap(
                dashboard().damagedComputersFailure(alreadyNamed: []), "\(text)")
            XCTAssertEqual(failure.sheet, "Computers snapshot", text)
            XCTAssertEqual(failure.error, unreadSentence, text)
            XCTAssertEqual(
                failure.plain, "The newest computers snapshot could not be read as a list", text)
        }
    }

    func testAnAbsentEmptyOrListedComputersFileIsNoFailure() throws {
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: []), "no file")
        try save("computers", "[]")
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: []), "[] is no Macs")
        try save("computers", #"{"results":[]}"#, stamp: "20261202T060000")
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: []), "an envelope")
        try save("computers", #"[{"name":"a"}]"#, stamp: "20261203T060000")
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: []), "a list")
    }

    /// The Device Security State tab fails on the same file with the same sentence, and the run
    /// does not count the file twice, whether it holds `null` or is cut off.
    func testATabThatAlreadyFailedOnTheFileIsNotCountedAgain() throws {
        try save("computers", "null")
        let tab = SheetFailure(sheet: "Device Security State", error: nullSentence)
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: [tab]))
        let other = SheetFailure(sheet: "Patch Compliance", error: "Some other failure")
        XCTAssertNotNil(try dashboard().damagedComputersFailure(alreadyNamed: [other]))
        try save("computers", #"[{"name":"#, stamp: "20261202T060000")
        let cutOff = SheetFailure(sheet: "Device Security State", error: unreadSentence)
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: [cutOff]))
        XCTAssertNotNil(try dashboard().damagedComputersFailure(alreadyNamed: [other]))
    }

    /// A tab that loads a cut-off computers file fails with the sentence the run uses, not the
    /// parser's own message; any other kind keeps the parser's.
    func testTheLoaderNamesACutOffComputersFileInPlainWords() throws {
        try save("computers", #"[{"name":"#)
        XCTAssertThrowsError(
            try dashboard().loadLatestJSON(names: CoreDashboard.computersKinds)
        ) { XCTAssertTrue($0 is SnapshotUnreadableError, "\($0)") }
        try save("security", #"[{"name":"#)
        XCTAssertThrowsError(try dashboard().loadLatestJSON(names: ["security"])) {
            XCTAssertFalse($0 is SnapshotUnreadableError, "\($0)")
        }
    }

    /// A newest file the reader refuses (a link, a folder, a plain file where the kind folder
    /// belongs) has its own record in the log and the report, so the run stays as it is: no failure
    /// of its own, and the check does not open the file a second time.
    func testARefusedFileIsNoFailureOfTheRunAndNotOpenedAgain() throws {
        let dir = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dataDir.appendingPathComponent("elsewhere/target.json")
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("null".utf8).write(to: target)
        let stamped = dir.appendingPathComponent("computers_20261203T060000.json")
        try FileManager.default.createSymbolicLink(at: stamped, withDestinationURL: target)
        let linked = try dashboard()
        XCTAssertThrowsError(try linked.loadLatestJSON(names: CoreDashboard.computersKinds))
        let reads = linked.snapshotLoadCounts.reads
        XCTAssertNil(linked.damagedComputersFailure(alreadyNamed: []), "a link")
        XCTAssertEqual(linked.snapshotLoadCounts.reads, reads, "the refusal is not read again")
        XCTAssertTrue(linked.newestSnapshotUnreadable(names: CoreDashboard.computersKinds))

        try FileManager.default.removeItem(at: stamped)
        try FileManager.default.createDirectory(at: stamped, withIntermediateDirectories: true)
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: []), "a folder")

        try FileManager.default.removeItem(at: dir)
        try Data("[]".utf8).write(to: dir)
        XCTAssertNil(
            try dashboard().damagedComputersFailure(alreadyNamed: []), "a file for the folder")
    }

    /// Only the newest file counts, as for every reader: an older damaged day is history.
    func testAnOlderDamagedDayIsNotTheNewestFile() throws {
        try save("computers", "null", stamp: "20261201T060000")
        try save("computers", #"[{"name":"#, stamp: "20261201T070000")
        try save("computers", "[]", stamp: "20261202T060000")
        XCTAssertNil(try dashboard().damagedComputersFailure(alreadyNamed: []))
    }

    /// A tab that read the file leaves its bytes in the run's cache; the check judges those, so a
    /// file replaced since cannot change what the run's tabs were told.
    func testAFileATabAlreadyReadIsNotReadAgain() throws {
        try save("computers", "null")
        let core = try dashboard()
        XCTAssertThrowsError(try core.loadLatestJSON(names: CoreDashboard.computersKinds))
        try save("computers", "[]")
        XCTAssertNotNil(core.damagedComputersFailure(alreadyNamed: []))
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

/// Every screen that takes the Mac list reads the unreadable state from the one inventory loader
/// (`DeviceInventorySnapshot.computersUnreadable`), so a saved `null` is "not read" on each, never
/// no Macs or no inventory yet. `[]` is a fleet of no Macs and says so as before.
final class NullListComputersReadersTests: NullListSnapshotCase {

    private let profile = "testonly-null-readers"

    /// Points the test workspaces at this test's folder and saves the two Mac lists.
    private func stage(computers: String, compliance: String? = nil) throws {
        let workspaces = root.appendingPathComponent("workspaces", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        }
        let data = try WorkspacePaths.dataDir(for: profile)
        for (kind, text) in [("computers", computers), ("device-compliance", compliance)] {
            guard let text else { continue }
            let dir = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: dir.appendingPathComponent("\(kind)_20261201T060000.json"))
        }
    }

    func testTheAccessorNamesAnUnreadableComputersFileAndAnEmptyListIsNotOne() throws {
        try stage(computers: "null")
        let loaded = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(loaded.computersUnreadable, loaded.unreadable["computers"])
        XCTAssertNotNil(loaded.computersUnreadable)
        try stage(computers: "[]")
        XCTAssertNil(DeviceInventoryService.load(profile: profile, demoMode: false)
            .computersUnreadable, "an empty list is a fleet of no Macs")
    }

    /// Stale Devices said "No computer inventory yet" for a damaged file, which a collect does
    /// not explain. It says the snapshot could not be read, in the loader's words.
    func testStaleDevicesSaysTheSnapshotWasNotReadForANullComputersFile() throws {
        try stage(computers: "null")
        let snapshot = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        let why = try XCTUnwrap(snapshot.notRead)
        XCTAssertEqual(OutreachView.emptyKind(snapshot), .notRead(why))
        try stage(computers: "[]")
        let empty = StaleDeviceService.snapshot(profile: profile, demoMode: false)
        XCTAssertNil(empty.notRead)
        XCTAssertEqual(OutreachView.emptyKind(empty), .noInventory)
    }

    /// An error object, `{}` and a list of no records read as no inventory yet, which a collect
    /// does not explain.
    func testAnObjectOrAListOfNoRecordsIsNotReadByDevicesOrStaleDevices() throws {
        for text in ["{}", #"{"error":"not allowed"}"#, "[1]"] {
            try stage(computers: text)
            XCTAssertNotNil(
                DeviceInventoryService.load(profile: profile, demoMode: false).computersUnreadable,
                text)
            XCTAssertNotNil(
                StaleDeviceService.snapshot(profile: profile, demoMode: false).notRead, text)
        }
    }

    /// The Overview's Recent Activity said "No computer inventory yet. A collect writes it."
    func testTheOverviewDoesNotSayNoInventoryYetForANullComputersFile() async throws {
        try stage(computers: "null")
        let data = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity])
        XCTAssertEqual(
            data.unavailable[.recentActivity]?.reason, "Computers snapshot: could not be read")
        try stage(computers: "[]")
        let empty = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity])
        XCTAssertEqual(
            empty.unavailable[.recentActivity]?.reason,
            "No computer inventory yet. A collect writes it.")
    }

    /// With a compliance report saved beside a `null` computers file the loader hands on that
    /// report's Macs, with the computers file named unreadable: the shape the Management card
    /// and the Devices list judge the enrollment safety net on (`EnrollmentSafetyNetTests`).
    func testANullComputersFileBesideAComplianceReportKeepsItsMacsAndNamesTheFileUnreadable() throws {
        try stage(computers: "null", compliance: #"[{"id":"1","name":"A","serial":"S1"}]"#)
        let loaded = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertFalse(loaded.devices.isEmpty, "the compliance report's Macs")
        XCTAssertNotNil(loaded.computersUnreadable)
        let card = ManagementCard.load(
            dataDir: dataDir, inventory: loaded, warningDays: 30, diskLevels: .defaults,
            hasJamfPro: true)
        XCTAssertEqual(
            card?.inventoryNote, "Computers snapshot: could not be read",
            "those Macs carry no management data, so the card must not look empty-handed by choice")
    }
}
