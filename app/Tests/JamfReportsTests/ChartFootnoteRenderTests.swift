import Foundation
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
    /// Dec 3 is B alone on the old ones and Dec 4 is A alone on the new ones. Both lines break on
    /// Dec 4, where each first draws the new definition, the score's reason is the Checked in
    /// rule, and the footnote says which day the score is not drawn.
    func testTheFleetTrendBreaksPatchWhereTheNewFigureFirstDrawsAndExplainsTheScore() throws {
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
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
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
}
