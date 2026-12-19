import XCTest
import CoreGraphics
@testable import JamfReports

/// Slide-image extras of `ChartRenderer`: line-end labels and the footer's facts line. Both are
/// opt-in, so a report's chart is drawn as it was before they existed.
final class ChartRendererEndLabelsTests: XCTestCase {

    private func day(_ text: String) -> Date {
        SummaryJSONParser.dateFormatter.date(from: text) ?? .distantPast
    }

    private func series(_ label: String, _ values: [Double], colour: Int = 0) -> ChartSeries {
        ChartSeries(
            label: label, color: ChartPalette.complianceBandColors[colour],
            points: values.enumerated().map { (day("2026-12-0\($0.offset + 1)"), $0.element) })
    }

    private let facts = "2026-12-01 → 2026-12-05 · 5 snapshots  ·  Source: jamf-cli snapshots"

    // MARK: - Opt-in

    func testTheDefaultCallsDrawWithoutLabelsOrAFactsLine() throws {
        let lines = [series("Patch %", [60, 70, 80]), series("Stale %", [20, 15, 10], colour: 1)]
        let asOf = day("2026-12-03")
        XCTAssertEqual(
            try XCTUnwrap(ChartRenderer.lineChart(
                series: lines, yAxis: .percent, title: "T", asOf: asOf)),
            try XCTUnwrap(ChartRenderer.lineChart(
                series: lines, yAxis: .percent, title: "T", asOf: asOf,
                facts: nil, lineEndLabels: false)))
        XCTAssertEqual(
            try XCTUnwrap(ChartRenderer.stackedAreaChart(series: lines, title: "T", asOf: asOf)),
            try XCTUnwrap(ChartRenderer.stackedAreaChart(
                series: lines, title: "T", asOf: asOf, facts: nil)))
        let bars = BarChartData(categories: ["a", "b"], values: [40, 60],
                                colors: [ChartPalette.noDataColor, ChartPalette.noDataColor])
        XCTAssertEqual(
            try XCTUnwrap(ChartRenderer.barChart(
                data: bars, yAxis: .percent, title: "T", asOf: asOf)),
            try XCTUnwrap(ChartRenderer.barChart(
                data: bars, yAxis: .percent, title: "T", asOf: asOf, facts: nil)))
    }

    /// What the report, PDF and workbook charts rely on: with no facts line and no inset the
    /// layout is the one drawn before they existed (footnote 10 pt above the bottom pad, plot
    /// right edge at the right margin). The same chart's image before and after the change was
    /// compared byte for byte by hand; this pins the geometry that decides it.
    func testWithoutFactsOrAnInsetTheLayoutIsTheOldOne() throws {
        let size = ChartRenderer.defaultSize
        let lay = ChartRenderer.layout(
            size: size, title: "T", legend: ["A"], yLabel: "Macs", yTickLabels: ["0", "10"],
            xLabelRowCount: 1, footnote: "note")
        XCTAssertNil(lay.facts)
        let note = try XCTUnwrap(lay.footnote)
        XCTAssertEqual(note.maxY, size.height - ChartRenderer.Style.pad, accuracy: 0.001)
        let rowHeight = ChartRenderer.lineHeight(ChartRenderer.Style.axisFont) + 4
        XCTAssertEqual(lay.plot.maxY, note.minY - 10 - rowHeight - 6, accuracy: 0.001)
        XCTAssertEqual(lay.plot.maxX, size.width - ChartRenderer.Style.rightMargin, accuracy: 0.001)
    }

    func testLabelsAndFactsChangeTheImage() throws {
        let lines = [series("Patch %", [60, 70, 80])]
        let plain = ChartRenderer.lineChart(series: lines, yAxis: .percent, asOf: day("2026-12-03"))
        let labelled = ChartRenderer.lineChart(series: lines, yAxis: .percent,
                                               asOf: day("2026-12-03"), lineEndLabels: true)
        let withFacts = ChartRenderer.lineChart(series: lines, yAxis: .percent,
                                                asOf: day("2026-12-03"), facts: facts)
        XCTAssertNotNil(plain)
        XCTAssertNotEqual(plain, labelled)
        XCTAssertNotEqual(plain, withFacts)
    }

    // MARK: - Line-end labels

    /// The plot and last points of a chart named at its ends, as `drawLineChart` computes them.
    private func placed(names: [String], values: [Double], size: CGSize)
        -> (labels: [ChartRenderer.EndLabel], plot: CGRect)
    {
        let lay = ChartRenderer.layout(
            size: size, title: "Title", legend: [], yLabel: nil, yTickLabels: ["100%"],
            xLabelRowCount: 1, footnote: "note",
            trailingInset: ChartRenderer.endLabelInset(names, size: size))
        let lines = zip(names, values).enumerated().map { index, pair in
            series(pair.0, [pair.1 - 1, pair.1], colour: index % 5)
        }
        let scale = ChartRenderer.axisScale(maxValue: 100, kind: .percent)
        let x = ChartRenderer.xPosition(day("2026-12-02"), first: day("2026-12-01"),
                                        last: day("2026-12-02"), plot: lay.plot)
        let ends = values.enumerated().map { offset, value in
            let y = ChartRenderer.yPosition(value, scale: scale, plot: lay.plot)
            return (index: offset, point: CGPoint(x: x, y: y))
        }
        return (ChartRenderer.endLabels(series: lines, ends: ends, plot: lay.plot, size: size),
                lay.plot)
    }

    /// Labels stay on the canvas inside the padding and inside the plot's height, and no two
    /// touch, even for the longest names and lines that end on the same value.
    func testEndLabelsStayInsideAndApartAtTheLongestNames() {
        let long = String(repeating: "Management profile compliance ", count: 4)
        let names = ["Patch %", long, long + "2", "FileVault %", "Stale %"]
        for size in [ChartRenderer.defaultSize, CGSize(width: 640, height: 360)] {
            let (labels, plot) = placed(names: names, values: [100, 99, 99, 98, 2], size: size)
            XCTAssertEqual(labels.count, names.count)
            for label in labels {
                XCTAssertLessThanOrEqual(label.rect.maxX, size.width - ChartRenderer.Style.pad,
                                         "\(label.text) runs past the padding at \(size)")
                XCTAssertGreaterThanOrEqual(label.rect.minY, plot.minY)
                XCTAssertLessThanOrEqual(label.rect.maxY, plot.maxY)
                XCTAssertLessThanOrEqual(
                    ChartRenderer.textWidth(label.text, fontSize: ChartRenderer.Style.legendFont),
                    ChartRenderer.endLabelCap)
            }
            for (index, a) in labels.enumerated() {
                for b in labels[(index + 1)...] {
                    XCTAssertFalse(a.rect.intersects(b.rect), "\(a.text) overlaps \(b.text)")
                }
            }
            XCTAssertTrue(labels[1].text.hasSuffix("…"), "a long name is cut with an ellipsis")
            XCTAssertEqual(labels[0].text, "Patch %", "a short name is not cut")
        }
    }

    func testTheInsideOfThePlotLosesOnlyTheRoomTheLabelsNeed() {
        let size = ChartRenderer.defaultSize
        func plotWidth(_ names: [String]) -> CGFloat {
            ChartRenderer.layout(
                size: size, title: nil, legend: [], yLabel: nil, yTickLabels: ["0"],
                xLabelRowCount: 1, footnote: nil,
                trailingInset: ChartRenderer.endLabelInset(names, size: size)).plot.width
        }
        XCTAssertEqual(ChartRenderer.endLabelInset([], size: size), 0)
        XCTAssertLessThan(plotWidth(["Patch %"]), plotWidth([]))
        XCTAssertGreaterThan(plotWidth([String(repeating: "W", count: 200)]), size.width / 2,
                             "the longest name is capped, so the plot keeps most of the width")
    }

    // MARK: - Facts line

    func testTheFactsLineSitsAboveTheNotesAndNothingOverlaps() {
        for size in [ChartRenderer.defaultSize, CGSize(width: 640, height: 360)] {
            let lay = ChartRenderer.layout(
                size: size, title: "T", legend: ["A"], yLabel: "Macs", yTickLabels: ["0", "10"],
                xLabelRowCount: 1, footnote: "Measured differently from 3 Dec 2026", facts: facts)
            guard let factsRect = lay.facts, let noteRect = lay.footnote else {
                return XCTFail("both footer lines are laid out at \(size)")
            }
            XCTAssertLessThanOrEqual(factsRect.maxY, noteRect.minY)
            XCTAssertEqual(
                factsRect.width,
                ChartRenderer.textWidth(facts, fontSize: ChartRenderer.Style.noteFont),
                accuracy: 0.5, "the facts line is not the part that gets cut at \(size)")
            let canvas = CGRect(origin: .zero, size: size)
            let rects = lay.allRects
            for (index, a) in rects.enumerated() {
                XCTAssertTrue(canvas.contains(a), "\(a) leaves the canvas")
                for b in rects[(index + 1)...] {
                    XCTAssertFalse(a.intersects(b), "\(a) overlaps \(b)")
                }
            }
        }
    }

    func testAFactsLineAloneTakesTheFootnotesPlaceAndAnImageWithoutOneIsUnchanged() throws {
        let size = ChartRenderer.defaultSize
        func layout(note: String?, facts: String?) -> ChartRenderer.Layout {
            ChartRenderer.layout(size: size, title: nil, legend: [], yLabel: nil,
                                 yTickLabels: ["0"], xLabelRowCount: 1, footnote: note,
                                 facts: facts)
        }
        let noteOnly = layout(note: "note", facts: nil)
        let factsOnly = layout(note: nil, facts: "facts")
        XCTAssertEqual(try XCTUnwrap(factsOnly.facts).minY, try XCTUnwrap(noteOnly.footnote).minY)
        XCTAssertEqual(factsOnly.plot, noteOnly.plot)
        XCTAssertNil(noteOnly.facts)
        XCTAssertLessThan(layout(note: "note", facts: "facts").plot.height, noteOnly.plot.height)
    }

    /// With a facts line the as-of date moves into it, so it is said once.
    func testFooterLinesSayTheDateOnce() {
        let asOf = day("2026-12-03")
        let with = ChartRenderer.footerLines(asOf: asOf, facts: "Source: x")
        XCTAssertEqual(with.facts, "As of 2026-12-03  ·  Source: x")
        XCTAssertNil(with.notesAsOf)
        let without = ChartRenderer.footerLines(asOf: asOf, facts: nil)
        XCTAssertNil(without.facts)
        XCTAssertEqual(without.notesAsOf, asOf)
        XCTAssertEqual(ChartRenderer.footerLines(asOf: nil, facts: "Source: x").facts, "Source: x")
    }

    // MARK: - Previews

    /// Writes slide-style charts to `JRC_CHART_PREVIEW_DIR` for a person to look at: four long
    /// names that end together, at the slide's width and at a narrow one, and the band chart's
    /// footer. Skipped unless that variable names a folder.
    func testWriteSlideStylePreviewsWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["JRC_CHART_PREVIEW_DIR"], !dir.isEmpty
        else { throw XCTSkip("set JRC_CHART_PREVIEW_DIR to write chart previews") }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let names = ["Management profile compliance, signed in", "Patch %", "FileVault %",
                     "Security agent connected on every Mac in the main office"]
        let lines = zip(names, [[88, 90, 91, 91, 92], [89, 91, 91, 92, 92],
                                [91, 90, 92, 92, 92], [60, 70, 80, 85, 95]]).enumerated().map {
            ChartSeries(label: $0.element.0, color: ChartPalette.complianceBandColors[$0.offset],
                        points: $0.element.1.enumerated().map {
                            (day("2026-12-0\($0.offset + 1)"), Double($0.element))
                        })
        }
        for (name, size) in [("wide", ChartRenderer.defaultSize),
                             ("narrow", CGSize(width: 640, height: 360))] {
            let png = ChartRenderer.lineChart(
                series: lines, yAxis: .percent, size: size, title: "Security Metric Trends",
                footnote: "Patch % measured differently from Dec 3, 2026: the rule changed.",
                asOf: day("2026-12-05"), facts: facts, lineEndLabels: true)
            try XCTUnwrap(png).write(to: out.appendingPathComponent("end-labels-\(name).png"))
        }
        let band = ChartRenderer.stackedAreaChart(
            series: lines, title: "Compliance bands", asOf: day("2026-12-05"), facts: facts)
        try XCTUnwrap(band).write(to: out.appendingPathComponent("facts-stacked.png"))
    }
}
