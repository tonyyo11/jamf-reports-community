import Foundation
import XCTest
@testable import JamfReports

/// A date stands beside the values of the file it names: each site picks once. Another Mac's or a
/// sync service's newer file arriving after the read neither replaces the rows nor dates them.
@MainActor
final class PickOnceTests: XCTestCase {

    private nonisolated(unsafe) var dataDir: URL!

    override func setUp() async throws {
        dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickOnce_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dataDir) }

    /// `flat` puts the file beside the kind folder, the layout the folder-only readers skip.
    @discardableResult
    private func put(_ json: String, kind: String, stamp: String, flat: Bool = false) throws -> URL {
        let folder = flat ? dataDir! : dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(kind)_\(stamp).json")
        try Data(json.utf8).write(to: url)
        return url
    }

    private func dashboard(_ workbook: Workbook = Workbook()) -> CoreDashboard {
        CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
    }

    // MARK: - Workbook

    func testProtectAgentsAreJudgedByTheTimeOfTheFileTheirRowsCameFrom() throws {
        // Six hours before the older file: not over a day at its time, years over at the newer's.
        try put(#"[{"connectionStatus":"Disconnected","#
                    + #""lastDisconnection":"2019-12-31T18:00:00Z"}]"#,
                kind: "protect-computers", stamp: "20200101T000000")
        let dash = dashboard()
        _ = try dash.loadLatestJSON(names: ["protect-computers"])
        try put("[]", kind: "protect-computers", stamp: "20260305T060000")
        let health = try XCTUnwrap(dash.protectAgentHealth()).health
        XCTAssertEqual(health.disconnected.share, .init(met: 0, of: 1))
    }

    func testDDMScannedTimeIsOfTheFileItsRowsCameFrom() throws {
        try assertScanned(
            kind: "ddm-device-status", sheet: "DDM Device Status",
            json: #"[{"deviceId":"1","name":"Mac-1","declarations":[],"softwareUpdate":{}}]"#,
            write: { try $0.writeDDMDeviceStatus() })
    }

    func testMDMScannedTimeIsOfTheFileItsRowsCameFrom() throws {
        try assertScanned(
            kind: "mdm-command-health", sheet: "MDM Command Health",
            json: #"[{"deviceId":"1","name":"Mac-1","failedCommands":[]}]"#,
            write: { try $0.writeMDMCommandHealth() })
    }

    private func assertScanned(
        kind: String, sheet: String, json: String, write: (CoreDashboard) throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let older = try put(json, kind: kind, stamp: "20200101T000000")
        let workbook = Workbook()
        let dash = dashboard(workbook)
        _ = try dash.loadLatestJSON(names: [kind])
        try put("[]", kind: kind, stamp: "20260305T060000")
        try write(dash)
        let expected = ISO8601Time.string(
            try XCTUnwrap(CloudStorage.snapshotTimestamp(of: older)))
        let texts = (workbook.sheet(named: sheet)?.dedupedCells ?? []).compactMap {
            if case let .string(text) = $0.value { return text } else { return nil }
        }
        XCTAssertTrue(texts.contains(expected), "\(sheet): \(texts)", file: file, line: line)
    }

    // MARK: - Daily summary

    private func figures(maxCacheAgeHours: Int = 0, day: String) throws
        -> ServerHealthSummaryFigures? {
        ReportEngine.serverHealthSummaryFigures(
            dataDir: dataDir, landed: [], maxCacheAgeHours: maxCacheAgeHours,
            now: try XCTUnwrap(ISO8601Time.parse("\(day)T12:00:00Z")))
    }

    func testServerCredentialAsOfIsTheDayOfTheFileItsValueCameFrom() throws {
        let kinds = [
            (ServerHealth.caKind, #"{"notAfter":"2030-01-01T00:00:00Z"}"#),
            (ServerHealth.ssoKind, #"{"expiration":"2030-01-01T00:00:00Z"}"#),
            (ServerHealth.vppKind,
             #"[{"id":"1","tokenExpiration":"2030-01-01T00:00:00Z"}]"#),
        ]
        for (kind, json) in kinds {
            try put(json, kind: kind, stamp: "20260801T120000")
            try put(json, kind: kind, stamp: "20260820T120000", flat: true)
        }
        let expiries = try XCTUnwrap(figures(day: "2026-08-25")?.expiries)
        for key in ["ca", "sso", "vpp:1"] {
            XCTAssertEqual(expiries[key]?.asOf, "2026-08-01", key)
        }
        // The age limit is judged on the file read: the newer one does not keep it current.
        XCTAssertNil(try figures(maxCacheAgeHours: 48, day: "2026-08-21")?.expiries)
    }

    func testADEExpiryAsOfIsTheDayOfTheFileItsValueCameFrom() throws {
        let kind = "device-enrollment-instances"
        let json = #"[{"id":"1","tokenExpirationDate":"2030-01-01"}]"#
        try put(json, kind: kind, stamp: "20260801T120000")
        try put(json, kind: kind, stamp: "20260820T120000", flat: true)
        XCTAssertEqual(try figures(day: "2026-08-25")?.expiries?["ade:1"]?.asOf, "2026-08-01")
        XCTAssertNil(try figures(maxCacheAgeHours: 48, day: "2026-08-21")?.expiries)
    }

    /// The summary names the compliance file it counted, not the newest at a second listing.
    func testTheStaleCountNamesTheComplianceFileItWasCountedFrom() throws {
        let body = try functionBody(
            "Engine/ReportEngine.swift", "private func buildSummaryFromCLI(")
        XCTAssertFalse(body.contains("latestSnapshotURL("), body)
        XCTAssertTrue(body.contains(#"snapshotNames["device-compliance"]"#), body)
    }

    // MARK: - Screen loaders: no test can land a file inside one call, so the call shape is pinned

    /// The text of the function that starts with `signature`, up to its closing brace.
    private func functionBody(_ file: String, _ signature: String) throws -> String {
        let text = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/\(file)"),
            encoding: .utf8)
        let after = try XCTUnwrap(text.components(separatedBy: signature).dropFirst().first)
        return try XCTUnwrap(after.components(separatedBy: "\n    }\n").first)
    }

    func testTheProtectScreenDatesItsBaselinesFromTheFilesItHandsTheLoader() throws {
        let body = try functionBody(
            "Services/ProtectDashboardService.swift", "static func load(dataDir dir: URL)")
        XCTAssertFalse(body.contains("newestJSONFile("), body)
        XCTAssertTrue(body.contains("baselines: baselines"), body)

        let older = try put("[]", kind: ReportEngine.protectInstallerKind, stamp: "20260101T000000")
        let picked = ProtectAgentHealthLoader.baselineFiles(dataDir: dataDir)
        XCTAssertEqual(picked[ReportEngine.protectInstallerKind]?.lastPathComponent,
                       older.lastPathComponent)
    }

    func testTheDevicesListDatesMobileRowsFromTheMobileLoad() throws {
        let body = try functionBody(
            "Services/FleetDeviceStore.swift", "private nonisolated static func readJamfPro(")
        XCTAssertTrue(body.contains("mobile.inventoryDate"), body)

        let read = try put(
            #"[{"mobileDeviceId":"1","general":{"displayName":"iPad"}}]"#,
            kind: MobileFleetService.legacyInventoryKind, stamp: "20260101T000000")
        XCTAssertEqual(MobileFleetService.load(dataDir: dataDir).inventoryDate,
                       CloudStorage.snapshotTimestamp(of: read))
    }

    /// An older flat list's rows carry nothing the inventory reader keeps, so a newer legacy
    /// file that lists no device is picked: the devices still come from the list.
    func testMobileDevicesFromTheFlatListAreNotDatedByAnEmptyInventoryFile() throws {
        let list = try put(
            #"[{"id":"1","name":"iPad","type":"ios"}]"#,
            kind: MobileFleetService.deviceKind, stamp: "20260101T000000")
        try put("[]", kind: MobileFleetService.legacyInventoryKind, stamp: "20260305T060000")
        let snapshot = MobileFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.totalDevices, 1)
        XCTAssertEqual(snapshot.inventoryDate, CloudStorage.snapshotTimestamp(of: list))
        // The kind the cache-age gate on device matching looks at.
        XCTAssertEqual(snapshot.inventoryKind, MobileFleetService.deviceKind)
    }

    func testAPlantedNewerListIsUnreadableWhenTheOlderListSuppliesTheDevices() throws {
        try put(
            #"[{"id":"1","name":"iPad","type":"ios"}]"#,
            kind: MobileFleetService.deviceKind, stamp: "20260101T000000")
        try put("[]", kind: MobileFleetService.legacyInventoryKind, stamp: "20260305T060000")
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickOnceOutside_\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let kind = MobileFleetService.deviceKind
        try FileManager.default.createSymbolicLink(
            at: dataDir.appendingPathComponent("\(kind)/\(kind)_20260310T060000.json"),
            withDestinationURL: outside)
        let snapshot = MobileFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.totalDevices, 1)
        XCTAssertTrue(snapshot.inventoryUnreadable)
    }

    func testMobileRowsFromTheInventoryFileAreNotDatedByTheList() throws {
        try put(
            #"[{"id":"1","name":"iPad","type":"ios"}]"#,
            kind: MobileFleetService.deviceKind, stamp: "20260101T000000")
        let inventory = try put(
            #"[{"mobileDeviceId":"2","general":{"displayName":"Phone"}}]"#,
            kind: MobileFleetService.legacyInventoryKind, stamp: "20260305T060000")
        let snapshot = MobileFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.richDevices.count, 1)
        XCTAssertEqual(snapshot.rowsDate, CloudStorage.snapshotTimestamp(of: inventory))
    }

    func testTheDevicesListDatesSchoolDevicesFromTheSchoolLoad() throws {
        let body = try functionBody(
            "Services/FleetDeviceStore.swift", "private nonisolated static func readSchool(")
        XCTAssertTrue(body.contains("snapshot.devicesDate { facts.judgedAt"), body)

        let read = try put("[]", kind: SchoolFleetService.devicesKind, stamp: "20260101T000000")
        XCTAssertEqual(SchoolFleetService.load(dataDir: dataDir).devicesDate,
                       CloudStorage.snapshotTimestamp(of: read))
    }

    func testTheSecurityCloudLayerIsDatedFromTheRiskListRead() throws {
        let body = try functionBody(
            "Services/FleetDeviceStore.swift", "nonisolated static func readFacts(")
        XCTAssertTrue(body.contains("facts.layerStamps[.securityCloud] = risk.date"), body)

        let read = try put("[]", kind: ReportEngine.securityRiskKind, stamp: "20260101T000000")
        XCTAssertEqual(SecurityRiskRow.readDated(dataDir: dataDir).date,
                       CloudStorage.snapshotTimestamp(of: read))
    }
}
