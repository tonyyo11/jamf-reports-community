import XCTest
@testable import JamfReports

/// The Jamf Protect part's decisions: the linked "no Protect record" counts, the match card's
/// wording, the agent version cap and the header's date. Devices are built in place, each with
/// the Protect layer state the case needs.
final class ProtectPartModelTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_762_000_000)

    private func device(
        _ key: String, protect: LayerState?, platform: DevicePlatform = .macOS,
        source: DeviceSource = .jamfProComputer
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: source, platform: platform, name: key, sourceID: key,
            collected: day)
        if let protect { device.layers[.protect] = protect }
        return device
    }

    /// Three Macs with no record, two with one, one with no identifier, one ambiguous, and an
    /// iPad that is never counted: Protect is Mac only.
    private var fleet: [FleetDevice] {
        [
            device("a", protect: .noRecord), device("b", protect: .noRecord),
            device("c", protect: .noRecord), device("d", protect: .record),
            device("e", protect: .record), device("f", protect: .noIdentifier),
            device("g", protect: .ambiguous),
            device("i", protect: .noRecord, platform: .iPadOS, source: .jamfProMobile),
        ]
    }

    private func lines(
        _ devices: [FleetDevice], inventory: ProtectProCorrelation.Inventory = .jamfPro,
        withheld: Int? = nil, opens: Bool = true, hasInventory: Bool = true
    ) -> ProtectPartModel.NoRecordLines {
        ProtectPartModel.noRecordLines(
            devices: devices, inventory: inventory, withheldHours: withheld,
            opensDeviceList: opens, hasInventory: hasInventory)
    }

    private func counts(
        _ result: ProtectPartModel.NoRecordLines
    ) throws -> (noRecord: ProtectPartModel.Count, other: ProtectPartModel.Count) {
        guard case .lines(let noRecord, let other) = result else {
            XCTFail("expected lines, got \(result)")
            throw CocoaError(.fileReadUnknown)
        }
        return (noRecord, other)
    }

    // MARK: - The linked counts

    func testNoRecordCountEqualsNoneOfProtectThroughCount() throws {
        let (noRecord, _) = try counts(lines(fleet))
        let query = DeviceQuery(
            platforms: [.macOS], predicates: [.layerState(.protect, .noRecord)])
        XCTAssertEqual(noRecord.n, 3)
        XCTAssertEqual(noRecord.n, query.count(in: fleet, resolved: .none))
        let link = try XCTUnwrap(noRecord.query)
        XCTAssertEqual(link.apply(to: fleet, resolved: .none).total, noRecord.n,
                       "the link opens exactly the counted Macs")
        XCTAssertEqual(link.shown, ShownFigure(count: 3, figure: .other))
    }

    func testTheScopeLeavesAnUnmanagedMacOutOfTheNoRecordCountAndItsLink() throws {
        var unmanaged = device("u", protect: .noRecord)
        unmanaged.readings[.managed] = FleetDevice.onOff(false)
        // Every real device carries a managed reading, so the scope's "not off" can see it.
        let devices = (fleet + [unmanaged]).map { device -> FleetDevice in
            var device = device
            if device.readings[.managed] == nil {
                device.readings[.managed] = FleetDevice.onOff(true)
            }
            return device
        }
        let whole = try counts(lines(devices)).noRecord
        let scoped = try counts(ProtectPartModel.noRecordLines(
            devices: devices, inventory: .jamfPro, withheldHours: nil, opensDeviceList: true,
            hasInventory: true, scope: FleetScope(excludesUnmanaged: true))).noRecord
        XCTAssertEqual(whole.n, 4)
        XCTAssertEqual(scoped.n, 3)
        let link = try XCTUnwrap(scoped.query)
        XCTAssertEqual(link.apply(to: devices, resolved: .none).total, scoped.n)
    }

    func testProductWordIsJamfSchoolOnASchoolInventory() throws {
        let school = try counts(lines(fleet, inventory: .jamfSchool))
        XCTAssertEqual(school.noRecord.product, "Jamf School")
        XCTAssertEqual(school.other.product, "Jamf School")
        XCTAssertEqual(try counts(lines(fleet)).noRecord.product, "Jamf Pro")
    }

    func testSecondCountEqualsNoIdentifierPlusAmbiguous() throws {
        let (_, other) = try counts(lines(fleet))
        let noIdentifier = DeviceQuery(
            platforms: [.macOS], predicates: [.layerState(.protect, .noIdentifier)])
        let ambiguous = DeviceQuery(
            platforms: [.macOS], predicates: [.layerState(.protect, .ambiguous)])
        XCTAssertEqual(other.n, 2)
        XCTAssertEqual(
            other.n,
            noIdentifier.count(in: fleet, resolved: .none)
                + ambiguous.count(in: fleet, resolved: .none))
        XCTAssertEqual(try XCTUnwrap(other.query).apply(to: fleet, resolved: .none).total, 2)
    }

    func testNoInventoryIsNone() {
        XCTAssertEqual(lines(fleet, hasInventory: false), .none)
        XCTAssertEqual(lines(fleet, withheld: 24, hasInventory: false), .none,
                       "no inventory to be older than: the withheld wording does not apply")
    }

    func testWithheldHasNoQuery() {
        XCTAssertEqual(lines(fleet, withheld: 24), .withheld(hours: 24))
        XCTAssertEqual(lines([], withheld: 1), .withheld(hours: 1))
    }

    func testOpensDeviceListFalseKeepsCountsAndDropsQueries() throws {
        let (noRecord, other) = try counts(lines(fleet, opens: false))
        XCTAssertEqual([noRecord.n, other.n], [3, 2])
        XCTAssertNil(noRecord.query)
        XCTAssertNil(other.query)
    }

    func testAZeroCountIsKeptAndHasNoLink() throws {
        let matched = [device("a", protect: .record), device("b", protect: .record)]
        let (noRecord, other) = try counts(lines(matched))
        XCTAssertEqual([noRecord.n, other.n], [0, 0])
        XCTAssertNil(noRecord.query, "a link to an empty list says nothing")
        XCTAssertNil(other.query)
    }

    func testDevicesWithNoProtectEntryAreNotCountedAsNoRecord() throws {
        // A device the layer was never read for carries no entry; it is not "no record".
        let (noRecord, _) = try counts(lines([device("a", protect: nil)]))
        XCTAssertEqual(noRecord.n, 0)
    }

    func testNoRecordWording() {
        func count(_ n: Int, _ product: String) -> ProtectPartModel.Count {
            .init(n: n, product: product, query: nil)
        }
        XCTAssertEqual(ProtectPartModel.noRecordText(count(1, "Jamf Pro")),
                       "1 Jamf Pro Mac has no Protect record.")
        XCTAssertEqual(ProtectPartModel.noRecordText(count(2, "Jamf School")),
                       "2 Jamf School Macs have no Protect record.")
        XCTAssertEqual(ProtectPartModel.noIdentifierText(count(4, "Jamf Pro")),
                       "No identifier or ambiguous: 4")
    }

    // MARK: - The match card

    func testMatchCardNoInventoryTextAndNoStoreRead() {
        let card = ProtectPartModel.matchCard(hasInventory: false, withheldHours: nil)
        XCTAssertEqual(card, .noInventory)
        XCTAssertEqual(
            card.text,
            "This workspace has no Jamf Pro or Jamf School, so Protect computers are not matched to inventory.")
        XCTAssertEqual(
            ProtectPartModel.matchCard(hasInventory: false, withheldHours: 24), .noInventory,
            "with no inventory nothing can be older than the list")
    }

    func testMatchCardWithheldWording() {
        let card = ProtectPartModel.matchCard(hasInventory: true, withheldHours: 24)
        XCTAssertEqual(card, .withheld(hours: 24))
        XCTAssertEqual(
            card.text, "Not matched: the inventory is more than 24 hours older than this list.")
        XCTAssertEqual(
            ProtectPartModel.matchCard(hasInventory: true, withheldHours: 1).text,
            "Not matched: the inventory is more than 1 hour older than this list.")
    }

    func testMatchCardFromStoreHasNoFixedText() {
        let card = ProtectPartModel.matchCard(hasInventory: true, withheldHours: nil)
        XCTAssertEqual(card, .fromStore)
        XCTAssertNil(card.text)
    }

    // MARK: - Agent versions

    private func versions(_ n: Int) -> [(version: String, count: Int)] {
        (0..<n).map { (version: "4.\($0)", count: n - $0) }
    }

    func testAgentVersionRowsEightGiveNoNoteNineGiveEightAndShowingEightOfNine() {
        let eight = ProtectPartModel.agentVersionRows(versions(8))
        XCTAssertEqual(eight.rows.count, 8)
        XCTAssertNil(eight.note)
        let nine = ProtectPartModel.agentVersionRows(versions(9))
        XCTAssertEqual(nine.rows.map(\.version), (0..<8).map { "4.\($0)" })
        XCTAssertEqual(nine.note, "Showing 8 of 9 versions")
    }

    func testUnknownVersionIsKept() {
        let rows = ProtectPartModel.agentVersionRows(
            [(version: "4.6.0", count: 5), (version: "Unknown", count: 2)])
        XCTAssertEqual(rows.rows.map(\.version), ["4.6.0", "Unknown"])
        XCTAssertEqual(rows.rows.map(\.count), [5, 2])
    }

    func testTheCapIsAParameter() {
        let rows = ProtectPartModel.agentVersionRows(versions(5), cap: 3)
        XCTAssertEqual(rows.rows.count, 3)
        XCTAssertEqual(rows.note, "Showing 3 of 5 versions")
    }

    // MARK: - Header date

    private let storeDate = Date(timeIntervalSince1970: 1_762_000_000)
    private let serviceDate = Date(timeIntervalSince1970: 1_762_500_000)

    func testHeaderDateProtectOnlyAndNoInventoryIsTheServiceDate() {
        let result = ProtectPartModel.headerDate(
            layerDates: [.protect: storeDate], serviceDate: serviceDate, hasInventory: false,
            storeLoaded: true)
        XCTAssertEqual(result.date, serviceDate)
        XCTAssertFalse(result.fromStore)
    }

    func testHeaderDateWithInventoryAndStoreLoadedEqualsLayerDates() {
        let result = ProtectPartModel.headerDate(
            layerDates: [.protect: storeDate], serviceDate: serviceDate, hasInventory: true,
            storeLoaded: true)
        XCTAssertEqual(result.date, storeDate)
        XCTAssertTrue(result.fromStore)
    }

    func testHeaderDateWithInventoryBeforeTheStoreLoadsIsTheServiceDate() {
        let result = ProtectPartModel.headerDate(
            layerDates: [:], serviceDate: serviceDate, hasInventory: true, storeLoaded: false)
        XCTAssertEqual(result.date, serviceDate)
        XCTAssertFalse(result.fromStore)
    }

    func testHeaderDateFromTheStoreIsTheRowsDateEvenWhenItIsAbsent() {
        // The coverage row dates the same list; a date it lacks is not borrowed from another kind.
        let result = ProtectPartModel.headerDate(
            layerDates: [:], serviceDate: serviceDate, hasInventory: true, storeLoaded: true)
        XCTAssertNil(result.date)
        XCTAssertTrue(result.fromStore)
    }
}
