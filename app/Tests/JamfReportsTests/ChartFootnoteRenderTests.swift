import Foundation
import XCTest
@testable import JamfReports

/// The chart footnote the change-note rewrite shortens, drawn as the workbook and the Present
/// slide draw it: six lines that break on one day, and one line that breaks alone (which reads as
/// it always did). `JRC_PREVIEW_OUT=<folder>` saves each picture as a PNG.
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
}
