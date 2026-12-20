import XCTest
@testable import JamfReports

/// The School Stale tile reads a dash, not 0, where no device has a usable check-in date, and a
/// device with an unknown check-in is counted apart from the stale and the fresh ones.
final class SchoolStaleTileTests: XCTestCase {

    private let now = DateParser().parse("2026-10-31 09:00:00")!
    private let sixtyDaysAgo = "2026-09-01 09:00:00"
    private let fiveDaysAgo = "2026-10-26 09:00:00"

    /// One device per entry: a check-in time, or nil for a row that has none.
    private func snapshot(
        _ checkins: [String?], os: String = "iPadOS 18.0"
    ) -> SchoolFleetService.Snapshot {
        var snapshot = SchoolFleetService.Snapshot()
        snapshot.devices = checkins.enumerated().map { index, checkin in
            let row = checkin.map {
                SchoolRows.device(index + 1, ["lastCheckin": $0, "os": os])
            } ?? SchoolRows.device(index + 1, ["os": os], omitting: ["lastCheckin"])
            return SchoolFleetService.device(from: row, index: index)
        }
        return snapshot
    }

    func testNoCheckinDateOnAnyDeviceIsNoStaleFigureNotZero() {
        let values = SchoolTileValues.make(
            snapshot: snapshot([nil, nil, nil]), staleDays: 30, now: now)
        let stale: Int? = values.stale
        XCTAssertNil(stale, "three devices with no check-in are not three measured fresh ones")
    }

    /// Stale, fresh and undated are three counts of the same devices: 1 + 1 + 1.
    func testADeviceWithNoCheckinIsCountedApartNotAsFresh() {
        let values = SchoolTileValues.make(
            snapshot: snapshot([sixtyDaysAgo, fiveDaysAgo, nil]), staleDays: 30, now: now)
        XCTAssertEqual(values.stale, 1)
        XCTAssertEqual(values.undated, 1)
        XCTAssertEqual(values.total, 3)
    }

    func testEveryDeviceDatedKeepsAMeasuredZeroAndNoUndated() {
        let values = SchoolTileValues.make(
            snapshot: snapshot([fiveDaysAgo, fiveDaysAgo]), staleDays: 30, now: now)
        XCTAssertEqual(values.stale, 0, "measured: both were seen five days ago")
        XCTAssertEqual(values.undated, 0)
    }

    /// The tile opens the Devices list only with a figure to match it: where there is none the
    /// query carries no shown count either.
    func testTheStaleQueryShowsNoCountWhereTheTileReadsADash() {
        let none = SchoolTileValues.make(snapshot: snapshot([nil]), staleDays: 30, now: now)
        XCTAssertNil(none.query(.stale).shown)
        let one = SchoolTileValues.make(
            snapshot: snapshot([sixtyDaysAgo, nil]), staleDays: 30, now: now)
        XCTAssertEqual(one.query(.stale).shown, ShownFigure(count: 1, figure: .other))
    }

    /// The day's recorded Mac stale count reads an unknown check-in the same way: no figure, not 0.
    func testTheDailySummaryRecordsNoMacStaleCountWhereNoMacHasADate() throws {
        func staleCount(_ checkins: [String?]) throws -> Int? {
            try XCTUnwrap(ReportEngine.schoolSummary(
                from: snapshot(checkins, os: "macOS 15.1"), date: "2026-10-31", staleDays: 30,
                now: now, collectionSources: nil, collectedByHost: nil)).staleCount
        }
        XCTAssertNil(try staleCount([nil, nil]), "two Macs, neither with a date")
        XCTAssertEqual(try staleCount([sixtyDaysAgo, nil]), 1)
        XCTAssertEqual(try staleCount([fiveDaysAgo]), 0, "measured: seen five days ago")
    }

    func testAnEmptyWorkspaceHasNoStaleFigureEither() {
        let stale: Int? = SchoolTileValues.make(
            snapshot: snapshot([]), staleDays: 30, now: now).stale
        XCTAssertNil(stale)
    }
}
