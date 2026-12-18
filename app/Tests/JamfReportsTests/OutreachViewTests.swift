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
}
