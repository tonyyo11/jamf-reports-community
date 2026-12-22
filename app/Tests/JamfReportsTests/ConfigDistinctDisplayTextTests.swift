import Foundation
import XCTest
@testable import JamfReports

/// `ConfigSchema.displayText` cuts a name to 60 characters, so two long names that share their
/// first 59 read the same on screen. A list the user picks from shows one label per name and
/// writes the raw name behind it (`ConfigSchema.distinctDisplayTexts`).
final class ConfigDistinctDisplayTextTests: XCTestCase {
    private let stem = String(repeating: "Falcon Sensor ", count: 6)
    private var production: String { stem + "Production" }
    private var staging: String { stem + "Staging" }

    func testTwoNamesCutToTheSameTextGetDifferentLabels() {
        XCTAssertEqual(ConfigSchema.displayText(production), ConfigSchema.displayText(staging),
                       "set up: the cap makes the two read alike")
        let labels = ConfigSchema.distinctDisplayTexts([production, staging])
        XCTAssertEqual(labels[production], ConfigSchema.displayText(production))
        XCTAssertEqual(labels[staging], ConfigSchema.displayText(staging) + " (2)")
    }

    func testNamesThatReadDifferentlyKeepTheirDisplayText() {
        let labels = ConfigSchema.distinctDisplayTexts(["CrowdStrike", "SentinelOne", production])
        XCTAssertEqual(labels["CrowdStrike"], "CrowdStrike")
        XCTAssertEqual(labels["SentinelOne"], "SentinelOne")
        XCTAssertEqual(labels[production], ConfigSchema.displayText(production))
    }

    func testAListNamingOneNameTwiceGivesItOneLabel() {
        let labels = ConfigSchema.distinctDisplayTexts([production, production])
        XCTAssertEqual(labels.count, 1)
        XCTAssertEqual(labels[production], ConfigSchema.displayText(production))
    }

    func testASuffixedLabelDoesNotTakeAnotherNamesLabel() {
        let cut = ConfigSchema.displayText(production)
        let labels = ConfigSchema.distinctDisplayTexts([production, staging, cut + " (2)"])
        XCTAssertEqual(Set(labels.values).count, 3, "\(labels)")
    }

    func testTwoAgentMetricsWithLongNamesHaveDifferentLabels() {
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: nil,
            agentNames: [production, staging])
        let first = TrendSeries.Metric.agent(production).displayLabel(inputs)
        let second = TrendSeries.Metric.agent(staging).displayLabel(inputs)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasSuffix(" coverage") && second.hasSuffix(" coverage"), "\(first) / \(second)")
    }

    func testTheEDRAgentAndAnAgentMetricCutToTheSameTextStayApart() {
        let inputs = MetricLabelInputs(
            benchmarkLabel: nil, edrAgentName: production, complianceIsProxy: false,
            staleDays: nil, agentNames: [staging])
        XCTAssertNotEqual(TrendSeries.Metric.edrAgent.displayLabel(inputs),
                          TrendSeries.Metric.agent(staging).displayLabel(inputs))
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
        for path in ["Views/TrendsHeroChart.swift", "Views/ConfigScoreFactorsCard.swift"] {
            XCTAssertTrue(try source(path).contains("ConfigSchema.distinctDisplayTexts("),
                          "\(path) labels a list of config names without telling long ones apart")
        }
    }

    func testTheViewsThatNameAgentMetricsHandOverTheAgentList() throws {
        for path in ["Views/TrendsView.swift", "Views/OverviewView+Detail.swift",
                     "Services/PresentController.swift", "Views/OverviewCustomizeSheet.swift",
                     "Views/TrendsSupport.swift"] {
            XCTAssertTrue(try source(path).contains("agentNames:"),
                          "\(path) names agent metrics without the list their labels are told apart in")
        }
    }
}
