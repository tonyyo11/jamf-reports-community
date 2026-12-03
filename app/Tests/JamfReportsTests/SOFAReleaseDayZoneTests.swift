import XCTest
@testable import JamfReports

/// SOFA dates a release as a calendar day (`2026-11-13T00:00:00Z`, or `2026-11-13`), read as
/// UTC midnight. Shown in the Mac's zone, that day prints as the day before west of UTC, so the
/// OS Currency rows and the Patch Version History card print it in UTC.
final class SOFAReleaseDayZoneTests: XCTestCase {

    private var savedZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles") ?? .current
    }

    override func tearDown() {
        NSTimeZone.default = savedZone
        super.tearDown()
    }

    func testAnOSCurrencyRowKeepsTheFeedsReleaseDayWestOfUTC() {
        let rows = SOFAFeedService.load(
            from: TestFixtures.dir("sofa-captured").appendingPathComponent("tvos_data_feed.json"),
            platform: "tvos")
        XCTAssertEqual(rows.map(\.releaseDate), ["2026-11-13", "2026-10-26"])
        let dateOnly = SOFAFeedService.load(
            from: TestFixtures.dir("sofa").appendingPathComponent("tvos_data_feed.json"),
            platform: "tvos")
        XCTAssertEqual(dateOnly.first?.releaseDate, "2026-05-11")
    }

    func testTheVersionHistoryCardKeepsTheReleaseDayWestOfUTC() throws {
        let released = try XCTUnwrap(SOFAFeedService.parseSOFADate("2026-11-13"))
        XCTAssertEqual(
            released.formatted(PatchVersionHistoryCard.releaseDay.locale(Locale(identifier: "en_US"))),
            "Nov 13, 2026")
    }
}
