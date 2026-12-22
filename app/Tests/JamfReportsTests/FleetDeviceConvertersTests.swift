import XCTest
@testable import JamfReports

final class FleetDeviceConvertersTests: XCTestCase {
    private let collected = Date(timeIntervalSince1970: 1_800_000_000)

    private func mac(
        _ id: String, udid: String? = nil, serial: String = ""
    ) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "test")
        record.jamfID = id
        record.udid = udid
        record.serial = serial
        return record
    }

    private func protectRow(uuid: String?, serial: String?) throws -> ProtectComputerRow {
        var object: [String: Any] = ["hostname": "host", "connectionStatus": "Connected"]
        object["uuid"] = uuid
        object["serial"] = serial
        let data = try JSONSerialization.data(withJSONObject: [object])
        return try XCTUnwrap(JSONDecoder().decode([ProtectComputerRow].self, from: data).first)
    }

    func testAMacKeepsAbsentReadingsAbsent() {
        var record = mac("7", udid: "ABC-1")
        record.fileVault = ""
        record.managedState = "true"
        record.inventoryDate = collected
        let device = FleetDeviceConverters.device(
            mac: record, collected: collected, policy: .default, patchCollected: false)
        XCTAssertEqual(device.key, "udid:abc-1")
        XCTAssertEqual(device.readings[.fileVault], .notReported, "blank is not off")
        XCTAssertEqual(device.readings[.managed], .value(FleetDevice.on))
        XCTAssertEqual(device.readings[.patchFailures], .notCollected(.neverCollected),
                       "no patch snapshot is not zero failures")
        XCTAssertEqual(device.lastContact, LastContact(date: collected, kind: .inventory))
        XCTAssertEqual(FleetDeviceConverters.key(mac: mac("9")), "id:jamfProComputer:9")
    }

    /// Jamf Pro numbers computers and mobile devices apart, so a Mac with no UDID and a mobile
    /// row with none can share a server ID; their keys must not.
    func testServerIDKeysNameTheirSource() throws {
        let macKey = FleetDeviceConverters.key(mac: mac("12"))
        let row = try JSONDecoder().decode(
            MobileDeviceListRow.self, from: Data(#"{"id":"12","name":"iPad"}"#.utf8))
        let rowKey = FleetDeviceConverters.device(mobileRow: row, collected: collected).key
        let item = try JSONDecoder().decode(
            MobileDeviceInventoryItem.self, from: Data(#"{"mobileDeviceId":"12"}"#.utf8))
        let itemKey = FleetDeviceConverters.device(
            mobile: item, listRow: nil, collected: collected,
            context: MobileFinding.Context(staleDays: 30, now: collected), sites: [:]).device.key
        XCTAssertNotEqual(macKey, rowKey)
        XCTAssertEqual(rowKey, itemKey, "the light and rich rows of one device share a key")
        let school = SchoolFleetService.Device(
            id: "12", name: "iPad", serial: "", model: "iPad", os: "iPadOS 18", isManaged: true,
            isSupervised: true, lastCheckin: nil, inTrash: false)
        let schoolKey = FleetDeviceConverters.device(
            school: school, collected: collected, detail: nil, detailFailedAt: nil,
            location: nil).key
        XCTAssertEqual(Set([macKey, rowKey, schoolKey]).count, 3)
    }

    func testAMobileDeviceReportsOnlyWhatItCarries() throws {
        let json = #"{"mobileDeviceId":"5","general":{"udid":"UD-5","displayName":"Cart 1"}}"#
        let item = try JSONDecoder().decode(MobileDeviceInventoryItem.self, from: Data(json.utf8))
        let context = MobileFinding.Context(staleDays: 30, now: collected)
        let converted = FleetDeviceConverters.device(
            mobile: item, listRow: nil, collected: collected, context: context, sites: [:])
        XCTAssertEqual(converted.device.key, "udid:ud-5")
        XCTAssertEqual(converted.device.readings[.passcode], .notReported)
        XCTAssertEqual(converted.device.readings[.jailbreak], .notReported)
        XCTAssertFalse(converted.findings.contains(.stale), "stale is the store's verdict")
    }

    func testSchoolScanReadingsSayWhyTheyAreMissing() {
        let device = SchoolFleetService.Device(
            id: "1", name: "iPad", serial: "S1", model: "iPad", os: "iPadOS 18.1",
            isManaged: nil, isSupervised: true, lastCheckin: nil, inTrash: false, udid: "U1")
        func convert(_ detail: SchoolDeviceDetail?, failed: Date? = nil) -> FleetDevice {
            FleetDeviceConverters.device(
                school: device, collected: collected, detail: detail, detailFailedAt: failed,
                location: "North")
        }
        XCTAssertEqual(convert(nil).readings[.battery], .notCollected(.neverCollected))
        XCTAssertEqual(convert(nil, failed: collected).readings[.battery],
                       .notCollected(.collectFailed(collected)))
        let scanned = convert(SchoolDeviceDetail(
            rows: ["u1": .init(enrollType: "dep", battery: 80)], date: collected))
        XCTAssertEqual(scanned.readings[.battery], .value("80"))
        XCTAssertEqual(scanned.readings[.capacity], .notReported)
        XCTAssertEqual(scanned.readings[.managed], .notReported)
        XCTAssertEqual(scanned.platform, .iPadOS)
        XCTAssertEqual(scanned.osVersion, "18.1")
        XCTAssertEqual(scanned.groups.location, "North")
    }

    func testProtectPairsTakeTheFirstClaimAndFillTheMatchedMac() throws {
        let rows = [
            try protectRow(uuid: "AAA", serial: nil),
            try protectRow(uuid: nil, serial: "S-A"),
            try protectRow(uuid: "ZZZ", serial: nil),
        ]
        let records = [mac("1", udid: "AAA", serial: "S-A"), mac("2", udid: "BBB")]
        let correlation = ProtectProCorrelation.build(protect: rows, pro: records)
        XCTAssertEqual(correlation.pairs.map(\.recordIndex), [0])
        XCTAssertEqual(correlation.pairs.map(\.protectIndex), [0])

        var devices = records.map {
            FleetDeviceConverters.device(
                mac: $0, collected: collected, policy: .default, patchCollected: true)
        }
        FleetDeviceConverters.attachProtect(&devices, correlation: correlation, health: nil)
        XCTAssertEqual(devices[0].readings[.protectConnection], .value("Connected"))
        XCTAssertEqual(devices[1].readings[.protectConnection], .notReported)
        XCTAssertNil(devices[1].protect)

        FleetDeviceConverters.attachProtect(
            &devices, correlation: nil, health: nil, missing: .unreadable("bad file"))
        XCTAssertEqual(devices[1].readings[.protectConnection],
                       .notCollected(.unreadable("bad file")), "the store's reason, passed in")
    }

    /// The function the Computers screen and the store share matches by serial, Jamf ID or
    /// name, lowercased, and gives nothing without a lookup.
    func testTheSharedAgentCheck() {
        var record = mac("42", serial: "C02X")
        record.name = "Lab Mac"
        let check = { (lookup: [String: String]) in
            RiskScoringService.agentCheck(for: record, lookup: lookup, connectedValue: "Yes")
        }
        XCTAssertEqual(check(["c02x": "Yes"])?.value, "Yes")
        XCTAssertEqual(check(["42": "No"])?.value, "No")
        XCTAssertEqual(check(["lab mac": "No"])?.value, "No")
        XCTAssertNil(check([:]))
        XCTAssertNil(check(["other": "Yes"]))
        let agents = [ConfigSecurityAgent(name: "A", column: " ", connectedValue: "x"),
                      ConfigSecurityAgent(name: "B", column: "EDR", connectedValue: "y")]
        XCTAssertEqual(RiskScoringService.configuredAgent(agents)?.name, "B")
    }

    func testATakenKeyGainsACount() {
        var seen = Set<String>()
        XCTAssertEqual(FleetDevice.unique("id:jamfProMobile:", in: &seen), "id:jamfProMobile:")
        XCTAssertEqual(FleetDevice.unique("id:jamfProMobile:", in: &seen), "id:jamfProMobile:#2")
        XCTAssertEqual(FleetDevice.unique("id:jamfProMobile:", in: &seen), "id:jamfProMobile:#3")
        XCTAssertEqual(FleetDevice.unique("serial:abc", in: &seen), "serial:abc")
    }

    func testSchoolSerialsListedTwiceStayTwoDevices() {
        let device = { (id: String, serial: String) in
            SchoolFleetService.Device(
                id: id, name: "iPad", serial: serial, model: "iPad", os: "iPadOS 18",
                isManaged: true, isSupervised: true, lastCheckin: nil, inTrash: false)
        }
        var snapshot = SchoolFleetService.Snapshot()
        snapshot.devices = [device("1", "ABC"), device("2", "abc")]
        let keys = FleetDeviceStore.schoolDevices(snapshot, locations: [:]).map(\.key)
        XCTAssertEqual(keys, ["serial:abc", "serial:abc#2"])
    }

    /// jamf-cli's flat list shape carries name, serial and model at the top level.
    func testAMobileListRowInTheFlatShapeKeepsItsIdentity() throws {
        let row = try JSONDecoder().decode(MobileDeviceListRow.self, from: Data("""
            {"id":"1","name":"Device 83","serialNumber":"CA44FE1260A3","model":"iPhone 5 (CDMA)"}
            """.utf8))
        let device = FleetDeviceConverters.device(mobileRow: row, collected: collected)
        XCTAssertEqual(device.sourceID, "1")
        XCTAssertEqual(device.name, "Device 83")
        XCTAssertEqual(device.serial, "CA44FE1260A3")
        XCTAssertEqual(device.model, "iPhone 5 (CDMA)")
        XCTAssertEqual(device.source, .jamfProMobile)
    }
}
