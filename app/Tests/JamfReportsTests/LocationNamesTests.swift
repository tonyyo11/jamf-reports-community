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

    func testAMobileSiteIDDecodes() throws {
        let general = try JSONDecoder().decode(
            MobileDeviceGeneral.self, from: Data(#"{"displayName":"iPad","siteId":12}"#.utf8))
        XCTAssertEqual(general.siteId, "12")
        XCTAssertEqual(general.displayName, "iPad")
        let none = try JSONDecoder().decode(MobileDeviceGeneral.self, from: Data("{}".utf8))
        XCTAssertNil(none.siteId)
    }
}
