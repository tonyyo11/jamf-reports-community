import XCTest
@testable import JamfReports

/// The archive card drew one bar per snapshot with 4 points between them. A 52-week or All range
/// holds a snapshot a day (365 or more), so the gaps alone ran 1,400 points past a card about
/// 560 wide. The bars are bucketed to a limit, the newest bar always the newest snapshot.
final class TrendsArchiveBucketTests: XCTestCase {
    private func points(_ count: Int) -> [TrendPoint] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<count).map {
            TrendPoint(date: start.addingTimeInterval(Double($0) * 86_400), value: Double($0))
        }
    }

    func testARangeWithinTheLimitKeepsOneBarPerSnapshot() {
        let all = points(28)
        let buckets = TrendsView.archiveBuckets(all)
        XCTAssertEqual(buckets.map(\.point), all)
        XCTAssertEqual(Set(buckets.map(\.count)), [1])
        XCTAssertEqual(TrendsView.archiveSpan(28), 1)
    }

    func testAYearOfDailySnapshotsFitsTheLimitAndEndsOnTheNewest() throws {
        let all = points(365)
        let buckets = TrendsView.archiveBuckets(all)
        XCTAssertLessThanOrEqual(buckets.count, TrendsView.archiveMaxBars)
        XCTAssertEqual(try XCTUnwrap(buckets.last).point, try XCTUnwrap(all.last))
        XCTAssertEqual(buckets.map(\.count).reduce(0, +), 365, "every snapshot is in a bar")
        XCTAssertEqual(buckets.last?.count, TrendsView.archiveSpan(365), "the newest bar is whole")
        XCTAssertEqual(
            buckets.map(\.point.date), buckets.map(\.point.date).sorted(), "oldest first")
    }

    func testNoCountOfSnapshotsDrawsMoreBarsThanTheLimit() {
        for count in 1...800 {
            let buckets = TrendsView.archiveBuckets(points(count))
            XCTAssertLessThanOrEqual(buckets.count, TrendsView.archiveMaxBars, "\(count)")
            XCTAssertEqual(buckets.map(\.count).reduce(0, +), count, "\(count)")
            XCTAssertEqual(buckets.last?.point.date, points(count).last?.date, "\(count)")
        }
    }

    func testNoSnapshotsDrawNoBars() {
        XCTAssertEqual(TrendsView.archiveBuckets([]), [])
        XCTAssertEqual(TrendsView.archiveSpan(0), 1)
    }
}
