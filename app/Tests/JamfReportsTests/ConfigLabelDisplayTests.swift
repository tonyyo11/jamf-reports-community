import XCTest
@testable import JamfReports

/// Names from config.yaml reach chart titles, slide footers and score notes, so each is capped
/// and stripped of control and format characters on the way to the screen or the image, and a
/// run of zero-width characters in any text cannot make the row cut do quadratic work.
final class ConfigLabelDisplayTests: XCTestCase {
    private let hostile = "\u{202E}" + String(repeating: "A", count: 100) + "\u{200B}\u{2060}"

    /// `extra` is what the label's own template adds around the name (" connected" by default).
    private func assertShown(_ text: String, extra: Int = 10, file: StaticString = #filePath,
                             line: UInt = #line) {
        XCTAssertLessThanOrEqual(text.count, 60 + extra, file: file, line: line)
        // An empty or fully stripped label would pass the checks below: the name must be kept.
        XCTAssertTrue(text.contains(String(repeating: "A", count: 20)),
                      "the name is gone from \(text)", file: file, line: line)
        for scalar in [0x202E, 0x200B, 0x2060] as [UInt32] {
            XCTAssertFalse(text.unicodeScalars.contains { $0.value == scalar },
                           "format character left in \(text)", file: file, line: line)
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
        XCTAssertEqual(SecurityScoreFactor(.agent, weight: 1, target: hostile).id,
                       "agent:" + hostile)
    }

    func testAnAgentNameAndColumnAreShownCleanAndKeepTheirIdentity() {
        let agent = SecurityAgent(name: hostile, installed: 3, pct: 50, column: hostile, trend: nil)
        assertShown(agent.displayName)
        assertShown(agent.displayColumn)
        XCTAssertEqual(agent.id, hostile, "the name stays as written for identity")
        assertShown(DeviceRisk.Factor.securityAgentDisconnected
            .displayLabel(agentName: hostile, agentNames: []), extra: 20)
        assertShown(DeviceRisk.Factor.securityAgentDisconnected
            .remediation(agentName: hostile, agentNames: []), extra: 40)
    }

    /// A word wider than the row followed by 30,000 zero-width characters stays linear: the
    /// piece loop measures a bounded run, and `fitted` a bounded prefix.
    func testAZeroWidthRunDoesNotMakeTheRowCutQuadratic() throws {
        let wide = String(repeating: "W", count: 300)

        // A square takes minutes at the large size; ten times the run must cost under about
        // twenty times as much.
        try CostGrowth.assertLinear(small: 3_000, large: 30_000, "zero-width run:") { length in
            let text = wide + String(repeating: "\u{200B}", count: length)
            var rows: [String] = []
            var fitted = ""
            let elapsed = CostGrowth.seconds {
                rows = ChartRenderer.noteRows(text, maxWidth: 400)
                fitted = ChartRenderer.fitted(text, fontSize: 10, maxWidth: 400)
            }
            XCTAssertFalse(rows.isEmpty)
            XCTAssertTrue(fitted.hasSuffix("…"))
            XCTAssertLessThanOrEqual(
                ChartRenderer.textWidth(fitted, fontSize: 10), 400, "the fitted line fits")
            return elapsed
        }
    }
}
