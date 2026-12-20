import XCTest
@testable import JamfReports

/// Names from config.yaml reach chart titles, slide footers and score notes, so each is capped
/// and stripped of control and format characters on the way to the screen or the image, and a
/// run of zero-width characters in any text cannot make the row cut do quadratic work.
final class ConfigLabelDisplayTests: XCTestCase {
    private let hostile = "\u{202E}" + String(repeating: "A", count: 100) + "\u{200B}\u{2060}"

    private func assertShown(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        // The 60-character name plus the longest word a label adds ("… connected").
        XCTAssertLessThanOrEqual(text.count, 60 + " connected".count, file: file, line: line)
        for scalar in ["\u{202E}", "\u{200B}", "\u{2060}"] {
            XCTAssertFalse(text.contains(scalar), "format character left in \(text)",
                           file: file, line: line)
        }
    }

    func testTheBenchmarkAndAgentLabelsAreCappedAndStripped() {
        assertShown(TrendSeries.Metric.compliance.displayLabel(benchmarkLabel: hostile))
        assertShown(TrendSeries.Metric.edrAgent.displayLabel(
            benchmarkLabel: nil, edrAgentName: hostile))
        XCTAssertEqual(
            TrendSeries.Metric.edrAgent.displayLabel(
                benchmarkLabel: nil, edrAgentName: "CrowdStrike Falcon"),
            "CrowdStrike Falcon coverage", "a plain name is shown as written")
    }

    func testTheScoreFactorLabelsAreCappedAndStripped() {
        assertShown(SecurityScoreFactor(.agent, weight: 1, target: hostile).label())
        assertShown(SecurityScoreFactor(.mscp, weight: 1, target: hostile).label())
        assertShown(
            SecurityScoreFactor.labels(inBasis: "crowdstrike", edrAgentName: hostile).joined())
        XCTAssertEqual(
            SecurityScoreFactor(.agent, weight: 1, target: "Jamf Protect").label(),
            "Jamf Protect connected")
        // The factor's identity keeps the name as written; only its printed label is cleaned.
        XCTAssertEqual(SecurityScoreFactor(.agent, weight: 1, target: "Jamf Protect").id,
                       "agent:Jamf Protect")
    }

    /// A word wider than the row followed by 30,000 zero-width characters stays linear: the
    /// piece loop measures a bounded run, and `fitted` a bounded prefix.
    func testAZeroWidthRunDoesNotMakeTheRowCutQuadratic() {
        let run = String(repeating: "\u{200B}", count: 30_000)
        let wide = String(repeating: "W", count: 300)

        let start = Date()
        let rows = ChartRenderer.noteRows(wide + run, maxWidth: 400)
        let fitted = ChartRenderer.fitted(wide + run, fontSize: 10, maxWidth: 400)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 5, "a quadratic cut takes minutes on this input")
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(fitted.hasSuffix("…"))
        XCTAssertLessThanOrEqual(
            ChartRenderer.textWidth(fitted, fontSize: 10), 400, "the fitted line fits")
    }
}
