import XCTest
@testable import JamfReports

final class DDMDeviceStatusServiceTests: XCTestCase {

    private func write(_ records: [DDMDeviceStatusRecord]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ddm-dev-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("ddm-device-status_20260904T120000.json")
        try JSONEncoder().encode(records).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return url
    }

    private func rec(_ id: String, reported: Bool = true,
                     decl: [(String, Bool?, Bool?)] = [],
                     pending: String? = nil, failure: String? = nil) -> DDMDeviceStatusRecord {
        .init(deviceId: id, name: "Mac-\(id)", managementId: "m-\(id)",
              osVersion: "27.0",
              reportDate: "2026-09-04T07:00:00.000", ddmReported: reported,
              declarations: decl.map { .init(identifier: $0.0, active: $0.1, valid: $0.2) },
              softwareUpdate: .init(pendingOSVersion: pending, installState: nil,
                                    failureReason: failure))
    }

    func testNilURLIsNotDetected() {
        let s = DDMDeviceStatusService.load(url: nil)
        XCTAssertFalse(s.isDetected); XCTAssertFalse(s.readFailed); XCTAssertTrue(s.records.isEmpty)
    }

    func testGarbageFileIsUnreadable() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ddm-bad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("ddm-device-status_20260904T120000.json")
        try Data("nope".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let s = DDMDeviceStatusService.load(url: url)
        XCTAssertTrue(s.readFailed); XCTAssertFalse(s.isDetected)
    }

    func testIdentifierCountsIncludingMixedRule() throws {
        // A: active on 1, inactive on 2 → mixed? No: mixed is SAME device both states.
        // B: on device 3 twice — once active, once inactive → mixed 1.
        // C: invalid on 1.
        let url = try write([
            rec("1", decl: [("A", true, true), ("C", true, false)]),
            rec("2", decl: [("A", false, true)]),
            rec("3", decl: [("B", true, true), ("B", false, true)]),
            rec("4", reported: false),
        ])
        let s = DDMDeviceStatusService.load(url: url)
        XCTAssertTrue(s.isDetected)
        XCTAssertEqual(s.ddmReportedCount, 3)
        let a = try XCTUnwrap(s.byIdentifier.first { $0.identifier == "A" })
        XCTAssertEqual(a.active, 1); XCTAssertEqual(a.inactive, 1); XCTAssertEqual(a.mixed, 0)
        let b = try XCTUnwrap(s.byIdentifier.first { $0.identifier == "B" })
        XCTAssertEqual(b.mixed, 1); XCTAssertEqual(b.active, 0); XCTAssertEqual(b.inactive, 0)
        let c = try XCTUnwrap(s.byIdentifier.first { $0.identifier == "C" })
        XCTAssertEqual(c.invalid, 1)
        // failing = invalid device-declarations only; inactive and mixed are states
        XCTAssertEqual(s.failingDeclarationCount, 1)
        XCTAssertEqual(s.byIdentifier.map(\.identifier), ["C", "A", "B"],
                       "the failure first, then A on two devices, then B by name")
    }

    func testIdentifierOrderIsAffectedDevicesThenTotalDevicesThenName() throws {
        // X fails on 2 of 2 devices; Y fails on 1 of 3; Z fails on 1 of 1; W is healthy on 3.
        let url = try write([
            rec("1", decl: [("X", true, false), ("Y", true, false), ("Z", false, true),
                            ("W", true, true)]),
            rec("2", decl: [("X", false, true), ("Y", true, true), ("W", true, true)]),
            rec("3", decl: [("Y", true, true), ("W", true, true)]),
        ])
        let s = DDMDeviceStatusService.load(url: url)
        XCTAssertEqual(s.byIdentifier.map(\.identifier), ["X", "Y", "Z", "W"])
        XCTAssertEqual(s.byIdentifier.map(\.deviceCount), [2, 3, 1, 3])
        XCTAssertEqual(s.failingDeclarationCount, 2, "counts invalid device-declaration pairs")
    }

    func testIdentifierOverviewCollapsesOnlyHealthySingleDeviceIdentifiers() throws {
        let url = try write([
            rec("1", decl: [("shared", true, true), ("bad-single", true, false),
                            ("q-b", true, true), ("off-single", false, nil)]),
            rec("2", decl: [("shared", true, true), ("q-a", true, true)]),
        ])
        let o = DDMDeviceStatusService.load(url: url).identifierOverview
        XCTAssertEqual(o.notable.map(\.identifier), ["bad-single", "off-single", "shared"],
                       "an inactive single-device identifier stays visible, after the failure")
        XCTAssertEqual(o.quietSingles.map(\.identifier), ["q-a", "q-b"])
        XCTAssertEqual(o.totalCount, 5)
        XCTAssertEqual(o.withFailuresCount, 1)
        XCTAssertEqual(o.notable.first { $0.identifier == "off-single" }?.failures, 0)
    }

    func testPluralisedCountText() {
        XCTAssertEqual(DDMBlueprintView.quietSinglesText(1),
                       "1 identifier appears on one device and is healthy")
        XCTAssertEqual(DDMBlueprintView.quietSinglesText(2204),
                       "2204 identifiers appear on one device each and are healthy")
        XCTAssertEqual(DDMBlueprintView.identifiersSummary(total: 1, withFailures: 0),
                       "1 identifier, 0 with invalid declarations")
    }

    func testSoftwareUpdateAggregation() throws {
        let url = try write([
            rec("1", pending: "27.1"), rec("2", pending: "27.1"), rec("3", pending: "27.0.1"),
            rec("4", failure: "Insufficient space"), rec("5", failure: "Insufficient space"),
        ])
        let s = DDMDeviceStatusService.load(url: url)
        XCTAssertEqual(s.pendingVersions.map(\.version), ["27.1", "27.0.1"])
        XCTAssertEqual(s.pendingVersions.first?.devices.map(\.id), ["1", "2"])
        XCTAssertEqual(s.failureReasons.first?.reason, "Insufficient space")
        XCTAssertEqual(s.failureReasons.first?.devices.count, 2)
        XCTAssertEqual(s.record(forDeviceId: "3")?.softwareUpdate.pendingOSVersion, "27.0.1")
        XCTAssertNil(s.record(forDeviceId: "99"))
    }

    /// What the screen draws is built once from the rows: the groups with their Mac counts, the
    /// failures and the two update lists.
    func testTheAggregatesCarryWhatTheScreenDraws() throws {
        let first = "Blueprint_00000000-0000-0000-0000-000000000000_s1_c1_sys_act1"
        let second = "Blueprint_00000000-0000-0000-0000-000000000000_s1_c2_sys_act1"
        let url = try write([
            rec("1", decl: [(first, true, true), (second, true, false)], pending: "27.1"),
            rec("2", decl: [(first, true, true)], failure: "Insufficient space"),
        ])
        let made = DDMDeviceStatusService.load(url: url).aggregates
        XCTAssertEqual(made.failingDeclarationCount, 1)
        XCTAssertEqual(made.overview.totalCount, 2)
        XCTAssertEqual(made.groups.map(\.deviceCount), [2], "one blueprint row over both Macs")
        XCTAssertEqual(made.groups.first?.entries.map(\.identifier), [second, first])
        XCTAssertEqual(made.pendingVersions.map(\.version), ["27.1"])
        XCTAssertEqual(made.failureReasons.map(\.reason), ["Insufficient space"])
    }

    /// The scan writes a row per `computers` entry, so a device listed twice arrives twice.
    /// It is one device, counted once in the reported count and per identifier.
    func testDuplicateDeviceRowsCountOnce() throws {
        let url = try write([
            rec("1", decl: [("A", true, true)]),
            rec("1", decl: [("A", true, true)]),
        ])
        let s = DDMDeviceStatusService.load(url: url)
        XCTAssertEqual(s.records.count, 1)
        XCTAssertEqual(s.ddmReportedCount, 1)
        let a = try XCTUnwrap(s.byIdentifier.first { $0.identifier == "A" })
        XCTAssertEqual(a.active, 1)
        XCTAssertEqual(a.devices.map(\.id), ["1"])
    }

    func testSourceDatesComeFromTheFilenameStamp() throws {
        let url = try write([rec("1")])
        let s = DDMDeviceStatusService.load(url: url)
        XCTAssertNotNil(s.snapshotDate)
        XCTAssertEqual(s.sourceDates.keys.sorted(), ["ddm-device-status"])
    }

    func testFleetDDMCountsReadsComputers() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ddm-computers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("computers_20260904T120000.json")
        let json = """
        [{"id":"1","general":{
             "name":"A","managementId":"m1","declarativeDeviceManagementEnabled":true}},
         {"id":"2","general":{
             "name":"B","managementId":"m2","declarativeDeviceManagementEnabled":false}},
         {"id":"3","general":{"name":"C","managementId":"m3"}}]
        """
        try Data(json.utf8).write(to: url)
        let counts = try XCTUnwrap(DDMDeviceStatusService.fleetDDMCounts(computersURL: url))
        XCTAssertEqual(counts.enabled, 1)
        XCTAssertEqual(counts.total, 3)
        XCTAssertEqual(DDMDeviceStatusService.fleetDDMCounts(computersURL: nil)?.total, 0)
    }

    /// A link where a kind folder should be is a read that did not happen: it is not "no scan
    /// yet" and not "0 of 0 Macs".
    func testALinkedKindFolderIsUnreadableNotEmpty() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ddm-link-\(UUID().uuidString)")
        let real = root.appendingPathComponent("real", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try fm.createSymbolicLink(
            at: data.appendingPathComponent("ddm-device-status"), withDestinationURL: real)
        try fm.createSymbolicLink(
            at: data.appendingPathComponent("computers"), withDestinationURL: real)
        let scan = DDMDeviceStatusService.load(dataDir: data)
        XCTAssertTrue(scan.readFailed)
        XCTAssertFalse(scan.isDetected)
        XCTAssertNil(DDMDeviceStatusService.fleetDDMCounts(dataDir: data))
        // Nothing there at all is a folder never collected into.
        let bare = root.appendingPathComponent("bare", isDirectory: true)
        try fm.createDirectory(at: bare, withIntermediateDirectories: true)
        XCTAssertFalse(DDMDeviceStatusService.load(dataDir: bare).readFailed)
        XCTAssertEqual(DDMDeviceStatusService.fleetDDMCounts(dataDir: bare)?.total, 0)
    }

    /// The header's Reported and failure figures: none for a scan that could not be read or was
    /// never collected, with a sentence for the second (the first has its banner).
    func testTheHeaderShowsNoScanFiguresForAnUnreadableScan() {
        let none = DDMBlueprintView.deviceCounts(.unreadable)
        XCTAssertNil(none.reported)
        XCTAssertNil(none.failing)
        let absent = DDMBlueprintView.deviceCounts(.empty)
        XCTAssertNil(absent.reported, "no scan is not zero Macs reported")
        XCTAssertNil(absent.failing, "no scan is not zero failures")
        XCTAssertNotNil(DDMBlueprintView.deviceScanNote(.empty))
        XCTAssertNil(DDMBlueprintView.deviceScanNote(.unreadable))
        let read = DDMDeviceStatusService.Snapshot(
            records: [rec("1"), rec("2", reported: false),
                      rec("3", decl: [("com.example.broken", true, false)])],
            isDetected: true, readFailed: false, snapshotDate: nil, sourceDates: [:])
        let counts = DDMBlueprintView.deviceCounts(read)
        XCTAssertEqual(counts.reported, 2)
        XCTAssertEqual(counts.failing, 1, "an invalid declaration is a failure the header counts")
        XCTAssertNil(DDMBlueprintView.deviceScanNote(read))
    }

    /// The two inventory counts are dashes when the computers file could not be read, and the page
    /// says so beside them; counted zeros need no note.
    func testAnUnreadableInventoryIsSaidBesideItsDashes() {
        XCTAssertNotNil(DDMBlueprintView.inventoryCountsNote(nil))
        XCTAssertNil(DDMBlueprintView.inventoryCountsNote((enabled: 0, total: 0)))
        XCTAssertNil(DDMBlueprintView.inventoryCountsNote((enabled: 2, total: 9)))
    }

    /// The unreadable card offers the Scan-tier collect only where collecting helps: a damaged
    /// per-device scan (no blueprint failure) is repaired by collecting it again; a blueprint
    /// failure is not the scan's, so it offers none.
    func testTheUnreadableCardOffersTheCollectCommandForAScanFailure() throws {
        let commands = DDMBlueprintView.unreadableCommands(for: nil, profile: "acme")
        XCTAssertEqual(commands.count, 1)
        let command = try XCTUnwrap(commands.first)
        XCTAssertTrue(command.contains("collect"), command)
        XCTAssertTrue(command.contains("acme"), command)
        XCTAssertTrue(command.contains("--tiers") && command.contains("scan"), command)
        XCTAssertEqual(
            DDMBlueprintView.unreadableCommands(for: .damaged("ddm-status_2026-12-20.json"),
                                                profile: "acme"), [])
    }

    /// A scan that ran and found nothing is a result, so its zeros stand.
    func testAScanThatFoundNothingStillShowsItsZeros() {
        let none = DDMDeviceStatusService.Snapshot(
            records: [], isDetected: true, readFailed: false, snapshotDate: nil, sourceDates: [:])
        XCTAssertEqual(DDMBlueprintView.deviceCounts(none).reported, 0)
        XCTAssertEqual(DDMBlueprintView.deviceCounts(none).failing, 0)
    }

    /// A damaged per-device file is repaired by collecting again, so its card offers Data Sources;
    /// a blueprint failure the app cannot repair by collecting offers nothing.
    func testTheUnreadableCardOffersDataSourcesOnlyWhereCollectingHelps() {
        XCTAssertEqual(DDMBlueprintView.unreadableRemedy(for: nil), .sources)
        XCTAssertEqual(DDMBlueprintView.unreadableRemedy(for: .damaged("x.json")), .sources)
        XCTAssertNil(DDMBlueprintView.unreadableRemedy(for: .folderNotUsed))
    }

    func testABlueprintsDeclarationsCollapseIntoOneGroupAtItsFirstPlace() {
        func entry(_ id: String, invalid: Int = 0, device: String = "A") -> DDMDeviceStatusService.IdentifierSummary {
            .init(identifier: id, active: 0, inactive: 1, invalid: invalid, mixed: 0,
                  devices: [DeviceRef(id: device, name: device)])
        }
        let one = "Blueprint_da4b0871-bd12-48dd-8a5d-365f78babf08"
        let lone = "Blueprint_9c1fd946-9357-4890-aeb3-90dd77f8fd6a_s1_c1_sys_act1"
        let groups = DDMDeviceStatusService.grouped([
            entry("\(one)_s1_c1_sys_act1", invalid: 1), entry("926ec3ad-0dc2-4257-8ac5-d48cea3b10db"),
            entry("\(one)_s1_c1_sys_act2", device: "B"), entry(lone),
        ])
        XCTAssertEqual(groups.map(\.id), [one, "926ec3ad-0dc2-4257-8ac5-d48cea3b10db", lone])
        XCTAssertEqual(groups[0].entries.count, 2)
        XCTAssertEqual(groups[0].deviceCount, 2)
        XCTAssertEqual(groups[0].invalid, 1)
        XCTAssertFalse(groups[2].isBlueprint, "a blueprint with one declaration stays a plain row")
    }
}
