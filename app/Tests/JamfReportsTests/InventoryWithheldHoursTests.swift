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

    /// The summary judges the inventory file against the clock (`latestSnapshotURL`); the store
    /// judges it against the layer's stamp. Fed the same stamps, they must agree on every hour
    /// and part-hour around the limit.
    func testTheSummaryRuleAndTheStoreRuleAgreeAroundTheLimit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("withheld-\(UUID().uuidString)")
        let folder = dir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = folder.appendingPathComponent("computers_20250101T120000.json")
        try Data("[]".utf8).write(to: file)
        let stamp = try XCTUnwrap(FileManager.snapshotDate(of: file))
        let limit = 48
        for minutes in stride(from: 47 * 60, through: 50 * 60, by: 15) {
            let later = stamp.addingTimeInterval(Double(minutes) * 60)
            let summaryWithholds: Bool
            do {
                _ = try ReportEngine.latestSnapshotURL(
                    kind: "computers", dataDir: dir, maxCacheAgeHours: limit, now: later)
                summaryWithholds = false
            } catch is ReportEngine.SnapshotCacheExpired {
                summaryWithholds = true
            }
            let storeWithholds = ReportEngine.inventoryWithheldHours(
                inventory: stamp, layer: later, maxCacheAgeHours: limit) != nil
            XCTAssertEqual(storeWithholds, summaryWithholds, "\(minutes) minutes after the stamp")
        }
    }
}
