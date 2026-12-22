import Foundation
import XCTest
@testable import JamfReports

/// A name from config.yaml or Jamf Pro is shown cut to 60 characters, so two long names that
/// differ only after the cut read as the same text. Every list that shows such names numbers
/// them (`ConfigSchema.distinctDisplayTexts`), as the Trends metric labels and the EDR picker do.
final class NameNumberingTests: XCTestCase {
    /// Two names that are the same text once cut.
    private let first = String(repeating: "A", count: 80) + "-one"
    private let second = String(repeating: "A", count: 80) + "-two"
    private var cut: String { ConfigSchema.displayText(first) }

    func testTwoCutNamesReadTheSameWithoutNumbering() {
        XCTAssertEqual(ConfigSchema.displayText(first), ConfigSchema.displayText(second),
                       "the fixture must collide, or the tests below prove nothing")
    }

    func testScoreFactorLabelsAreNumberedAmongTheFactorsListed() {
        let factors = [
            SecurityScoreFactor(.agent, weight: 10, target: first),
            SecurityScoreFactor(.agent, weight: 10, target: second),
            SecurityScoreFactor(.mscp, weight: 10, target: "Short"),
        ]
        let old = factors.map { $0.label() }
        XCTAssertEqual(old[0], old[1], "the old label cannot tell the two agents apart")
        let targets = SecurityScoreFactor.targetLabels(factors)
        let labels = factors.map { $0.label(targetLabels: targets) }
        XCTAssertEqual(labels[0], "\(cut) connected")
        XCTAssertEqual(labels[1], "\(cut) (2) connected")
        XCTAssertEqual(labels[2], "mSCP: Short")
        XCTAssertEqual(Set(labels).count, 3)
    }

    func testAFactorWithNoNumberingIsShownCutAsBefore() {
        let factor = SecurityScoreFactor(.mscp, weight: 10, target: first)
        XCTAssertEqual(factor.label(), "mSCP: \(cut)")
        XCTAssertEqual(factor.label(targetLabels: [:]), factor.label())
    }

    func testOverviewAgentCardsAreNumberedLikeTheEDRPicker() {
        func agent(_ name: String) -> SecurityAgent {
            SecurityAgent(name: name, installed: 5, pct: 50, column: "c", trend: nil)
        }
        let cards = OverviewLiveDataLoader.agents(
            [agent(first), agent(second)], overFleet: 10, edrAgentName: second,
            agentNames: [first, second])
        let picker = MetricLabelInputs.agentLabels(
            edrAgentName: second, agentNames: [first, second])
        XCTAssertEqual(cards.map(\.displayName), [picker[first], picker[second]].compactMap { $0 })
        XCTAssertNotEqual(cards[0].displayName, cards[1].displayName)
        XCTAssertEqual(agent(first).displayName, cut, "an agent no list numbered is shown cut")
    }

    func testComplianceBaselinesAreNumbered() {
        let row = EAResultRow(
            computerId: nil, computerName: nil, serial: nil, eaId: nil, eaName: "Col",
            device: "d1", value: AnyCodable(0))
        let baselines = [first, second].map {
            ComplianceBaselineConfig(name: $0, failuresCountColumn: "Col", ruleCount: nil)
        }
        let results = MSCPComplianceService.evaluate(rows: [row], baselines: baselines)
        XCTAssertEqual(results.map(\.displayName), [cut, "\(cut) (2)"])
        XCTAssertEqual(results.map(\.name), [first, second], "identity stays the written name")
    }

    func testExtensionAttributeCoverageAndDistributionShareOneNumbering() throws {
        let rows = [first, second].enumerated().map { index, name in
            #"{"computer_id": "\#(index + 1)", "ea_name": "\#(name)", "value": "x"}"#
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ea-numbering-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let results = dir.appendingPathComponent("ea-results.json")
        try Data("[\(rows.joined(separator: ","))]".utf8).write(to: results)
        let snapshot = try XCTUnwrap(
            ExtensionAttributeService.load(resultsURL: results, definitionsURL: nil))
        let coverage = Dictionary(
            uniqueKeysWithValues: snapshot.coverage.map { ($0.eaName, $0.displayName) })
        let distribution = Dictionary(
            uniqueKeysWithValues: snapshot.valueDistributions.map { ($0.eaName, $0.displayName) })
        XCTAssertEqual(Set(coverage.values), [cut, "\(cut) (2)"])
        XCTAssertEqual(coverage, distribution, "one EA reads the same in both lists")
        XCTAssertEqual(coverage[first], cut, "the numbering follows the sorted names")
    }
}
