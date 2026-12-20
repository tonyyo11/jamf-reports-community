import XCTest
@testable import JamfReports

/// The typed list readers: a jamf-cli list file that holds `null` (what jamf-cli prints for an
/// empty list; captured for Jamf School, inferred for Jamf Pro) reads as no rows, as `[]` does.
/// One class per reader family; each test saves the bytes `null` where the reader looks and reads
/// them back through the reader's own entry point.
final class NullListProtectReaderTests: NullListSnapshotCase {

    /// The Protect tab's loader: all four lists `null` is a readable, empty Protect.
    func testTheProtectDashboardReadsNullFilesAsNoRows() throws {
        for kind in ["protect-overview", "protect-alerts", "protect-computers", "protect-plans"] {
            try save(kind, "null")
        }
        let snapshot = ProtectDashboardService.load(dataDir: dataDir)
        XCTAssertTrue(snapshot.isDetected, "a readable empty Protect is detected")
        XCTAssertEqual(snapshot.unreadableKinds, [])
        XCTAssertEqual(snapshot.totalComputers, 0)
    }

    /// The HTML report's Protect agents section: no computers, not "could not be read".
    func testTheHtmlReportReadsANullProtectComputersFileAsNoComputers() throws {
        try save("protect-computers", "null")
        var config = ReportConfig().withDefaults()
        config.protect = ProtectConfig(enabled: true, profile: nil)
        guard case .noComputers = HtmlReport(config: config, dataDir: dataDir).loadProtectAgents()
        else { return XCTFail("a null protect-computers file is no computers") }
    }

    /// The workbook's Protect agents block: no "[warn] ... could not be read" line.
    func testTheWorkbookDoesNotWarnForANullProtectComputersFile() throws {
        try save("protect-computers", "null")
        let sink = NullListLineSink()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir, workbook: Workbook(),
            onLine: { sink.add($0.text) })
        _ = dash.protectAgentHealth()
        XCTAssertEqual(sink.lines.filter { $0.contains("could not be read") }, [])
    }
}

/// Collects the lines a dashboard reports, from any thread.
final class NullListLineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ line: String) { lock.lock(); stored.append(line); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Mobile and School device lists: `mobile-devices-list` holding `null` is a collected list with
/// no devices, not an unreadable file.
final class NullListMobileReaderTests: NullListSnapshotCase {

    func testTheMobileLoaderReadsANullDeviceListAsCollectedWithNoDevices() throws {
        try save(MobileFleetService.deviceKind, "null")
        let snapshot = MobileFleetService.load(dataDir: dataDir)
        XCTAssertFalse(snapshot.inventoryUnreadable, "a null list is not a failed read")
        XCTAssertTrue(snapshot.inventoryCollected)
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.lightDevices.count, 0)
    }

    func testTheRowDecodersTakeNullAsNoRows() throws {
        let null = Data("null".utf8)
        XCTAssertEqual(try MobileFleetService.inventoryRows(decoding: null).count, 0)
        XCTAssertEqual(try MobileFleetService.listRows(decoding: null).count, 0)
        XCTAssertThrowsError(try MobileFleetService.listRows(decoding: Data("nul".utf8)))
    }

    /// The same answers the empty list gives: none of these readers tells `null` from `[]`.
    func testTheFiguresAndScanReadNullAsTheyReadAnEmptyList() {
        let (null, empty) = (Data("null".utf8), Data("[]".utf8))
        XCTAssertEqual(MobileFleetService.deviceCount(fromMobileDevicesListData: null), 0)
        XCTAssertEqual(MobileFinding.updateErrors(in: null) == nil,
                       MobileFinding.updateErrors(in: empty) == nil)
        func summary(_ data: Data) -> MobileSummary? {
            MobileSummary.fromMobileDevicesList(
                data, latestByFeed: [:], staleDays: 30, now: Date(timeIntervalSince1970: 0))
        }
        XCTAssertEqual(summary(null), summary(empty))
    }

    /// A login limited to some sites sees fewer mobile devices than the overview counts; a
    /// saved `null` list is 0 seen, as the empty list is.
    func testASiteScopeCheckReadsANullMobileListAsNoDevicesSeen() throws {
        let overview = [("Managed Computers", 0), ("Managed Devices", 3)].map {
            ["section": "Fleet", "resource": $0.0, "value": $0.1] as [String: Any]
        }
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "overview", dataDir: dataDir, at: Date(), rows: overview)
        try save("computers", "[]")
        try save(MobileFleetService.deviceKind, "null")
        ReportEngine.recordSiteScope(
            workspacePaths: WorkspacePaths.self, profile: "testonly-null-mobile",
            auth: .other("password"), dataDir: dataDir,
            savedKinds: ["overview", "computers", MobileFleetService.deviceKind],
            onLine: { _ in })
        let record = SiteScopeRecord.loadRecord(
            stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        XCTAssertNotNil(record?.scope.summary, "0 of 3 devices seen is a site-limited login")
    }
}

/// Health Audit and the per-device scan: the lists jamf-cli prints (`duplicate-serials`, the
/// `computers` list the scan reads) take `null` as no rows. The scan's own kinds are written by
/// the app from an encoder, which prints `[]`, so a `null` there is not jamf-cli's empty list and
/// stays unreadable.
final class NullListScanReaderTests: NullListSnapshotCase {

    func testTheDuplicateSerialsTableReadsANullFileAsNoDuplicates() throws {
        try save("duplicate-serials", "null")
        let snapshot = DuplicateSerialService.load(dataDir: dataDir)
        XCTAssertFalse(snapshot.readFailed, "no duplicates is not a failed read")
        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.groups.count, 0)
    }

    func testTheDDMCountReadsANullComputersListAsNoComputers() throws {
        try save("computers", "null")
        let counts = DDMDeviceStatusService.fleetDDMCounts(dataDir: dataDir)
        XCTAssertEqual(counts?.enabled, 0)
        XCTAssertEqual(counts?.total, 0)
    }

    func testTheScanTargetsOfANullComputersListAreNone() throws {
        let found = try XCTUnwrap(DeviceScanPasses.scanTargets(from: Data("null".utf8)))
        XCTAssertEqual(found.targets.count, 0)
        XCTAssertEqual(found.unsafe, 0)
        XCTAssertNil(DeviceScanPasses.scanTargets(from: Data("nul".utf8)))
    }

    func testTheAppWrittenScanKindsStayStrictAboutNull() throws {
        try save(DDMDeviceStatusService.kind, "null")
        try save(MDMCommandHealthService.kind, "null")
        XCTAssertTrue(DDMDeviceStatusService.load(dataDir: dataDir).readFailed)
        XCTAssertTrue(MDMCommandHealthService.load(dataDir: dataDir).readFailed)
    }
}
