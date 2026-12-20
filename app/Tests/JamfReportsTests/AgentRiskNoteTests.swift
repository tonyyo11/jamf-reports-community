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
            agentRiskNote(agent: agent(pct: 47), fleetCount: 100), "53 not installed",
            "the count says it when the fleet is known")
        XCTAssertEqual(
            agentRiskNote(agent: agent(pct: 47), fleetCount: 0), "Coverage below 80%",
            "a word stands in for the colour when it is not")
    }

    func testAnAgentAtOrAboveTheLineSaysNothing() {
        XCTAssertNil(agentRiskNote(agent: agent(pct: 80), fleetCount: 100))
        XCTAssertNil(agentRiskNote(agent: agent(pct: 99), fleetCount: 0))
    }

    func testTheNoteIsSpokenAndTranslated() {
        let spoken = agentCardAccessibilityLabel(
            agent: agent(pct: 47), fleetCount: 0, format: .standard)
        XCTAssertTrue(spoken.hasSuffix("Coverage below 80%"), spoken)
        let marked = Localization.$isPseudo.withValue(true) {
            agentRiskNote(agent: agent(pct: 47), fleetCount: 0) ?? ""
        }
        XCTAssertTrue(marked.hasPrefix("⟦") && marked.hasSuffix("⟧"), marked)
    }

    func testTheLineTheNoteSpeaksOfIsTheLineTheBarUses() {
        XCTAssertTrue(agent(pct: SecurityAgent.atRiskBelow - 0.1).isAtRisk)
        XCTAssertFalse(agent(pct: SecurityAgent.atRiskBelow).isAtRisk)
    }
}
