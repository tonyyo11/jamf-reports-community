import XCTest
@testable import JamfReports

/// An agent below the at-risk line drew its bar and track in the warn colour, and said why only
/// when the fleet size was known ("53 not installed"). With no fleet total the card was a warn
/// colour and nothing else.
final class AgentRiskNoteTests: XCTestCase {
    private func agent(pct: Double, installed: Int = 47) -> SecurityAgent {
        SecurityAgent(
            name: "Test Agent", installed: installed, pct: pct, column: "Test - Status",
            trend: .flat)
    }

    func testAnAtRiskAgentAlwaysSaysSo() {
        XCTAssertEqual(
            agentRiskNote(agent: agent(pct: 47), fleetCount: 100, format: .standard),
            "53 not installed",
            "the count says it when the fleet is known")
        XCTAssertEqual(
            agentRiskNote(agent: agent(pct: 47), fleetCount: 0, format: .standard),
            "Coverage below 80.0%", "a word stands in for the colour when it is not")
        XCTAssertEqual(
            agentRiskNote(agent: agent(pct: 47), fleetCount: 0, format: .whole),
            "Coverage below 80%", "the line prints as display.percent_decimals says")
    }

    /// The coverage prints beside the 80 line the card compares it with, so 79.6 at whole
    /// precision keeps a decimal instead of reading "80%" under a warn colour and "below 80%".
    func testCoverageBesideTheLineIsNotRoundedOntoIt() {
        XCTAssertEqual(agent(pct: 79.6).coverageText(.whole), "79.6%")
        XCTAssertEqual(agent(pct: 80.4).coverageText(.whole), "80.4%")
        XCTAssertEqual(agent(pct: 47).coverageText(.whole), "47%", "far from the line: as set")
        XCTAssertEqual(agent(pct: 79.6).coverageNumberText(.whole), "79.6")
        let spoken = agentCardAccessibilityLabel(
            agent: agent(pct: 79.6), fleetCount: 0, format: .whole)
        XCTAssertTrue(spoken.contains(": 79.6% coverage"), spoken)
    }

    func testAnAgentAtOrAboveTheLineSaysNothing() {
        XCTAssertNil(agentRiskNote(agent: agent(pct: 80), fleetCount: 100, format: .standard))
        XCTAssertNil(agentRiskNote(agent: agent(pct: 99), fleetCount: 0, format: .standard))
    }

    func testTheNoteIsSpokenAndTranslated() {
        let spoken = agentCardAccessibilityLabel(
            agent: agent(pct: 47), fleetCount: 0, format: .standard)
        XCTAssertTrue(spoken.hasSuffix("Coverage below 80.0%"), spoken)
        let marked = Localization.$isPseudo.withValue(true) {
            agentRiskNote(agent: agent(pct: 47), fleetCount: 0, format: .standard) ?? ""
        }
        XCTAssertTrue(marked.hasPrefix("⟦") && marked.hasSuffix("⟧"), marked)
    }

    /// The spoken gap is for every agent with one, as it was before the risk note: an agent at
    /// 95% still says how many Macs lack it.
    func testAnAgentAboveTheLineStillSpeaksItsGap() {
        let spoken = agentCardAccessibilityLabel(
            agent: agent(pct: 95, installed: 95), fleetCount: 100, format: .standard)
        XCTAssertTrue(spoken.hasSuffix("5 not installed"), spoken)
        XCTAssertNil(agentRiskNote(agent: agent(pct: 95, installed: 95), fleetCount: 100, format: .standard))
    }

    func testTheLineTheNoteSpeaksOfIsTheLineTheBarUses() {
        XCTAssertTrue(agent(pct: SecurityAgent.atRiskBelow - 0.1).isAtRisk)
        XCTAssertFalse(agent(pct: SecurityAgent.atRiskBelow).isAtRisk)
    }
}
