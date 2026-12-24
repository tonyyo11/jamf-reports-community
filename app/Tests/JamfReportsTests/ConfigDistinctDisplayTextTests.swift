import Foundation
import XCTest
@testable import JamfReports

/// `ConfigSchema.displayText` cuts a name to 60 characters, so two long names that share their
/// first 59 read the same on screen. A list the user picks from shows one label per name and
/// writes the raw name behind it (`ConfigSchema.distinctDisplayTexts`).
final class ConfigDistinctDisplayTextTests: XCTestCase {
    private let stem = String(repeating: "Falcon Sensor ", count: 6)
    private var alpha: String { stem + "Alpha" }
    private var beta: String { stem + "Beta" }

    func testTwoNamesCutToTheSameTextGetDifferentLabels() {
        XCTAssertEqual(ConfigSchema.displayText(alpha), ConfigSchema.displayText(beta),
                       "set up: the cap makes the two read alike")
        let labels = ConfigSchema.distinctDisplayTexts([alpha, beta])
        XCTAssertEqual(labels[alpha], ConfigSchema.displayText(alpha))
        XCTAssertEqual(labels[beta], ConfigSchema.displayText(beta) + " (2)")
    }

    func testNamesThatReadDifferentlyKeepTheirDisplayText() {
        let labels = ConfigSchema.distinctDisplayTexts(["CrowdStrike", "SentinelOne", alpha])
        XCTAssertEqual(labels["CrowdStrike"], "CrowdStrike")
        XCTAssertEqual(labels["SentinelOne"], "SentinelOne")
        XCTAssertEqual(labels[alpha], ConfigSchema.displayText(alpha))
    }

    func testAListNamingOneNameTwiceGivesItOneLabel() {
        let labels = ConfigSchema.distinctDisplayTexts([alpha, alpha])
        XCTAssertEqual(labels.count, 1)
        XCTAssertEqual(labels[alpha], ConfigSchema.displayText(alpha))
    }

    /// "Agent" and "Agent" with a control character clean to one text, and a third name already
    /// reads "Agent (2)": the suffix must not hand out a label another name already has.
    func testASuffixedLabelDoesNotTakeAnotherNamesLabel() {
        let names = ["Agent", "Agent\u{1B}", "Agent (2)"]
        let labels = ConfigSchema.distinctDisplayTexts(names)
        XCTAssertEqual(Set(labels.values).count, 3, "\(labels)")
        XCTAssertEqual(labels["Agent"], "Agent")
        XCTAssertEqual(labels["Agent\u{1B}"], "Agent (2)")
        XCTAssertEqual(labels["Agent (2)"], "Agent (2) (2)")
    }

    /// One counter per shown text: a long list of names that read alike is numbered in
    /// one pass, not tried again from " (2)" for each.
    func testEachLabelIsTriedOnce() {
        let names = (1...200).map { stem + String($0) }
        var tries = 0
        let labels = ConfigSchema.distinctDisplayTexts(names) { tries += 1 }
        XCTAssertEqual(Set(labels.values).count, 200)
        XCTAssertLessThanOrEqual(tries, 400)
    }

    func testADevicesRiskLabelNumbersItsAgentAsTheScreensDo() {
        let factor = DeviceRisk.Factor.securityAgentDisconnected
        let shown = ConfigSchema.displayText(beta) + " (2)"
        XCTAssertEqual(
            factor.displayLabel(agentName: beta, agentNames: [alpha, beta]),
            "\(shown) Disconnected")
        XCTAssertEqual(
            factor.remediation(agentName: beta, agentNames: [alpha, beta]),
            "Re-link \(shown) via its deployment policy.")
    }

    /// The agent picker and the metric labels number a look-alike agent from one list in
    /// config.yaml's order, whichever agent is the EDR one, so the same agent is never "X (2)"
    /// in one place and "X" in another.
    func testThePickerAndTheMetricLabelsNumberInConfigOrderWhicheverIsTheEDRAgent() {
        let labels = MetricLabelInputs.agentLabels(agentNames: [alpha, beta])
        XCTAssertEqual(labels[alpha], ConfigSchema.displayText(alpha))
        XCTAssertEqual(labels[beta], ConfigSchema.displayText(beta) + " (2)")
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: beta, complianceIsProxy: false, staleDays: nil,
            agentNames: [alpha, beta])
        XCTAssertEqual(TrendSeries.Metric.edrAgent.displayLabel(inputs),
                       "\(labels[beta] ?? "") coverage")
        XCTAssertEqual(TrendSeries.Metric.agent(alpha).displayLabel(inputs),
                       "\(labels[alpha] ?? "") coverage")
    }

    func testTwoAgentMetricsWithLongNamesHaveDifferentLabels() {
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: nil,
            agentNames: [alpha, beta])
        let first = TrendSeries.Metric.agent(alpha).displayLabel(inputs)
        let second = TrendSeries.Metric.agent(beta).displayLabel(inputs)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasSuffix(" coverage") && second.hasSuffix(" coverage"), "\(first) / \(second)")
    }

    func testTheEDRAgentAndAnAgentMetricCutToTheSameTextStayApart() {
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: alpha, complianceIsProxy: false,
            staleDays: nil, agentNames: [beta])
        XCTAssertNotEqual(TrendSeries.Metric.edrAgent.displayLabel(inputs),
                          TrendSeries.Metric.agent(beta).displayLabel(inputs))
    }

    func testAShortAgentNameReadsAsItAlwaysDid() {
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: "CrowdStrike", complianceIsProxy: false,
            staleDays: nil, agentNames: ["SentinelOne"])
        XCTAssertEqual(TrendSeries.Metric.agent("SentinelOne").displayLabel(inputs),
                       "SentinelOne coverage")
        XCTAssertEqual(TrendSeries.Metric.edrAgent.displayLabel(inputs), "CrowdStrike coverage")
    }
}

/// A picker or menu over names from config.yaml tags the raw name and labels it with capped
/// text, so each builds its labels from the one helper that keeps them apart.
final class DisplayCapLabelScanTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/\(path)"),
            encoding: .utf8)
    }

    func testEveryPickerOverConfigNamesUsesTheDistinctLabels() throws {
        for (path, helper) in [
            ("Views/TrendsHeroChart.swift", "ConfigSchema.distinctDisplayTexts("),
            ("Views/ConfigScoreFactorsCard.swift", "MetricLabelInputs.agentLabels("),
        ] {
            let text = try source(path)
            XCTAssertTrue(text.contains(helper),
                          "\(path) labels a list of config names without telling long ones apart")
            // A helper that is called and then not read leaves the cut label on screen.
            XCTAssertTrue(text.contains("labels[") || text.contains("label(name)"),
                          "\(path) builds the distinct labels and does not show them")
        }
    }

    func testTheViewsThatNameAgentMetricsHandOverTheAgentList() throws {
        for path in ["Views/TrendsView.swift", "Views/OverviewView+Detail.swift",
                     "Services/PresentController.swift", "Views/OverviewCustomizeSheet.swift",
                     "Views/TrendsView+HeroChart.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("agentNames:") && text.contains("configuredAgentNames"),
                          "\(path) names agent metrics without the list their labels are told apart in")
        }
    }
}
