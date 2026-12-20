import XCTest
import CoreGraphics
import ImageIO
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

    /// What the report, PDF and workbook charts rely on: with no facts line and no inset, and a
    /// note that fits one row, the layout is the one drawn before they existed (footnote 10 pt
    /// above the bottom pad, plot right edge at the right margin). The same chart's image
    /// before and after the change was compared byte for byte by hand; this pins the geometry
    /// that decides it.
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
        let plain = try XCTUnwrap(ChartRenderer.lineChart(
            series: lines, yAxis: .percent, asOf: day("2026-12-03")))
        let labelled = try XCTUnwrap(ChartRenderer.lineChart(
            series: lines, yAxis: .percent, asOf: day("2026-12-03"), lineEndLabels: true))
        let withFacts = try XCTUnwrap(ChartRenderer.lineChart(
            series: lines, yAxis: .percent, asOf: day("2026-12-03"), facts: facts))
        XCTAssertNotEqual(plain, labelled)
        XCTAssertNotEqual(plain, withFacts)
    }

    /// RGBA pixels of a PNG, top row first, at the PNG's own (2x) size.
    private func pixels(_ png: Data) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let (w, h) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (bytes, w, h)
    }

    /// The labelled image holds a swatch in the line's colour and the name in ink, right of the
    /// last plotted point, where the line itself no longer reaches.
    func testAnEndLabelDrawsItsSwatchAndNameRightOfTheLastPoint() throws {
        let size = ChartRenderer.defaultSize
        let lines = [series("Patch %", [60, 70, 80], colour: 3)]
        let asOf = day("2026-12-03")
        let labelled = try XCTUnwrap(ChartRenderer.lineChart(
            series: lines, yAxis: .percent, size: size, asOf: asOf, lineEndLabels: true))
        // The plot's right edge does not depend on the tick labels or the footer; the last day
        // sits a little inside it.
        let plot = ChartRenderer.layout(
            size: size, title: nil, legend: [], yLabel: nil, yTickLabels: ["100%"],
            xLabelRowCount: 1, footnote: nil,
            trailingInset: ChartRenderer.endLabelInset(["Patch %"], size: size)).plot
        let lastX = ChartRenderer.xPosition(
            day("2026-12-03"), first: day("2026-12-01"), last: day("2026-12-03"), plot: plot)
        let swatchX = lastX + 8
        let textX = swatchX + ChartRenderer.Style.swatch + ChartRenderer.Style.swatchGap
        // Below the plot sit the date labels and the footer; the swatch is inside the plot's rows.
        let band = (min: Int(size.height * 0.05 * 2), max: Int(size.height * 0.8 * 2))

        func count(_ png: Data, from x0: CGFloat, to x1: CGFloat,
                   where match: (Int, Int, Int) -> Bool) throws -> Int {
            let (bytes, w, _) = try pixels(png)
            var total = 0
            for y in band.min..<band.max {
                for x in Int(x0 * 2)..<min(w, Int(x1 * 2)) {
                    let i = (y * w + x) * 4
                    if match(Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2])) { total += 1 }
                }
            }
            return total
        }
        let coloured = { (r: Int, g: Int, b: Int) in max(r, g, b) - min(r, g, b) > 40 }
        let dark = { (r: Int, g: Int, b: Int) in max(r, g, b) < 90 }
        let swatchEnd = swatchX + ChartRenderer.Style.swatch
        // The swatch is a filled square: most of its pixels are the line's colour.
        let swatchPixels = Int(ChartRenderer.Style.swatch * ChartRenderer.Style.swatch * 4)
        XCTAssertGreaterThan(try count(labelled, from: swatchX, to: swatchEnd, where: coloured),
                             swatchPixels / 2)
        XCTAssertGreaterThan(
            try count(labelled, from: textX, to: size.width - ChartRenderer.Style.pad,
                      where: dark), 20, "the name is drawn in ink")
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

    /// The notes of a slide image that run past one row go on a second, so the reason a
    /// definition changed is read whole, not cut at the right edge; no row is cut when each part
    /// fits one.
    func testLongNotesTakeMoreRowsInsteadOfBeingCut() throws {
        let size = ChartRenderer.defaultSize
        let reason = "Unmanaged devices measured differently from 2026-11-12: Unmanaged "
            + "devices are left out from this day. Before, every device counted, and those "
            + "days could not be counted again."
        let takeaway = "Compliance rose 4.1 points over the 30 days drawn, from 71.2% to 75.3%."
        let note = [reason, takeaway, "One day drawn"]
            .joined(separator: ChartRenderer.noteSeparator)
        let maxWidth = size.width - 2 * ChartRenderer.Style.pad
        XCTAssertGreaterThan(
            ChartRenderer.textWidth(note, fontSize: ChartRenderer.Style.noteFont), maxWidth,
            "the fixture is longer than one row")
        let lay = ChartRenderer.layout(
            size: size, title: "T", legend: ["A"], yLabel: "Macs", yTickLabels: ["0", "10"],
            xLabelRowCount: 1, footnote: note, facts: facts)
        XCTAssertGreaterThan(lay.noteLines.count, 1)
        XCTAssertEqual(lay.notes.count, lay.noteLines.count)
        XCTAssertEqual(lay.noteLines.joined(separator: ChartRenderer.noteSeparator), note,
                       "every part is drawn, in order")
        let rowRoom = size.width - lay.plot.minX - ChartRenderer.Style.pad
        for (line, rect) in zip(lay.noteLines, lay.notes) {
            XCTAssertLessThanOrEqual(
                ChartRenderer.textWidth(line, fontSize: ChartRenderer.Style.noteFont), rowRoom,
                "\(line) fits its row")
            XCTAssertEqual(rect.width, ChartRenderer.textWidth(
                line, fontSize: ChartRenderer.Style.noteFont), accuracy: 0.5)
        }
        let canvas = CGRect(origin: .zero, size: size)
        let rects = lay.allRects
        for (index, a) in rects.enumerated() {
            XCTAssertTrue(canvas.contains(a), "\(a) leaves the canvas")
            for b in rects[(index + 1)...] {
                XCTAssertFalse(a.intersects(b), "\(a) overlaps \(b)")
            }
        }
        // A part wider than a row wraps by words onto the next rows, none of them past the room
        // and no word dropped; the rows never pass the cap, the last taking the rest.
        let wide = String(repeating: "wide words ", count: 12)
        let wrapped = ChartRenderer.noteRows(wide, maxWidth: 600)
        XCTAssertEqual(wrapped.count, 2)
        for row in wrapped {
            XCTAssertLessThanOrEqual(
                ChartRenderer.textWidth(row, fontSize: ChartRenderer.Style.noteFont), 600, row)
        }
        XCTAssertEqual(wrapped.joined(separator: " "), wide.trimmingCharacters(in: .whitespaces))
        let wider = String(repeating: "wide words ", count: 40)
        XCTAssertEqual(
            ChartRenderer.noteRows(wider, maxWidth: 600).count, ChartRenderer.maxNoteRows)
        let many = (1...12).map { "part \($0) of a note that is fairly long" }
            .joined(separator: ChartRenderer.noteSeparator)
        XCTAssertEqual(ChartRenderer.noteRows(many, maxWidth: 300).count, ChartRenderer.maxNoteRows)
        XCTAssertEqual(ChartRenderer.noteRows(nil, maxWidth: 300), [])
    }

    /// A word wider than a row is cut at character boundaries, so every row but the last fits
    /// and only the last is ever cut where it is drawn: a 200-character label, a zero width and
    /// a row narrower than one character each end, with no row lost before the cap.
    func testAWordWiderThanARowIsCutAtCharacterBoundaries() {
        func width(_ text: String) -> CGFloat {
            ChartRenderer.textWidth(text, fontSize: ChartRenderer.Style.noteFont)
        }
        let label = String(repeating: "Wide", count: 50)
        XCTAssertEqual(label.count, 200)
        let room: CGFloat = 200
        XCTAssertGreaterThan(width(label), 3 * room, "the fixture runs past three rows")
        let rows = ChartRenderer.noteRows(label, maxWidth: room)
        XCTAssertEqual(rows.count, ChartRenderer.maxNoteRows)
        for row in rows.dropLast() {
            XCTAssertLessThanOrEqual(width(row), room, "\(row) fits its row")
            XCTAssertFalse(row.contains(" "), "a cut inside a word adds no space")
        }
        XCTAssertTrue(label.hasPrefix(rows[0] + rows[1]), "the cuts keep the word's order")
        // A shorter word: three rows or fewer, nothing dropped and every row but the last inside
        // the room.
        let word = String(repeating: "Wide", count: 15)
        let short = ChartRenderer.noteRows("a " + word + " b", maxWidth: room)
        XCTAssertLessThanOrEqual(short.count, ChartRenderer.maxNoteRows)
        XCTAssertEqual(short.joined().replacingOccurrences(of: " ", with: ""), "a" + word + "b")
        for row in short.dropLast() { XCTAssertLessThanOrEqual(width(row), room, row) }
        // No room at all: one character a row, and the loop still ends at the cap.
        for zero in [CGFloat(0), -5, 1] {
            XCTAssertEqual(
                ChartRenderer.noteRows(label, maxWidth: zero).count, ChartRenderer.maxNoteRows)
        }
    }

    /// Every row of a wrapped footer is drawn, not only the first, at the slide's width and a
    /// narrow one: each row's strip of the image holds ink.
    func testEveryNoteRowIsDrawn() throws {
        let note = [String(repeating: "A long definition-change reason, word after word. ",
                           count: 3),
                    "A takeaway that follows it on a row of its own, also fairly long.",
                    "One day drawn"].joined(separator: ChartRenderer.noteSeparator)
        let lines = [series("Patch %", [60, 70, 80])]
        for size in [ChartRenderer.defaultSize, CGSize(width: 640, height: 360)] {
            let png = try XCTUnwrap(ChartRenderer.lineChart(
                series: lines, yAxis: .percent, size: size, footnote: note,
                asOf: day("2026-12-03"), facts: facts, lineEndLabels: true))
            let lay = ChartRenderer.layout(
                size: size, title: nil, legend: [], yLabel: nil, yTickLabels: ["0"],
                xLabelRowCount: 1, footnote: note, facts: facts)
            XCTAssertGreaterThan(lay.notes.count, 1, "\(size) wraps")
            let (bytes, w, _) = try pixels(png)
            for rect in lay.notes + [try XCTUnwrap(lay.facts)] {
                var ink = 0
                for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) {
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        if max(bytes[i], bytes[i + 1], bytes[i + 2]) < 160 { ink += 1 }
                    }
                }
                XCTAssertGreaterThan(ink, 40, "no text in \(rect) at \(size)")
            }
        }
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
        // A notes line too long for one row, wrapped onto the rows below the facts line.
        let longNote = [
            "Management profile compliance, signed in measured differently from Dec 3, 2026: "
                + "Unmanaged devices are left out from this day. Before, every device counted, and "
                + "those days could not be counted again.",
            "Down 6 devices over the 5 days drawn, from 9 to 3, the lowest in the range.",
        ].joined(separator: ChartRenderer.noteSeparator)
        for (name, size) in [("wide", ChartRenderer.defaultSize),
                             ("narrow", CGSize(width: 640, height: 360))] {
            let png = ChartRenderer.lineChart(
                series: lines, yAxis: .percent, size: size, title: "Security Metric Trends",
                footnote: longNote, asOf: day("2026-12-05"), facts: facts, lineEndLabels: true)
            try XCTUnwrap(png).write(to: out.appendingPathComponent("wrapped-footer-\(name).png"))
        }
        let band = ChartRenderer.stackedAreaChart(
            series: lines, title: "Compliance bands", asOf: day("2026-12-05"), facts: facts)
        try XCTUnwrap(band).write(to: out.appendingPathComponent("facts-stacked.png"))
    }
}
