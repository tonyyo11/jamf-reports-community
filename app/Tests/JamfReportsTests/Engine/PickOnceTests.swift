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
        XCTAssertEqual(snapshot.rowsDate, snapshot.inventoryDate)
        // The kind the cache-age gate on device matching looks at.
        XCTAssertEqual(snapshot.inventoryKind, MobileFleetService.deviceKind)
    }

    func testAPlantedNewerListIsUnreadableWhenTheOlderListSuppliesTheDevices() throws {
        try put(
            #"[{"id":"1","name":"iPad","type":"ios"}]"#,
            kind: MobileFleetService.deviceKind, stamp: "20260101T000000")
        try put("[]", kind: MobileFleetService.legacyInventoryKind, stamp: "20260305T060000")
        try plantLink(in: MobileFleetService.deviceKind, stamp: "20260310T060000")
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

    /// Every state of the two device lists, in either order. The guard for a merged list: a date
    /// comes from the file that supplied the devices, or from one read that held none.
    func testMobileDevicesAreDatedByTheFileThatSuppliedThem() throws {
        let states = ["rows", "empty", "unreadable", "absent"]
        let lists = [
            "rows": #"[{"id":"1","name":"iPad","type":"ios"}]"#, "empty": "[]", "unreadable": "{",
        ]
        let inventories = [
            "rows": #"[{"mobileDeviceId":"2","general":{"displayName":"Phone"}}]"#,
            "empty": "[]", "unreadable": "{",
        ]
        for listState in states {
            for inventoryState in states {
                for listIsNewer in [true, false] {
                    for kind in [
                        MobileFleetService.deviceKind, MobileFleetService.legacyInventoryKind,
                    ] {
                        try? FileManager.default.removeItem(
                            at: dataDir.appendingPathComponent(kind, isDirectory: true))
                    }
                    let list = try lists[listState].map {
                        try put($0, kind: MobileFleetService.deviceKind,
                                stamp: listIsNewer ? "20260305T000000" : "20260101T000000")
                    }
                    let inventory = try inventories[inventoryState].map {
                        try put($0, kind: MobileFleetService.legacyInventoryKind,
                                stamp: "20260201T000000")
                    }
                    var empties: [URL?] = [
                        inventoryState == "empty" ? inventory : nil,
                        listState == "empty" ? list : nil,
                    ]
                    if listIsNewer { empties.reverse() }
                    let supplier = inventoryState == "rows" ? inventory
                        : listState == "rows" ? list : empties.compactMap { $0 }.first
                    let date = supplier.flatMap { CloudStorage.snapshotTimestamp(of: $0) }
                    let snapshot = MobileFleetService.load(dataDir: dataDir, recordingFeed: false)
                    let fix = "list \(listState), inventory \(inventoryState), "
                        + "list newer \(listIsNewer): take the date from the read that supplied "
                        + "the rows (MobileFleetService.assemble); do not pick the file again"
                    XCTAssertEqual(snapshot.rowsDate, date, fix)
                    XCTAssertEqual(snapshot.inventoryDate, date, fix)
                }
            }
        }
    }

    func testAPlantedNewerInventoryFileIsUnreadableThoughTheListSuppliesTheDevices() throws {
        try put(
            #"[{"id":"1","name":"iPad","type":"ios"}]"#,
            kind: MobileFleetService.deviceKind, stamp: "20260101T000000")
        try put("[]", kind: MobileFleetService.legacyInventoryKind, stamp: "20260305T060000")
        try plantLink(in: MobileFleetService.legacyInventoryKind, stamp: "20260310T060000")
        let snapshot = MobileFleetService.load(dataDir: dataDir)
        XCTAssertEqual(snapshot.totalDevices, 1)
        XCTAssertTrue(snapshot.inventoryUnreadable)
    }

    /// A file that did not read dates no rows, whichever paths are handed in.
    func testAMobileFileThatDidNotReadDatesNoRows() throws {
        let device = #"[{"id":"1","name":"iPad","type":"ios"}]"#
        // The list's bytes, the inventory file's, and which of the two dates the rows.
        let cases: [(String, String, Int?)] = [
            ("[]", "{", 0), (device, "{", 0), ("{", "[]", 1), ("{", "{", nil),
        ]
        for (index, (listText, inventoryText, dating)) in cases.enumerated() {
            let files = [
                try put(listText, kind: MobileFleetService.deviceKind,
                        stamp: "2026010\(index + 1)T000000"),
                try put(inventoryText, kind: MobileFleetService.legacyInventoryKind,
                        stamp: "2026030\(index + 1)T060000"),
            ]
            let snapshot = MobileFleetService.load(
                listURL: files[0], inventoryURL: files[1], profilesURL: nil)
            XCTAssertEqual(
                snapshot.rowsDate,
                dating.flatMap { CloudStorage.snapshotTimestamp(of: files[$0]) }, "case \(index)")
        }
        // The app's own load picks no file it could not read.
        let list = try put("[]", kind: MobileFleetService.deviceKind, stamp: "20260401T000000")
        try put("{", kind: MobileFleetService.legacyInventoryKind, stamp: "20260501T000000")
        let loaded = MobileFleetService.load(dataDir: dataDir)
        XCTAssertEqual(loaded.rowsDate, CloudStorage.snapshotTimestamp(of: list))
        XCTAssertEqual(loaded.inventoryDate, loaded.rowsDate)
    }

    /// A newer file of `kind` that is a link out of its folder.
    private func plantLink(in kind: String, stamp: String) throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("PickOnceOutside_\(UUID().uuidString).json")
        try Data("[]".utf8).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(
            at: dataDir.appendingPathComponent("\(kind)/\(kind)_\(stamp).json"),
            withDestinationURL: outside)
    }

    func testDevicesWithNoDateAreNotDatedByTheProfilesFile() throws {
        let list = try put(#"[{"id":"1","name":"iPad","type":"ios"}]"#,
                           kind: MobileFleetService.deviceKind, stamp: "20990101T000000")
        let profiles = try put("[]", kind: "classic-ios-profiles", stamp: "20260620T000000")
        let undated = MobileFleetService.load(
            listURL: list, inventoryURL: nil, profilesURL: profiles)
        XCTAssertNil(undated.devicesDate)
        XCTAssertEqual(undated.cacheSource,
                       CacheSource.from(snapshotDate: nil, kind: MobileFleetService.deviceKind))
        let noDevices = MobileFleetService.load(
            listURL: nil, inventoryURL: nil, profilesURL: profiles)
        XCTAssertEqual(noDevices.devicesDate, CloudStorage.snapshotTimestamp(of: profiles))
    }

    /// The Audit card compares against a day before the devices' own, not the profiles'.
    func testTheAuditCardComparesAgainstADayBeforeTheDevicesDay() throws {
        let profile = "audit-card"
        setenv("JRC_TEST_WORKSPACES_ROOT", dataDir.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let data = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        func save(_ json: String, _ kind: String, _ stamp: String) throws {
            let folder = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(json.utf8).write(
                to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        for (day, stale) in [("2026-06-01", 0), ("2026-06-10", 1)] {
            let summary = ReportEngine.mobileOnlySummary(
                date: day, mobileDeviceCount: 1,
                mobile: MobileSummary(managed: 1, unmanaged: 0, stale: stale),
                collectionSources: nil, collectedByHost: nil)
            try JSONEncoder().encode(summary).write(
                to: summaries.appendingPathComponent("summary_\(day).json"))
        }
        let row = #"[{"mobileDeviceId":"1","general":{"displayName":"Phone","#
            + #""lastInventoryUpdateDate":"2026-01-01T00:00:00Z"}}]"#
        try save(row, MobileFleetService.legacyInventoryKind, "20260610T000000")
        try save("[]", "classic-ios-profiles", "20260620T000000")
        let changes = {
            mobileDevicesFindings(profile: profile, staleDays: 30, now: Date())
                .findings.compactMap(\.change)
        }
        XCTAssertEqual(changes(), ["1 more than on Jun 1"])

        // A stamp past the trusted limit gives the devices no day, so there is no comparison.
        try FileManager.default.removeItem(
            at: data.appendingPathComponent(MobileFleetService.legacyInventoryKind))
        try save(row, MobileFleetService.legacyInventoryKind, "20990101T000000")
        XCTAssertEqual(changes(), [])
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
