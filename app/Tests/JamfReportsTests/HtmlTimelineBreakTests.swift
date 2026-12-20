import Foundation
import XCTest
@testable import JamfReports

/// The HTML report's trend lines break where the Trends screen and the workbook's charts do: on a
/// day a figure was counted over other devices (unmanaged devices left out or counted again), and
/// a sentence under the chart and a column in the daily table say which lines and why.
final class HtmlTimelineBreakTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 5)

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-html-break-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("snapshots/summaries"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: tmp.appendingPathComponent("jamf-cli-data"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func write(_ date: String, scope: RecordedFleetScope?) throws {
        let summary = DailySummary(
            date: date, totalDevices: 10, fileVaultPct: 90, compliancePct: 70, staleCount: nil,
            osCurrentPct: 80, crowdstrikePct: nil, patchPct: 70, source: "jamf-cli", sipPct: 95,
            fleetScope: scope)
        try JSONEncoder().encode(summary).write(
            to: tmp.appendingPathComponent("snapshots/summaries/summary_\(date).json"))
    }

    private var report: HtmlReport {
        HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: tmp.appendingPathComponent("jamf-cli-data", isDirectory: true))
    }

    private func polylines(_ svg: String) -> Int {
        svg.components(separatedBy: "<polyline").count - 1
    }

    func testAFlipOfTheSwitchStartsANewStrokeForEachScopedLine() throws {
        try write("2026-12-01", scope: nil)
        try write("2026-12-02", scope: nil)
        try write("2026-12-03", scope: Self.kept)
        try write("2026-12-04", scope: Self.kept)
        let snapshots = report.loadSummarySnapshots().snapshots
        let svg = report.renderTimelineSVG(summaries: snapshots)
        // FileVault and SIP count Macs, so each is two strokes; Compliance counts the fleet
        // either way, so it stays one.
        XCTAssertEqual(polylines(svg), 5, svg)
        XCTAssertEqual(
            HtmlReport.timelineBreaks(snapshots)[.fileVault], ["2026-12-03"])
        XCTAssertEqual(HtmlReport.timelineBreaks(snapshots)[.compliance], [])
    }

    /// Past `timelineDotLimit` days only the last point has a dot, so a day that is alone in its
    /// stroke (the switch on for one day) would vanish with no line to show it.
    func testADayAloneInItsStrokeKeepsItsDotOnALongSeries() throws {
        let days = (1 ... 30).map { String(format: "2026-11-%02d", $0) }
            + (1 ... 10).map { String(format: "2026-12-%02d", $0) }
        for day in days { try write(day, scope: day == "2026-11-20" ? Self.kept : nil) }
        let snapshots = report.loadSummarySnapshots().snapshots
        XCTAssertGreaterThan(snapshots.count, HtmlReport.timelineDotLimit)
        let svg = report.renderTimelineSVG(summaries: snapshots)
        // FileVault and SIP: the last point and the lone day each; Compliance: the last point.
        XCTAssertEqual(svg.components(separatedBy: "<circle").count - 1, 5, svg)
    }

    func testTheSectionSaysWhichLinesBrokeAndWhyAndMarksTheDay() throws {
        try write("2026-12-01", scope: nil)
        try write("2026-12-02", scope: Self.kept)
        let html = report.buildTimelineSection().html
        XCTAssertTrue(
            html.contains("FileVault % and SIP % measured differently from Dec 2, 2026: "), html)
        XCTAssertTrue(html.contains("Unmanaged devices are left out from this day"), html)
        XCTAssertTrue(html.contains("<th scope=\"col\">Measured differently</th>"), html)
        XCTAssertTrue(html.contains("<td>FileVault %, SIP %</td>"), html)
    }

    func testTheNoteIsEnglishAndOnTheAriaLabelToo() throws {
        try write("2026-12-01", scope: nil)
        try write("2026-12-02", scope: Self.kept)
        let snapshots = report.loadSummarySnapshots().snapshots
        let note = try XCTUnwrap(HtmlReport.timelineBreakNote(snapshots))
        XCTAssertFalse(note.hasSuffix("."), note)
        let svg = report.renderTimelineSVG(summaries: snapshots)
        XCTAssertTrue(svg.contains("aria-label=\"Historical metric trends"), svg)
        XCTAssertTrue(svg.contains("measured differently from Dec 2, 2026"), svg)
    }

    /// The HTML report is English whatever the app's language. Under test the catalog is absent,
    /// so only the pseudo-localization marks a reason or a sentence that escaped its wrapper.
    func testTheSentenceAndTheReasonStayEnglishUnderPseudoLocalization() throws {
        try write("2026-12-01", scope: nil)
        try write("2026-12-02", scope: Self.kept)
        try Localization.$isPseudo.withValue(true) {
            XCTAssertTrue(FleetScope.changeReason(from: "", to: RecordedFleetScope.unmanagedOut)
                .contains("\u{27E6}"), "the control: unwrapped text is marked")
            let snapshots = report.loadSummarySnapshots().snapshots
            let note = try XCTUnwrap(HtmlReport.timelineBreakNote(snapshots))
            XCTAssertFalse(note.contains("\u{27E6}"), note)
            let html = report.buildTimelineSection().html
            XCTAssertTrue(html.contains("Measured differently"), html)
            XCTAssertFalse(html.contains("\u{27E6}"), html)
        }
    }

    func testAFleetThatNeverChangedHasNoNoteNoColumnAndOneStrokePerLine() throws {
        try write("2026-12-01", scope: nil)
        try write("2026-12-02", scope: nil)
        try write("2026-12-03", scope: nil)
        let snapshots = report.loadSummarySnapshots().snapshots
        XCTAssertNil(HtmlReport.timelineBreakNote(snapshots))
        XCTAssertEqual(polylines(report.renderTimelineSVG(summaries: snapshots)), 3)
        let html = report.buildTimelineSection().html
        XCTAssertFalse(html.contains("Measured differently"), html)
    }

    /// A hand-written file the strict decoder refuses has no basis, so no line breaks at it.
    func testADayThatDoesNotDecodeAsASummaryBreaksNothing() {
        func snap(_ date: String, left: Int?) -> HtmlReport.SummarySnapshot {
            HtmlReport.SummarySnapshot(
                date: date, totalDevices: 10, fileVaultPct: 90, sipPct: 95, compliancePct: 70,
                macsLeftOut: left)
        }
        let snapshots = [snap("2026-12-01", left: nil), snap("2026-12-02", left: 5)]
        XCTAssertEqual(HtmlReport.timelineBreaks(snapshots)[.fileVault], [])
        XCTAssertNil(HtmlReport.timelineBreakNote(snapshots))
    }
}
