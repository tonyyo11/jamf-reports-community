import Foundation
import XCTest
@testable import JamfReports

final class SummaryDeviceMapsTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let iso = ISO8601DateFormatter()

    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    /// The captured `computers-v4` rows; the fixture has no `operatingSystem`, so a test that
    /// needs a version sets it on the record.
    private func fixtureRecords() throws -> [DeviceInventoryRecord] {
        let url = TestFixtures.dir("jamf-cli-data/computers-v4/computers-v4.json")
        let parsed = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(parsed as? [[String: Any]]).map {
            DeviceInventoryService.recordFromComputer($0, source: "computers-v4.json", now: now)
        }
    }

    private func mobileItems() throws -> [MobileDeviceInventoryItem] {
        let url = TestFixtures.dir(
            "jamf-cli-data-mobile-sections/mobile-devices-list/"
                + "mobile-devices-list_2026-10-02T120000000000.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([MobileDeviceInventoryItem].self, from: data)
    }

    func testModelFamilies() {
        let cases = [
            ("MacBook Air (M2, 2022)", "MacBook Air"),
            ("MacBook Pro (14-inch, 2023)", "MacBook Pro"),
            ("MacBook (Retina)", "MacBook"), ("Mac mini (M2, 2023)", "Mac mini"),
            ("iMac Pro (2017)", "iMac"), ("Mac Pro (2019)", "Mac Pro"),
            ("Mac Studio (2022)", "Mac Studio"), ("Mac14,13", "Other"),
        ]
        for (name, family) in cases { XCTAssertEqual(SummaryDeviceMaps.modelFamily(name), family) }
        XCTAssertNil(SummaryDeviceMaps.modelFamily(nil))
        XCTAssertNil(SummaryDeviceMaps.modelFamily("  "))
    }

    func testOSMajorKey() {
        let key = SummaryDeviceMaps.osMajorKey
        XCTAssertEqual(key("macOS", "26.6.2"), "macOS 26")
        XCTAssertEqual(key("iOS", "7.1.2"), "iOS 7")
        XCTAssertNil(key("macOS", ""))
        XCTAssertNil(key("macOS", nil))
        XCTAssertNil(key("macOS", "beta"))
    }

    func testComputersFromFixture() throws {
        var records = try fixtureRecords()
        records[0].osVersion = "26.1"
        records[1].osVersion = "26.0.1"
        let result = SummaryDeviceMaps.computers(records, rule: StaleRule(days: 30), now: now)
        XCTAssertEqual(result.osMajor, ["macOS 26": 2])
        XCTAssertEqual(result.modelFamily, ["MacBook Air": 1, "MacBook Pro": 1, "Mac mini": 1])
        XCTAssertNotNil(result.lastSeen)
    }

    func testNoModelTextIsLeftOutAndAnIdentifierIsOther() throws {
        var record = try XCTUnwrap(fixtureRecords().first)
        record.marketingModel = ""
        var identifier = record
        identifier.marketingModel = "Mac14,13"
        let rule = StaleRule(days: 30)
        XCTAssertTrue(SummaryDeviceMaps.computers([record], rule: rule, now: now)
            .modelFamily.isEmpty, "all-empty tallies nothing")
        XCTAssertEqual(SummaryDeviceMaps.computers([record, identifier], rule: rule, now: now)
            .modelFamily, ["Other": 1])
        let fields = SummaryDeviceMaps.jamfPro(
            computersData: nil, mobileData: nil, rule: rule, now: now)
        XCTAssertNil(fields.modelFamily)
    }

    func testOSMajorKeyTakesAsciiDigitsOnly() {
        XCTAssertEqual(SummaryDeviceMaps.osMajorKey(platform: "macOS", version: "26.1"), "macOS 26")
        XCTAssertNil(SummaryDeviceMaps.osMajorKey(platform: "macOS", version: "٢٦.1"))
        XCTAssertNil(SummaryDeviceMaps.osMajorKey(
            platform: "macOS", version: "99999999999999999999.1"))
    }

    func testOneMalformedMobileRowDoesNotLoseTheRest() throws {
        let json = #"[{"deviceType":"iOS","general":{"osVersion":"18.1"}},"junk",{"deviceType":7},"#
            + #"{"deviceType":"iOS","general":{"osVersion":"18.2"}}]"#
        let fields = SummaryDeviceMaps.jamfPro(
            computersData: nil, mobileData: Data(json.utf8), rule: StaleRule(days: 30), now: now)
        XCTAssertEqual(fields.osMajor, ["iOS 18": 2])
    }

    func testComputerBucketEdgesAndNever() throws {
        var template = try XCTUnwrap(fixtureRecords().first)
        template.inventoryDate = nil
        template.contactDate = nil
        template.daysSinceContact = nil
        func record(_ checkIn: Date?) -> DeviceInventoryRecord {
            var copy = template
            copy.checkInDate = checkIn
            return copy
        }
        let records = [
            record(ago(0.5)), record(ago(1)), record(ago(6.9)), record(ago(7)), record(ago(40)),
            record(nil),
        ]
        let counts = SummaryDeviceMaps.computers(records, rule: StaleRule(days: 30), now: now)
            .lastSeen
        XCTAssertEqual(counts?.underOneDay, 1)
        XCTAssertEqual(counts?.underSevenDays, 2)
        XCTAssertEqual(counts?.sevenDaysOrMore, 2)
        XCTAssertEqual(counts?.never, 1)
    }

    func testNoDevicesGivesNilMaps() {
        let result = SummaryDeviceMaps.computers([], rule: StaleRule(days: 30), now: now)
        XCTAssertTrue(result.osMajor.isEmpty)
        XCTAssertNil(result.lastSeen)
        let fields = SummaryDeviceMaps.jamfPro(
            computersData: nil, mobileData: nil, rule: StaleRule(days: 30), now: now)
        XCTAssertEqual(fields, SummaryDeviceMaps.Fields())
        XCTAssertNil(SummaryDeviceMaps.schoolFields([], now: now).lastSeen)
    }

    func testMobileFromFixture() throws {
        let result = SummaryDeviceMaps.mobile(try mobileItems(), now: now)
        XCTAssertEqual(result.formFactor, ["iPhone": 3, "iPad": 3])
        XCTAssertEqual(result.osMajor, ["iOS 7": 2, "iOS 8": 1, "iPadOS 8": 3])
        XCTAssertEqual(result.lastSeen?.sevenDaysOrMore, 6)
        XCTAssertNil(result.lastSeen?.never)
        XCTAssertNil(result.lastSeen?.underOneDay)
    }

    /// No captured Vision Pro row yet: the shape follows the iPad rows with Apple's identifier.
    func testVisionProIsItsOwnFormFactorAndIsJudgedAgainstVisionOS() throws {
        let json = #"[{"deviceType":"visionOS","hardware":{"model":"Apple Vision Pro","#
            + #""modelIdentifier":"RealityDevice14,1"},"general":{"osVersion":"26.1","#
            + #""managed":true,"supervised":true}},"#
            + #"{"deviceType":"iOS","hardware":{"model":"iPhone 15","modelIdentifier":"#
            + #""iPhone15,4"},"general":{"osVersion":"18.2","managed":true}}]"#
        let items = try JSONDecoder().decode(
            [MobileDeviceInventoryItem].self, from: Data(json.utf8))
        let maps = SummaryDeviceMaps.mobile(items, now: now)
        XCTAssertEqual(maps.formFactor["Vision Pro"], 1)
        XCTAssertEqual(maps.osMajor["visionOS 26"], 1)
        let vision = MobileSummary.device(items[0])
        XCTAssertEqual(vision.os, .init(feed: "visionos", version: "26.1"))
        XCTAssertEqual(vision.managed, true)
        XCTAssertEqual(vision.supervised, true)
        XCTAssertEqual(MobileSummary.device(items[1]).os, .init(feed: "ios", version: "18.2"))
    }

    /// The flat list older jamf-cli wrote keeps the model and type at the top level. Those rows
    /// decode to inventory rows with every field empty, so the family map reads the list row too,
    /// as the report's own counts do (`MobileFleetService.formFactor(of:listRow:)`).
    func testAFlatMobileListIsCountedByItsOwnModelAndType() throws {
        let json = #"[{"id":"1","name":"a","model":"iPad Pro 11-inch","type":"iPad"},"#
            + #"{"id":"2","name":"b","model":"iPhone 14","type":"iPhone"},"#
            + #"{"id":"3","name":"c","model":"Apple TV 4K","type":"tvOS"},"#
            + #"{"id":"4","name":"d","model":"iPod touch","type":"iOS"}]"#
        let fields = SummaryDeviceMaps.jamfPro(
            computersData: nil, mobileData: Data(json.utf8), rule: StaleRule(days: 30), now: now)
        XCTAssertEqual(
            fields.formFactor, ["iPad": 1, "iPhone": 1, "Apple TV": 1, "Other": 1])
    }

    /// An inventory row whose own sections name nothing is judged by the list row beside it, for
    /// the feed its OS is compared with as well as for the family.
    func testAnInventoryRowWithNoModelTakesTheListRowsForItsFeed() throws {
        let item = MobileDeviceInventoryItem(
            mobileDeviceId: "9", deviceType: "iOS", general: nil)
        let tv = try JSONDecoder().decode(
            MobileDeviceListRow.self,
            from: Data(#"{"id":"9","model":"Apple TV 4K","type":"tvOS"}"#.utf8))
        XCTAssertEqual(MobileSummary.device(item).platform, "iOS")
        XCTAssertEqual(MobileSummary.device(item, listRow: tv).platform, "tvOS")
    }

    func testMobileOnlyFleetFieldsHaveNoComputerMaps() throws {
        let url = TestFixtures.dir(
            "jamf-cli-data-mobile-sections/mobile-devices-list/"
                + "mobile-devices-list_2026-10-02T120000000000.json")
        let fields = SummaryDeviceMaps.jamfPro(
            computersData: nil, mobileData: try Data(contentsOf: url),
            rule: StaleRule(days: 30), now: now)
        XCTAssertNil(fields.modelFamily)
        XCTAssertNil(fields.lastSeen?.computers)
        XCTAssertEqual(fields.lastSeen?.mobile?.sevenDaysOrMore, 6)
        XCTAssertEqual(fields.formFactor?["iPad"], 3)
    }

    func testSchoolRows() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p9-school-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try SchoolRows.write([
            SchoolRows.device(1, ["os": "macOS 26.6.2", "lastCheckin": iso.string(from: ago(0.2))]),
            SchoolRows.device(2, ["os": "macOS 26.0", "lastCheckin": iso.string(from: ago(9))]),
            SchoolRows.device(3, ["os": "iPadOS 18.1", "lastCheckin": iso.string(from: ago(3))]),
            SchoolRows.device(4, ["os": "iOS", "lastCheckin": iso.string(from: ago(3))]),
        ], kind: "school-devices", into: dir)
        let devices = SchoolFleetService.load(dataDir: dir).devices
        let fields = SummaryDeviceMaps.schoolFields(devices, now: now)
        XCTAssertEqual(fields.osMajor, ["macOS 26": 2, "iPadOS 18": 1])
        XCTAssertEqual(fields.lastSeen?.computers?.underOneDay, 1)
        XCTAssertEqual(fields.lastSeen?.computers?.sevenDaysOrMore, 1)
        XCTAssertEqual(fields.lastSeen?.mobile?.underSevenDays, 2)
        XCTAssertNil(fields.lastSeen?.computers?.never)
    }

    /// Each version key's major, summed, is the majors map exactly.
    static func majors(ofVersions versions: [String: Int]?) -> [String: Int]? {
        versions?.reduce(into: [String: Int]()) { out, entry in
            out[SummaryDeviceMaps.majorKey(ofVersionKey: entry.key) ?? "?", default: 0]
                += entry.value
        }
    }

    func testOSVersionKey() {
        let key = SummaryDeviceMaps.osVersionKey
        XCTAssertEqual(key("macOS", "26.3.1"), "macOS 26.3.1")
        XCTAssertEqual(key("macOS", "26.7.0"), "macOS 26.7", "OSVersionName's one spelling")
        XCTAssertEqual(key("macOS", "macOS 14.3"), "macOS 14.3")
        XCTAssertEqual(key("iPadOS", "18.1 (22B83)"), "iPadOS 18.1")
        XCTAssertEqual(key("tvOS", "18.0"), "tvOS 18.0")
        XCTAssertEqual(key("macOS", "26."), "macOS 26")
        XCTAssertNil(key("macOS", ""))
        XCTAssertNil(key("macOS", nil))
        XCTAssertNil(key("macOS", "beta"))
        XCTAssertNil(key("macOS", "٢٦.1"))
        XCTAssertNil(key("", "26.1"))
        XCTAssertEqual(SummaryDeviceMaps.majorKey(ofVersionKey: "iPadOS 18.1"), "iPadOS 18")
    }

    func testComputerVersionsSumToMajors() throws {
        var records = try fixtureRecords()
        records[0].osVersion = "26.1"
        records[1].osVersion = "26.0.1"
        let result = SummaryDeviceMaps.computers(records, rule: StaleRule(days: 30), now: now)
        XCTAssertEqual(result.osVersion, ["macOS 26.1": 1, "macOS 26.0.1": 1])
        XCTAssertEqual(Self.majors(ofVersions: result.osVersion), result.osMajor)
    }

    func testMobileVersionsSumToMajors() throws {
        let result = SummaryDeviceMaps.mobile(try mobileItems(), now: now)
        XCTAssertFalse(result.osVersion.isEmpty)
        XCTAssertEqual(Self.majors(ofVersions: result.osVersion), result.osMajor)
    }

    func testJamfProFieldsCarryVersionsForBothPlatforms() throws {
        let computers = #"[{"id":"1","general":{"name":"a"},"#
            + #""operatingSystem":{"version":"26.3.1"}},"#
            + #"{"id":"2","general":{"name":"b"},"operatingSystem":{"version":"26.7.0"}}]"#
        let mobile = #"[{"deviceType":"iOS","general":{"osVersion":"18.1"}},"#
            + #"{"deviceType":"iOS","general":{"osVersion":"18.2"}}]"#
        let fields = SummaryDeviceMaps.jamfPro(
            computersData: Data(computers.utf8), mobileData: Data(mobile.utf8),
            rule: StaleRule(days: 30), now: now)
        XCTAssertEqual(fields.osVersion, [
            "macOS 26.3.1": 1, "macOS 26.7": 1, "iOS 18.1": 1, "iOS 18.2": 1,
        ])
        XCTAssertEqual(Self.majors(ofVersions: fields.osVersion), fields.osMajor)
        let none = SummaryDeviceMaps.jamfPro(
            computersData: nil, mobileData: nil, rule: StaleRule(days: 30), now: now)
        XCTAssertNil(none.osVersion, "nothing reported is nil, not an empty map")
    }
}
