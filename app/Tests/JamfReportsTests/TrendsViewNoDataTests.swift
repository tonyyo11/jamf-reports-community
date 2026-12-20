import XCTest
@testable import JamfReports

/// Pins the Trends hero's no-data text: a metric with no points in range shows a dash for its
/// value, its min/max/avg and its pill's change, never a "0%" that reads as measured.
final class TrendsViewNoDataTests: XCTestCase {

    func testMissingValueIsADash() {
        XCTAssertEqual(TrendsView.metricValueText(nil, unit: "%"), "—")
        XCTAssertEqual(TrendsView.metricValueText(nil, unit: ""), "—")
    }

    func testMeasuredZeroStillReadsZero() {
        XCTAssertEqual(TrendsView.metricValueText(0, unit: "%"), "0%")
    }

    func testValueIsRoundedWithItsUnit() {
        XCTAssertEqual(TrendsView.metricValueText(70.6, unit: "%"), "71%")
        XCTAssertEqual(TrendsView.metricValueText(524, unit: ""), "524")
    }

    func testNonWholeCountKeepsATenth() {
        XCTAssertEqual(TrendsView.metricValueText(1.5, unit: ""), "1.5")
        XCTAssertEqual(TrendsView.metricValueText(2.0, unit: ""), "2")
        XCTAssertEqual(TrendsView.metricValueText(1.5, unit: "d"), "1.5d")
    }

    /// The count names what it counts, and says "1 snapshot", not "1 snapshots".
    func testSnapshotCountNamesTheSnapshots() {
        XCTAssertEqual(TrendsView.summariesInRange(10), "10 snapshots in this range")
        XCTAssertEqual(TrendsView.summariesInRange(1), "1 snapshot in this range")
        XCTAssertEqual(TrendsView.summariesInRange(0), "0 snapshots in this range")
    }

    func testNoFiguresCaptionNamesOnlyTheMissing() {
        XCTAssertNil(TrendsView.noFiguresCaption([]))
        XCTAssertEqual(TrendsView.noFiguresCaption(["FileVault"]), "No figures in this range: FileVault")
    }

    func testNoValuesHaveNoStats() {
        XCTAssertNil(TrendsView.valueStats([]))
    }

    func testStatsOfValues() throws {
        let stats = try XCTUnwrap(TrendsView.valueStats([60, 90, 75]))
        XCTAssertEqual(stats.min, 60)
        XCTAssertEqual(stats.max, 90)
        XCTAssertEqual(stats.avg, 75, accuracy: 0.0001)
    }

    func testPillWithNoPointsShowsADash() {
        XCTAssertEqual(TrendsView.pillDeltaText(metric: .patch, series: [], format: .standard), "—")
    }

    /// A share's change is in percentage points with one decimal; a count's is a whole number.
    func testPillChangeKeepsItsSignAndFlatForm() {
        XCTAssertEqual(TrendsView.pillDeltaText(metric: .patch, series: [70, 72.4], format: .standard), "+2.4 pp")
        XCTAssertEqual(TrendsView.pillDeltaText(metric: .patch, series: [90, 87], format: .standard), "-3.0 pp")
        XCTAssertEqual(TrendsView.pillDeltaText(metric: .stale, series: [40, 30], format: .standard), "-10")
        XCTAssertEqual(TrendsView.pillDeltaText(metric: .fileVault, series: [50, 50.04], format: .standard), "±0")
    }

    /// One point has nothing to compare against, which "±0" or "No change" would hide.
    func testOneComparablePointIsNotComparable() {
        XCTAssertEqual(TrendsView.pillDeltaText(metric: .fileVault, series: [50], format: .standard), "Not comparable")
        XCTAssertEqual(TrendsView.heroChangeText(metric: .securityScore, series: [79], format: .standard),
                       "Not comparable")
        XCTAssertEqual(TrendsView.heroChangeText(metric: .patch, series: [], format: .standard), "—")
        XCTAssertEqual(TrendsView.heroChangeText(metric: .stale, series: [40, 30], format: .standard), "10 (-25.0%)")
        XCTAssertFalse(
            TrendsView.heroChangeText(
                metric: .serverCredentialSoonestDays, series: [40, 20], format: .standard)
                .contains("%"), "a days-left series has no relative change")
        XCTAssertEqual(TrendsView.heroChangeText(metric: .patch, series: [70, 70], format: .standard), "No change")
    }

    func testPillWithNoPointsTellsVoiceOverSo() {
        XCTAssertEqual(
            TrendsView.metricPillAccessibilityLabel(
                label: "Patch Compliance", metric: .patch, series: [], format: .standard
            ),
            "Patch Compliance, no snapshots in range"
        )
    }

    /// The Snapshot Archive's date labels come from the range's own snapshots. With none there is
    /// no date to print: the card used to print today, marked "latest".
    func testAnEmptyRangeHasNoArchiveDateLabels() {
        XCTAssertNil(TrendsView.archiveDateLabels([]))
    }

    func testTheArchiveLabelsAreTheFirstMiddleAndLastSnapshotDates() throws {
        let day: TimeInterval = 86_400
        let dates = (0..<5).map { Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * day) }
        let labels = try XCTUnwrap(TrendsView.archiveDateLabels(dates))
        XCTAssertEqual(labels.first, dates[0])
        XCTAssertEqual(labels.middle, dates[2])
        XCTAssertEqual(labels.last, dates[4])
    }

    func testOneSnapshotLabelsItsOwnDate() throws {
        let only = Date(timeIntervalSince1970: 1_700_000_000)
        let labels = try XCTUnwrap(TrendsView.archiveDateLabels([only]))
        XCTAssertEqual([labels.first, labels.middle, labels.last], [only, only, only])
    }

    func testPillAccessibilityLabelNamesDirectionFromThePolarity() {
        func label(_ metric: TrendSeries.Metric, _ series: [Double]) -> String {
            TrendsView.metricPillAccessibilityLabel(
                label: "X", metric: metric, series: series, format: .standard)
        }
        XCTAssertEqual(label(.fileVault, [70, 72.4]), "X, improving, +2.4 pp change")
        XCTAssertEqual(label(.fileVault, [72.4, 70]), "X, declining, -2.4 pp change")
        XCTAssertEqual(label(.stale, [20, 11]), "X, improving, -9 change")
        XCTAssertEqual(label(.stale, [11, 20]), "X, declining, +9 change")
        XCTAssertEqual(label(.activeDevices, [80, 99]), "X, up, +19 change")
        XCTAssertEqual(label(.activeDevices, [99, 80]), "X, down, -19 change")
        XCTAssertEqual(label(.fileVault, [70, 70.04]), "X, unchanged")
        XCTAssertEqual(label(.fileVault, [70]), "X, not comparable")
    }
}
