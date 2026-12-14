import XCTest
@testable import JamfReports

/// `ReportEngine.inventoryWithheldHours`: when a layer's list is newer than the inventory it is
/// matched against by more than `max_cache_age_hours`, the summary leaves the match out; the
/// device store judges it from the same stamps.
final class InventoryWithheldHoursTests: XCTestCase {
    private let inventory = Date(timeIntervalSince1970: 1_760_000_000)

    private func withheld(hoursNewer: Double?, limit: Int) -> Int? {
        let layer = hoursNewer.map { inventory.addingTimeInterval($0 * 3_600) }
        return ReportEngine.inventoryWithheldHours(
            inventory: inventory, layer: layer, maxCacheAgeHours: limit)
    }

    func testListFortyNineHoursNewerThanAFortyEightHourLimitIsWithheld() {
        XCTAssertEqual(withheld(hoursNewer: 49, limit: 48), 48, "it returns the limit, not the age")
    }

    func testListFortySevenHoursNewerIsNotWithheld() {
        XCTAssertNil(withheld(hoursNewer: 47, limit: 48))
    }

    func testExactlyAtTheLimitIsNotWithheld() {
        XCTAssertNil(withheld(hoursNewer: 48, limit: 48), "the rule is >, as the summary's")
    }

    func testPartOfAnHourOverTheLimitIsNotWithheld() {
        XCTAssertNil(withheld(hoursNewer: 48.9, limit: 48), "whole hours, truncated")
    }

    func testAMissingStampWithholdsNothing() {
        XCTAssertNil(withheld(hoursNewer: nil, limit: 48))
        XCTAssertNil(ReportEngine.inventoryWithheldHours(
            inventory: nil, layer: inventory, maxCacheAgeHours: 48))
    }

    func testALimitOfZeroOrLessWithholdsNothing() {
        XCTAssertNil(withheld(hoursNewer: 500, limit: 0))
        XCTAssertNil(withheld(hoursNewer: 500, limit: -1))
    }

    func testAListOlderThanTheInventoryIsNotWithheld() {
        XCTAssertNil(withheld(hoursNewer: -500, limit: 48))
    }
}
