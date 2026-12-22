import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import JamfReports

/// The chart footnote the change-note rewrite shortens, drawn as the workbook and the Present
/// slide draw it: six lines that break on one day, and one line that breaks alone (which reads as
/// it always did); and the Fleet Trend itself, built from workspaces, where the patch break lands
/// on the day the group line first draws the new definition and an upgrader's score says why it
/// stepped. `JRC_PREVIEW_OUT=<folder>` saves each picture as a PNG.
final class ChartFootnoteRenderTests: XCTestCase {

    private let cal = ChartRenderer.chartCalendar()
    private func day(_ text: String) -> Date {
        SummaryJSONParser.dateFormatter.date(from: text)!
    }

    private var days: [Date] {
        ["2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"].map(day)
    }

    private func line(
        _ label: String, _ metric: TrendSeries.Metric, from start: Double, breaksOn: Date?
    ) -> ChartSeries {
        ChartSeries(
            label: label, color: ChartPalette.cgColor(forMetric: metric),
            points: days.enumerated().map { ($1, start + Double($0)) },
            definitionChanges: breaksOn.map { [$0] } ?? [])
    }

    private var flipReason: String {
        Localization.english {
            FleetScope.changeReason(from: "", to: RecordedFleetScope.unmanagedOut)
        }
    }

    private func save(_ png: Data?, as name: String) throws {
        let data = try XCTUnwrap(png, name)
        XCTAssertGreaterThan(data.count, 1_000, name)
        if let folder = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"], !folder.isEmpty {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }

    func testSixLinesBreakingOnOneDayDrawOneShortClauseAndKeepTheReason() throws {
        let flip = day("2026-12-03")
        var lines = [
            line("FileVault %", .fileVault, from: 80, breaksOn: flip),
            line("SIP %", .sip, from: 82, breaksOn: flip),
            line("Firewall %", .firewall, from: 78, breaksOn: flip),
            line("Gatekeeper %", .gatekeeper, from: 84, breaksOn: flip),
            line("OS Current %", .osCurrent, from: 60, breaksOn: flip),
            line("Security Score", .securityScore, from: 70, breaksOn: flip)]
        lines[0].definitionChangeReason = flipReason
        let note = try XCTUnwrap(ChartRenderer.definitionChangeNote(lines, calendar: cal))
        XCTAssertTrue(
            note.hasPrefix("FileVault %, SIP % and 4 more measured differently from Dec 3, 2026: "),
            note)
        XCTAssertTrue(note.hasSuffix("could not be counted again."), note)
        XCTAssertEqual(note.components(separatedBy: "; ").count, 1)
        try save(
            ChartRenderer.lineChart(
                series: lines, yAxis: .percent, title: "Fleet Trend", asOf: days.last),
            as: "chart-six-lines-one-day")
    }

    /// The old case reads as before: one clause, the line named alone, its reason after it.
    func testOneLineBreakingAloneReadsAsItAlwaysDid() throws {
        let flip = day("2026-12-03")
        var patch = line("Patch %", .patch, from: 70, breaksOn: flip)
        patch.definitionChangeReason = "Now weighted by device."
        XCTAssertEqual(
            ChartRenderer.definitionChangeNote([patch], calendar: cal),
            "Patch % measured differently from "
                + "\(ChartRenderer.dayLabel(flip, calendar: cal, withYear: true)): "
                + "Now weighted by device.")
        try save(
            ChartRenderer.lineChart(
                series: [patch], yAxis: .percent, title: "Patch %", asOf: days.last),
            as: "chart-one-line")
        let slide = TrendSlide(
            metric: .patch, title: "Patch %", series: [patch], yAxis: .percent,
            definitionChangeDays: [flip], definitionChangeReason: patch.definitionChangeReason,
            takeaway: nil, source: "jamf-cli", asOf: days.last!, story: .guided)
        let footer = SlideImage.notes(for: .trend(slide)).joined(separator: " | ")
        XCTAssertTrue(
            footer.contains(
                "Patch % measured differently from Dec 3, 2026: Now weighted by device."), footer)
        try save(SlideImage.render(.trend(slide)), as: "slide-one-line")
    }

    private func summary(
        _ date: String, patch: Double, patchBasis: String? = nil, score: Double = 80,
        scoreBasis: String? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: 80, compliancePct: nil, staleCount: nil,
            osCurrentPct: 70, crowdstrikePct: nil, patchPct: patch, source: "jamf-cli",
            sipPct: 82, firewallPct: 78, gatekeeperPct: 84, securityScore: score,
            patchPctBasis: patchBasis, securityScoreBasis: scoreBasis)
    }

    /// Workspace A counts patch per device and scores with the new Checked in rule from Dec 2; B
    /// stays on the old figures through Dec 3, so Dec 2 mixes the two (no patch or score point),
    /// Dec 3 is B alone on the old ones and Dec 4 is A alone on the new ones.
    private func patchAndScoreModel() throws -> FleetWorkbookModel {
        let device = DailySummary.deviceWeightedPatchBasis
        let upgraded = SecurityScoreFactor.basis(SecurityScoreFactor.nativeDefaults)
        let older = SecurityScoreFactor.withoutDefinitionMarks(upgraded)
        let members = [
            ("a", [summary("2026-12-01", patch: 70, scoreBasis: older),
                   summary("2026-12-02", patch: 74, patchBasis: device, scoreBasis: upgraded),
                   summary("2026-12-04", patch: 78, patchBasis: device, scoreBasis: upgraded)]),
            ("b", [summary("2026-12-01", patch: 71, scoreBasis: older),
                   summary("2026-12-02", patch: 72, scoreBasis: older),
                   summary("2026-12-03", patch: 73, scoreBasis: older)]),
        ]
        return try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
    }

    /// Both lines break on Dec 4, where each first draws the new definition, the score's reason
    /// is the Checked in rule, and the footnote says which day the score is not drawn.
    func testTheFleetTrendBreaksPatchWhereTheNewFigureFirstDrawsAndExplainsTheScore() throws {
        let model = try patchAndScoreModel()
        let lines = FleetWorkbookEmitter.trendSeries(model)
        let patch = try XCTUnwrap(lines.first { $0.label == "Patch %" })
        XCTAssertEqual(patch.definitionChanges, [day("2026-12-04")])
        let note = try XCTUnwrap(ChartRenderer.definitionChangeNote(lines, calendar: cal))
        XCTAssertTrue(
            note.contains("Patch % and Security Score measured differently from Dec 4, 2026"), note)
        XCTAssertTrue(note.contains("\"Checked in\" now leaves out Macs"), note)
        let gap = try XCTUnwrap(FleetWorkbookEmitter.scoreGapNote(model))
        XCTAssertEqual(gap, "Security Score is not drawn on Dec 2: its workspaces count "
                       + "\"Checked in\" two ways.")
        XCTAssertFalse(note.contains(".;"), note)
        try save(
            ChartRenderer.lineChart(
                series: lines, yAxis: .percent, title: "Fleet Trend", footnote: gap,
                asOf: day("2026-12-04")),
            as: "fleet-trend-patch-and-score")
    }

    /// The notes the workbook's Fleet Trend (`trendLine`: no as-of date, no facts line) lays out,
    /// as the chart's own layout rows them, and what each row is when it is drawn.
    private func drawnNoteRows(
        _ model: FleetWorkbookModel
    ) -> [(text: String, drawn: String, rect: CGRect)] {
        let size = ChartRenderer.defaultSize
        let lines = FleetWorkbookEmitter.trendSeries(model)
        let byDay = lines.map { ChartRenderer.dailyValues($0, calendar: cal) }
        let days = byDay.flatMap(\.keys)
        let note = ChartRenderer.lineNotes(
            series: lines, footnote: FleetWorkbookEmitter.gapNote(model), asOf: nil,
            calendar: cal, first: days.min()!, last: days.max()!)
        let scale = ChartRenderer.axisScale(
            maxValue: byDay.flatMap(\.values).max() ?? 0, kind: .percent)
        let layout = ChartRenderer.layout(
            size: size, title: "Fleet Trend", legend: lines.map(\.label),
            yLabel: "Percent, or score out of 100",
            yTickLabels: scale.ticks.map { ChartRenderer.tickLabel($0, kind: .percent) },
            xLabelRowCount: 1, footnote: note, facts: nil,
            trailingInset: ChartRenderer.endLabelInset([], size: size))
        return zip(layout.noteLines, layout.notes).map { text, rect in
            (text, ChartRenderer.fitted(
                text, fontSize: ChartRenderer.Style.noteFont, maxWidth: rect.width + 1), rect)
        }
    }

    /// The pixels of the part of a PNG that lies inside `rect` (layout points, top row first;
    /// the picture is at 2x) that are ink, not background.
    private func inkPixels(in png: Data, rect: CGRect) throws -> Int {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let (w, h) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var ink = 0
        for y in Int(rect.minY * 2)..<min(h, Int(rect.maxY * 2)) {
            for x in 0..<w {
                let i = (y * w + x) * 4
                if max(bytes[i], bytes[i + 1], bytes[i + 2]) < 160 { ink += 1 }
            }
        }
        return ink
    }

    /// A chart with no facts line lays out a note that fits one row as that row, byte for byte,
    /// as it did before notes wrapped there: only a note past the row changes.
    func testANoteThatFitsOneRowIsOneRowWithNoFactsLine() {
        func rows(_ note: String?) -> [String] {
            ChartRenderer.layout(
                size: ChartRenderer.defaultSize, title: "Patch %", legend: ["Patch %"],
                yLabel: nil, yTickLabels: ["0%", "100%"], xLabelRowCount: 1, footnote: note
            ).noteLines
        }
        let note = ["As of 2026-12-04", "Patch % measured differently from Dec 4, 2026: Now "
                    + "weighted by device."].joined(separator: ChartRenderer.noteSeparator)
        XCTAssertEqual(rows(note), [note])
        XCTAssertEqual(rows(nil), [])
        XCTAssertEqual(rows(""), [])
    }

    /// With a patch break and a score break on one day, and a gap note for each line, the notes
    /// run past one row. The picture is drawn through `trendLine`, as the workbook draws it.
    func testTheWorkbooksFleetTrendDrawsEveryReasonAndGapNote() throws {
        let model = try patchAndScoreModel()
        let png = try XCTUnwrap(FleetWorkbookEmitter.trendLine(model))
        try save(png, as: "fleet-trend-workbook-notes")
        let rows = drawnNoteRows(model)
        XCTAssertFalse(rows.isEmpty, "set up: the chart has notes")
        for row in rows {
            XCTAssertEqual(row.drawn, row.text, "this row is cut where it is drawn")
            // The layout above is a recomputation; the picture is what the workbook holds.
            XCTAssertGreaterThan(
                try inkPixels(in: png, rect: row.rect), 40, "no text drawn for: \(row.text)")
        }
        let shown = rows.map(\.drawn).joined(separator: " ")
        XCTAssertTrue(shown.contains("\"Checked in\" now leaves out Macs"), shown)
        XCTAssertTrue(shown.contains("Security Score is not drawn on Dec 2"), shown)
    }
}
