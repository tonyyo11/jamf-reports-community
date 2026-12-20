import XCTest
@testable import JamfReports

/// The School Stale tile reads a dash, not 0, where no device has a usable check-in date, and a
/// device with an unknown check-in is counted apart from the stale and the fresh ones.
final class SchoolStaleTileTests: XCTestCase {

    private let now = DateParser().parse("2026-10-31 09:00:00")!
    private let sixtyDaysAgo = "2026-09-01 09:00:00"
    private let fiveDaysAgo = "2026-10-26 09:00:00"

    /// One device per entry: a check-in time, or nil for a row that has none.
    private func snapshot(_ checkins: [String?]) -> SchoolFleetService.Snapshot {
        var snapshot = SchoolFleetService.Snapshot()
        snapshot.devices = checkins.enumerated().map { index, checkin in
            let row = checkin.map { SchoolRows.device(index + 1, ["lastCheckin": $0]) }
                ?? SchoolRows.device(index + 1, omitting: ["lastCheckin"])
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

    func testAnEmptyWorkspaceHasNoStaleFigureEither() {
        let stale: Int? = SchoolTileValues.make(
            snapshot: snapshot([]), staleDays: 30, now: now).stale
        XCTAssertNil(stale)
    }
}
