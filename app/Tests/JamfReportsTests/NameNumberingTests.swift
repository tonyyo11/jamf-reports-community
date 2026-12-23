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

    /// An agent name with a space around it is looked up by the key the coverage uses.
    func testAPaddedAgentNameKeepsItsNumber() {
        func agent(_ name: String) -> SecurityAgent {
            SecurityAgent(name: name, installed: 5, pct: 50, column: "c", trend: nil)
        }
        let cards = OverviewLiveDataLoader.agents(
            [agent(" \(first) "), agent(second)], overFleet: 10, agentNames: [first, second])
        XCTAssertEqual(cards.map(\.displayName), [cut, "\(cut) (2)"])
    }

    /// `agentMetrics` counts an agent once whatever the space or case around its name, so the EDR
    /// picker, which lists every entry config.yaml has, numbers from the same list: another
    /// spelling of an agent takes that agent's label and no number of its own.
    func testAnotherSpellingOfAnAgentTakesNoNumberInThePicker() {
        let trends = MetricLabelInputs.agentLabels(edrAgentName: first, agentNames: [second])
        XCTAssertEqual(trends[second], "\(cut) (2)")
        for spelling in ["\(first) ", " \(first)", first.lowercased()] {
            let picker = MetricLabelInputs.agentLabels(
                edrAgentName: first, agentNames: [first, spelling, second])
            XCTAssertEqual(picker[first], trends[first], spelling)
            XCTAssertEqual(picker[spelling], trends[first], "the same agent: \(spelling)")
            XCTAssertEqual(picker[second], trends[second], "\(spelling) took a number")
        }
    }

    /// The EDR picker lists the agents this returns: one per agent, the first spelling kept.
    func testTheDistinctAgentsKeepTheFirstSpellingOfEach() {
        XCTAssertEqual(
            MetricLabelInputs.distinctAgents(["Falcon", " ", "falcon ", "Defender", "DEFENDER"]),
            ["Falcon", "Defender"])
    }

    /// The scored and the unscored factors of one score are listed on one screen, so they share
    /// one numbering: a name is not plain in one list and "(2)" in the other.
    func testAScoreNumbersItsScoredAndUnscoredFactorsTogether() {
        let one = SecurityScoreFactor(.agent, weight: 10, target: first)
        let two = SecurityScoreFactor(.agent, weight: 10, target: second)
        let score = SecurityScore(
            value: 50, grade: .f,
            parts: [SecurityScore.Part(
                factor: one, measure: SecurityScoreMeasure(passing: 1, evaluated: 2), share: 50)],
            missing: [two])
        XCTAssertEqual(score.targetLabels[first], cut)
        XCTAssertEqual(score.targetLabels[second], "\(cut) (2)")
        XCTAssertEqual(SecurityScoreFactor.targetLabels([two])[second], cut,
                       "set up: numbered alone, the missing one would read as the first")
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
        let drift = EAParseHealthService.CoverageDrift(
            eaName: second, previousPct: 90, currentPct: 40)
        XCTAssertEqual(drift.displayName, cut, "a list built apart cannot number")
        XCTAssertEqual(snapshot.shownName(of: second), "\(cut) (2)", "a drift row reads the list's")
        XCTAssertNil(snapshot.shownName(of: "not listed"))
    }
}

/// The Extension Attributes screen draws a name through `displayName` (or the coverage list's
/// `shownName(of:)`); the model tests above cannot see a view that went back to `eaName`.
final class ExtensionAttributesViewNameScanTests: XCTestCase {
    func testNoSentenceOrLabelOnTheScreenReadsTheRawName() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/ExtensionAttributesView.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let drawing = try NSRegularExpression(
            pattern: #"Text\(|\bL\(|accessibility(Label|Value|Hint)|\.help\(|title:|Header"#)
        let raw = text.components(separatedBy: "\n").enumerated().filter { _, line in
            // `eaName: L("…")` builds a demo row's name; it draws nothing.
            line.contains("eaName") && !line.contains("eaName: L(")
                && drawing.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
        }
        let drawn = raw.map { "\($0.offset + 1): \($0.element)" }
        XCTAssertTrue(raw.isEmpty, "a name is drawn raw: \(drawn)")
        let reads = text.components(separatedBy: "displayName").count - 1
        XCTAssertGreaterThanOrEqual(reads, 9, "the screen reads displayName")
        XCTAssertTrue(text.contains("snapshot.shownName(of:"), "drift rows read the list's name")
    }
}

/// `SecurityScoreFactor.label` shows a cut name when it is given no numbering, so a screen that
/// lists factors passes `targetLabels`; a call that forgets it compiles and reads as before.
/// The report and workbook callers (`HtmlReport+Appendix`, `CoreDashboard`) are English
/// contract outputs and are not screens.
final class FactorLabelCallScanTests: XCTestCase {
    func testEveryScreenThatLabelsAFactorPassesTheNumbering() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views")
        let walker = try XCTUnwrap(FileManager.default.enumerator(
            at: views, includingPropertiesForKeys: nil))
        let call = try NSRegularExpression(
            pattern: #"\.label\(\s*(?:\)|staleDays:|targetLabels:)"#)
        var calls = 0
        for case let file as URL in walker where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let whole = NSRange(text.startIndex..., in: text)
            for hit in call.matches(in: text, range: whole) {
                calls += 1
                let start = try XCTUnwrap(Range(hit.range, in: text)).lowerBound
                let reach = text.index(start, offsetBy: 200, limitedBy: text.endIndex)
                    ?? text.endIndex
                let line = text[..<start].components(separatedBy: "\n").count
                XCTAssertTrue(text[start..<reach].contains("targetLabels:"),
                              "\(file.lastPathComponent):\(line) labels a factor unnumbered")
            }
        }
        XCTAssertGreaterThanOrEqual(calls, 4, "the scan found too few calls to be reading them")
    }
}
