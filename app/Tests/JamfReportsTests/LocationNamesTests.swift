import XCTest
@testable import JamfReports

final class LocationNamesTests: XCTestCase {
    func testIDsResolveToNamesAndUnknownIDsStayNil() {
        let departments = LocationNames.idToName([
            ["id": 1, "name": "Finance"], ["id": "2", "name": ""], ["name": "No ID"],
        ])
        XCTAssertEqual(departments, ["1": "Finance"],
                       "a numeric ID matches; empty names are skipped")
        let names = LocationNames.resolve(
            departmentID: "1", buildingID: "9", departments: departments, buildings: ["3": "HQ"])
        XCTAssertEqual(names.department, "Finance")
        XCTAssertNil(names.building)
        XCTAssertEqual(LocationNames.siteName(id: "4", sites: ["4": "East"]), "East")
        XCTAssertNil(LocationNames.siteName(id: nil, sites: ["4": "East"]))
    }

    func testAMacRecordGetsItsDepartmentAndBuildingNames() throws {
        let json = #"""
        {"id":"7","general":{"name":"Mac"},
         "userAndLocation":{"departmentId":"1","buildingId":"3"}}
        """#
        let computer = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let record = DeviceInventoryService.recordFromComputer(
            try XCTUnwrap(computer), source: "test", locations: .init(
                departments: ["1": "Finance"], buildings: ["3": "HQ"]))
        XCTAssertEqual(record.department, "Finance")
        XCTAssertEqual(record.building, "HQ")
        let bare = DeviceInventoryService.recordFromComputer(
            try XCTUnwrap(computer), source: "test")
        XCTAssertEqual(bare.department, "", "no names loaded leaves the field as it was")
    }

    // MARK: an unreadable names file is reported, a missing one is not

    private func namesFolder(_ files: [String: String]) throws -> (root: URL, data: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("locnames-\(UUID().uuidString)", isDirectory: true)
        let data = base.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        for (name, text) in files {
            try Data(text.utf8).write(to: data.appendingPathComponent(name))
        }
        let root = base.resolvingSymlinksInPath()
        return (root, root.appendingPathComponent("jamf-cli-data", isDirectory: true))
    }

    func testAnUnreadableNamesFileAddsItsWarningAndTheOthersStillLoad() throws {
        let folder = try namesFolder([
            "departments.json": "not json",
            "buildings.json": #"[{"id":3,"name":"HQ"}]"#,
        ])
        var warnings: [String] = []
        let maps = LocationNames.load(dataDir: folder.data, root: folder.root, warnings: &warnings)
        XCTAssertEqual(maps.buildings, ["3": "HQ"])
        XCTAssertEqual(maps.departments, [:], "unreadable: no names")
        XCTAssertEqual(maps.sites, [:], "absent: no names")
        XCTAssertEqual(warnings.count, 1, "only the unreadable file says anything: \(warnings)")
        XCTAssertTrue(warnings[0].contains("departments.json"), warnings[0])
    }

    func testNoNamesFilesAddNoWarning() throws {
        let folder = try namesFolder([:])
        var warnings: [String] = []
        let maps = LocationNames.load(dataDir: folder.data, root: folder.root, warnings: &warnings)
        XCTAssertEqual(maps, .empty)
        XCTAssertEqual(warnings, [], "nothing collected is not a read failure")
    }

    func testTheInventoryReportsAnUnreadableNamesFileAmongItsWarnings() throws {
        let fixture = try FleetScopeWorkspace(profile: "locnameswarn", test: self)
        try fixture.install()
        let sites = fixture.dataDir.appendingPathComponent("sites", isDirectory: true)
        try FileManager.default.createDirectory(at: sites, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: sites.appendingPathComponent("sites_20261217-110000.json"))
        let inventory = DeviceInventoryService.load(profile: "locnameswarn", demoMode: false)
        XCTAssertEqual(
            inventory.warnings.filter { $0.contains("sites_20261217-110000.json") }.count, 1,
            "\(inventory.warnings)")
        XCTAssertTrue(inventory.unreadable.isEmpty, "the computers file read fine")
        XCTAssertFalse(inventory.devices.isEmpty)
    }

    func testAMobileSiteIDDecodes() throws {
        let general = try JSONDecoder().decode(
            MobileDeviceGeneral.self, from: Data(#"{"displayName":"iPad","siteId":12}"#.utf8))
        XCTAssertEqual(general.siteId, "12")
        XCTAssertEqual(general.displayName, "iPad")
        let none = try JSONDecoder().decode(MobileDeviceGeneral.self, from: Data("{}".utf8))
        XCTAssertNil(none.siteId)
    }
}
