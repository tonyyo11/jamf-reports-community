import XCTest
@testable import JamfReports

/// Pins `TrendsView.lineSegmentIndices`: the hero line breaks at a gap well past the
/// history's own cadence, and nowhere else.
@MainActor
final class TrendsViewLineSegmentTests: XCTestCase {

    private func days(_ offsets: [Int]) -> [Date] {
        let start = Date(timeIntervalSince1970: 1_788_000_000)
        return offsets.map { start.addingTimeInterval(Double($0) * 86_400) }
    }

    func testEmptyAndSinglePointAreOneSegment() {
        XCTAssertEqual(TrendsView.lineSegmentIndices([]), [])
        XCTAssertEqual(TrendsView.lineSegmentIndices(days([0])), [0])
    }

    func testRegularDailyHistoryIsOneSegment() {
        XCTAssertEqual(
            TrendsView.lineSegmentIndices(days(Array(0...9))),
            Array(repeating: 0, count: 10)
        )
    }

    func testTwoWeekGapInDailyHistoryBreaksTheLine() {
        // The shot-41 shape: daily points, then nothing from Sep 5 to Sep 19.
        let dates = days([0, 1, 2, 3, 4, 5, 6, 7, 21, 22, 23])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates), [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1])
    }

    func testWeekendGapInWeekdayHistoryStaysJoined() {
        // Mon–Fri collects: a three-day weekend gap is under the four-day minimum.
        let dates = days([0, 1, 2, 3, 4, 7, 8, 9, 10, 11])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates), Array(repeating: 0, count: 10))
    }

    func testOneMissedWeekInWeeklyHistoryStaysJoined() {
        // Weekly cadence: a 14-day gap is two intervals, under the 2.5x factor.
        let dates = days([0, 7, 14, 28, 35])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates), [0, 0, 0, 0, 0])
    }

    func testLongGapInWeeklyHistoryBreaksTheLine() {
        let dates = days([0, 7, 14, 42, 49])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates), [0, 0, 0, 1, 1])
    }

    func testGapIsNotTakenAsTheCadenceWhenHalfTheIntervalsAreIt() {
        // A daily history clipped by the range start: intervals of 1 and 14 days.
        XCTAssertEqual(TrendsView.lineSegmentIndices(days([4, 5, 19])), [0, 0, 1])
    }

    func testEachGapStartsANewSegment() {
        let dates = days([0, 1, 2, 10, 11, 12, 30, 31])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates), [0, 0, 0, 1, 1, 1, 2, 2])
    }

    /// A day the definition changed starts a new segment even inside a regular history.
    func testADefinitionChangeBreaksTheLine() {
        let dates = days([0, 1, 2, 3, 4])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates, breaks: [dates[2]]), [0, 0, 1, 1, 1])
    }

    // MARK: - Shortfall shading

    private func points(_ values: [Double]) -> [TrendPoint] {
        zip(days(Array(0..<values.count)), values).map { TrendPoint(date: $0, value: $1) }
    }

    /// A dip under a `below` level is shaded from where the line crosses down to where it
    /// crosses back, so the shading meets the line.
    func testADipUnderTheLevelIsShadedBetweenItsCrossings() {
        let line = points([95, 85, 85, 95])
        let runs = TrendsView.shortfallRuns(line, segments: [0, 0, 0, 0], threshold: 90, below: true)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].map(\.value), [90, 85, 85, 90])
        XCTAssertEqual(runs[0].first?.date, line[0].date.addingTimeInterval(43_200))
    }

    func testALineThatNeverPassesTheLevelHasNoShading() {
        XCTAssertEqual(TrendsView.shortfallRuns(points([95, 96, 97]), segments: [0, 0, 0],
                                                threshold: 90, below: true).count, 0)
    }

    /// An `above` rule shades over the level; a segment break ends the run, so shading never
    /// spans a gap or a changed definition.
    func testAnAboveLevelShadesOverItAndStopsAtABreak() {
        let runs = TrendsView.shortfallRuns(points([10, 30, 30, 30]), segments: [0, 0, 0, 1],
                                            threshold: 20, below: false)
        XCTAssertEqual(runs.map { $0.map(\.value) }, [[20, 30, 30]])
    }

    /// A day with a summary but no value has no point, so the line must break at the next
    /// point; `gapBreaks` is that point's date, kept apart from a definition change.
    func testADayWithASummaryButNoValueBreaksTheLine() {
        // Daily points on days 0-3 and 5-6; day 4 had a summary without the figure.
        let dates = days([0, 1, 2, 3, 5, 6])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates), [0, 0, 0, 0, 0, 0])
        XCTAssertEqual(TrendsView.lineSegmentIndices(dates, breaks: days([5])), [0, 0, 0, 0, 1, 1])
    }

    func testChartExportSegmentsBreakAtAGapBreakAndADefinitionChange() {
        let dates = days([0, 1, 2, 3, 5, 6])
        XCTAssertEqual(
            ChartExportView.segments(dates, definitionChanges: days([2]), gapBreaks: days([5])),
            [0, 0, 1, 1, 2, 2])
        XCTAssertEqual(
            ChartExportView.segments(dates, definitionChanges: [], gapBreaks: []),
            [0, 0, 0, 0, 0, 0])
    }

    func testMarkersCloseTogetherShareOneLabel() {
        // Breaks after Dec 1 and Dec 3 in a four-week range: one label, not two printed over
        // each other.
        let range = days([0])[0]...days([28])[0]
        XCTAssertEqual(TrendsView.labelledDefinitionChanges(days([25, 27]), domain: range), [0])
        XCTAssertEqual(TrendsView.labelledDefinitionChanges(days([2, 25, 27]), domain: range),
                       [0, 1])
        XCTAssertEqual(TrendsView.labelledDefinitionChanges([], domain: range), [])
    }

    func testRendererLabelsMarkersALabelWidthApart() {
        XCTAssertEqual(ChartRenderer.labelledMarkers([10, 50, 130, 200], labelWidth: 100), [0, 2])
        XCTAssertEqual(ChartRenderer.labelledMarkers([], labelWidth: 100), [])
    }
}
