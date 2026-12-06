import XCTest
@testable import JamfReports

/// The Patch velocity chart's milestone diamonds and its line-end labels.
final class PatchVelocityChartTests: XCTestCase {

    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_788_000_000 + Double(offset) * 86_400)
    }

    func testCrossingsAreTheFirstDayAtOrPastEachLevel() {
        let series = [(day(0), 20.0), (day(1), 55.0), (day(2), 60.0), (day(3), 92.0)]
            .map { (date: $0.0, adoptionPct: $0.1) }
        let crossings = PatchView.milestoneCrossings(series)
        XCTAssertEqual(crossings.map(\.level), [50, 90])
        XCTAssertEqual(crossings.map(\.date), [day(1), day(3)])
        XCTAssertEqual(crossings.map(\.pct), [55, 92])
    }

    /// A title that never reached a level has no diamond for it.
    func testALevelNeverReachedHasNoCrossing() {
        let series = [(date: day(0), adoptionPct: 30.0), (date: day(1), adoptionPct: 45.0)]
        XCTAssertTrue(PatchView.milestoneCrossings(series).isEmpty)
    }

    /// Labels already apart stay at their values; crowded ones move apart by the gap, in the
    /// input's order, and stay inside the range.
    func testLabelsAreSpreadApartAndKeptInRange() {
        XCTAssertEqual(PatchView.spreadLabels([20, 60, 90], minGap: 11, range: 4...100),
                       [20, 60, 90])
        XCTAssertEqual(PatchView.spreadLabels([98, 99, 100], minGap: 11, range: 4...100),
                       [78, 89, 100])
        let low = PatchView.spreadLabels([1, 2, 0], minGap: 11, range: 4...100)
        XCTAssertEqual(low.min(), 4)
        let sorted = low.sorted()
        XCTAssertGreaterThanOrEqual(sorted[1] - sorted[0], 11)
        XCTAssertGreaterThanOrEqual(sorted[2] - sorted[1], 11)
    }
}
