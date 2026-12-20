import XCTest
@testable import JamfReports

@MainActor
final class OutreachViewTests: XCTestCase {
    /// The collect banner reads the loaded snapshot's source, so it waits for the load.
    func testTheCollectBannerWaitsForTheLoad() {
        XCTAssertFalse(OutreachView.showsCollectBanner(
            loadedSource: nil, dataSource: "a", demoMode: false))
        XCTAssertFalse(OutreachView.showsCollectBanner(
            loadedSource: "b", dataSource: "a", demoMode: false))
        XCTAssertTrue(OutreachView.showsCollectBanner(
            loadedSource: "a", dataSource: "a", demoMode: false))
        XCTAssertFalse(OutreachView.showsCollectBanner(
            loadedSource: "a", dataSource: "a", demoMode: true))
    }

    func testTheFallbackSerialCellShowsADashForAMissingSerial() {
        XCTAssertEqual(OutreachView.fallbackSerial(""), "—")
        XCTAssertEqual(OutreachView.fallbackSerial("C02XK1ZZJGH5"), "C02XK1ZZJGH5")
    }

    // MARK: - Macs in no tier

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func mac(_ id: String, checkInDays: Int?) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "computers.json")
        record.name = id
        record.daysSinceContact = checkInDays
        record.checkInDate = checkInDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        record.carriesDates = checkInDays != nil
        return record
    }

    private func subtitle(_ records: [DeviceInventoryRecord]) -> String? {
        OutreachView.subtitle(
            StaleDeviceService.snapshot(from: records, staleDays: 30, now: now),
            staleRule: StaleRule(days: 30))
    }

    func testTheHeaderSaysHowManyMacsAreInNoTier() {
        let contact = mac("contact", checkInDays: 2)
        let bucketed = "1 computer bucketed by days since check-in."
        XCTAssertEqual(subtitle([contact]), bucketed)
        XCTAssertEqual(subtitle([contact, mac("a", checkInDays: nil)]),
                       bucketed + " 1 more has no usable date and is in no tier.")
        XCTAssertEqual(subtitle([contact, mac("a", checkInDays: nil), mac("b", checkInDays: -4)]),
                       bucketed + " 2 more have no usable date and are in no tier.")
    }

    /// A fleet whose every Mac is undated has Macs: the screen shows its tiles and header, not
    /// the empty state that asks for a collect.
    func testAFleetOfOnlyUndatedMacsIsNotAnEmptyScreen() {
        let snapshot = StaleDeviceService.snapshot(
            from: [mac("undated", checkInDays: nil)], staleDays: 30, now: now)
        XCTAssertEqual(snapshot.totalDevices, 0)
        XCTAssertNil(OutreachView.emptyKind(snapshot))
        XCTAssertNotNil(OutreachView.subtitle(snapshot, staleRule: StaleRule(days: 30)))
    }
}
