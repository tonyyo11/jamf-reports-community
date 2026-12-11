import XCTest
@testable import JamfReports

/// The stale bands and the day counts routed through `StaleRule`.
final class StaleRoutingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testBandsAreOneThreeAndSixTimesTheRule() {
        let rule = StaleRule(days: 30)
        XCTAssertEqual([0, 30, 31, 90, 91, 180, 181].map(rule.band(forDays:)),
                       [.recent, .recent, .stale, .stale, .older, .older, .oldest])
        XCTAssertNil(rule.band(for: nil), "no age is no band")
        XCTAssertEqual(rule.band(for: .never), .oldest)
        XCTAssertEqual(rule.band(for: .days(45)), .stale)
        XCTAssertEqual(rule.bounds(of: .stale).over, 30)
        XCTAssertEqual(rule.bounds(of: .stale).upTo, 90)
        XCTAssertNil(rule.bounds(of: .oldest).upTo)
    }

    /// Each band's bounds hold exactly the days the band function gives it.
    func testBoundsAgreeWithBands() {
        let rule = StaleRule(days: 14)
        for days in 0...200 {
            let band = rule.band(forDays: days)
            let bounds = rule.bounds(of: band)
            XCTAssertTrue(days > bounds.over && bounds.upTo.map { days <= $0 } ?? true, "\(days)")
        }
    }

    func testTiersStayWhereTheyWere() {
        for days in 0...400 {
            let old: StaleDeviceService.Tier = days <= 30 ? .recent
                : days <= 90 ? .offline : days <= 180 ? .inactive : .dormant
            XCTAssertEqual(StaleDeviceService.Tier.tier(for: days), old, "\(days)")
        }
    }

    func testAFutureDateIsNotNegativeDays() {
        let future = now.addingTimeInterval(5 * 86_400)
        XCTAssertFalse(MobileSummary.isStale(lastSeen: future, staleDays: 0, now: now))
        let device = SchoolFleetService.Device(
            id: "1", name: "iPad", serial: "S", model: "iPad", os: "iPadOS 18",
            isManaged: true, isSupervised: true, lastCheckin: future, inTrash: false)
        XCTAssertEqual(device.daysSinceCheckin(now: now), 0)
    }
}
