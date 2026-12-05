import XCTest
@testable import JamfReports

/// `charts.story`: what each level adds to a chart, in the app and the workbook.
final class ChartStoryTests: XCTestCase {

    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_788_000_000 + Double(offset) * 86_400)
    }

    private func points(_ values: [Double]) -> [TrendHighlights.Point] {
        values.enumerated().map { TrendHighlights.Point(date: day($0.offset), value: $0.element) }
    }

    // MARK: - Highlights

    /// A value on the level does not count: the alert does not fire there.
    func testCountPastAnAlertLevel() {
        let values: [Double] = [70, 68, 66, 69, 71]
        XCTAssertEqual(TrendHighlights.countPast(values, threshold: 68, below: true), 1)
        XCTAssertEqual(TrendHighlights.countPast(values, threshold: 68, below: false), 3)
        XCTAssertEqual(TrendHighlights.countPast([], threshold: 68, below: true), 0)
    }

    func testHighLowAndLargestChange() throws {
        let line = points([70, 72, 60, 80, 79])
        let h = try XCTUnwrap(TrendHighlights.compute(line, segments: [0, 0, 0, 0, 0]))
        XCTAssertEqual(h.high, line[3])
        XCTAssertEqual(h.low, line[2])
        XCTAssertEqual(h.largestChange?.from, line[2])
        XCTAssertEqual(h.largestChange?.to, line[3])
    }

    /// A move across a segment break (a gap or a changed definition) is not a change.
    func testTheLargestChangeNeverSpansABreak() throws {
        let line = points([70, 74, 90, 91])
        let h = try XCTUnwrap(TrendHighlights.compute(line, segments: [0, 0, 1, 1]))
        XCTAssertEqual(h.largestChange?.from, line[0], "the 16-point jump at the break is not a change")
        XCTAssertEqual(h.largestChange?.to, line[1])
    }

    func testAFlatOrSinglePointLineHasNoHighlights() {
        XCTAssertNil(TrendHighlights.compute(points([50, 50, 50]), segments: [0, 0, 0]))
        XCTAssertNil(TrendHighlights.compute(points([50]), segments: [0]))
    }

    // MARK: - Workbook footnotes

    private func series(_ values: [Double]) -> ChartSeries {
        ChartSeries(label: "Patch %", color: ChartPalette.cgColor(hex: 0x000000),
                    points: values.enumerated().map { (day($0.offset), $0.element) })
    }

    func testFootnoteFollowsTheStoryLevel() throws {
        let line = series([70, 60, 82])
        XCTAssertNil(ChartRenderer.storyNote([line], yAxis: .percent, format: .standard,
                                             story: .plain))
        let guided = try XCTUnwrap(ChartRenderer.storyNote(
            [line], yAxis: .percent, format: .standard, story: .guided))
        XCTAssertTrue(guided.hasPrefix("Patch rose from 70.0% to 82.0%"))
        XCTAssertFalse(guided.contains("High"))
        let annotated = try XCTUnwrap(ChartRenderer.storyNote(
            [line], yAxis: .percent, format: .standard, story: .annotated))
        XCTAssertTrue(annotated.hasPrefix(guided))
        XCTAssertTrue(annotated.contains("High 82.0%"))
        XCTAssertTrue(annotated.contains("low 60.0%"))
        XCTAssertTrue(annotated.contains("largest change +22.0 pp"))
    }

    /// Two lines on one chart get the takeaways only: highlights for both would not fit.
    func testAnnotatedHighlightsOnlyASingleLine() throws {
        let note = try XCTUnwrap(ChartRenderer.storyNote(
            [series([70, 82]), series([90, 91])], yAxis: .percent, format: .standard,
            story: .annotated))
        XCTAssertFalse(note.contains("High"))
    }

    // MARK: - Ranked lists

    func testConcentrationSaysHowMuchTheShownRulesHold() {
        XCTAssertEqual(
            OverviewView.concentrationText(shown: [30, 20, 10], ruleCount: 8, totalFailures: 80,
                                           format: .standard),
            "The top 3 of 8 failing rules hold 75.0% of all failures.")
        XCTAssertNil(OverviewView.concentrationText(shown: [30, 20], ruleCount: 2,
                                                    totalFailures: 50, format: .standard),
                     "every rule shown: the share would be all of them")
        XCTAssertNil(OverviewView.concentrationText(shown: [], ruleCount: 4, totalFailures: 0,
                                                    format: .standard))
    }

    // MARK: - Config Doctor

    func testDoctorNamesAStoryOrPaletteTheAppDoesNotUse() throws {
        func rows(_ yaml: String) throws -> [String] {
            ConfigDoctorService.chartStyleValueRows(try ConfigLoader.rawMapping(fromYAML: yaml))
                .map(\.id)
        }
        XCTAssertEqual(try rows("charts:\n  story: Annotated\n  palette: color_blind_safe\n"), [])
        XCTAssertEqual(try rows("charts:\n  save_png: true\n"), [])
        XCTAssertEqual(try rows("charts:\n  story: loud\n  palette: rainbow\n"),
                       ["config.value.charts.story", "config.value.charts.palette"])
        XCTAssertEqual(try rows("charts:\n  story: 3\n"), ["config.value.charts.story"])
    }
}
