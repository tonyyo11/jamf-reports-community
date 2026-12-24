import AppKit
import Foundation
import SwiftUI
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
        let targets = SecurityScoreFactor.targetLabels(factors, configured: ConfiguredNames())
        let labels = factors.map { $0.label(targetLabels: targets) }
        XCTAssertEqual(labels[0], "\(cut) connected")
        XCTAssertEqual(labels[1], "\(cut) (2) connected")
        XCTAssertEqual(labels[2], "mSCP: Short")
        XCTAssertEqual(Set(labels).count, 3)
    }

    /// The two kinds are numbered apart: an agent does not take the number off a baseline that
    /// reads like it.
    func testAnAgentNamedAsABaselineLeavesTheBaselinesNumber() {
        let factors = [
            SecurityScoreFactor(.mscp, weight: 10, target: first),
            SecurityScoreFactor(.mscp, weight: 10, target: second),
            SecurityScoreFactor(.agent, weight: 10, target: second),
        ]
        let configured = ConfiguredNames(agents: [second], baselines: [first, second])
        let targets = SecurityScoreFactor.targetLabels(factors, configured: configured)
        XCTAssertEqual(
            factors.map { $0.label(targetLabels: targets) },
            ["mSCP: \(cut)", "mSCP: \(cut) (2)", "\(cut) connected"])
    }

    /// Two baselines that differ only by case are two cards, each with the name as written.
    func testBaselinesThatDifferOnlyByCaseStayApart() {
        let row = EAResultRow(
            computerId: nil, computerName: nil, serial: nil, eaId: nil, eaName: "Col",
            device: "d1", value: AnyCodable(0))
        let baselines = ["Tahoe", "tahoe"].map {
            ComplianceBaselineConfig(name: $0, failuresCountColumn: "Col", ruleCount: nil)
        }
        let results = MSCPComplianceService.evaluate(rows: [row], baselines: baselines)
        XCTAssertEqual(results.map(\.displayName), ["Tahoe", "tahoe"])
    }

    /// With no agent configured the two bases of one caption still number a name alike.
    func testTheTrendNoteNumbersOneNameAlikeInBothBases() throws {
        func day(_ date: String, _ basis: String) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", securityScore: 50, securityScoreBasis: basis)
        }
        let note = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [
                day("2026-10-01", "agent:\(second)=5"),
                day("2026-10-02", "agent:\(first)=5,agent:\(second)=5"),
            ],
            edrAgentName: nil))
        XCTAssertTrue(note.contains("now weighs \(cut) connected, \(cut) (2) connected."), note)
        XCTAssertTrue(note.contains("Before, it weighed \(cut) (2) connected."), note)

        let baselines = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [
                day("2026-10-01", "mscp:\(second)=5"),
                day("2026-10-02", "mscp:\(first)=5,mscp:\(second)=5"),
            ],
            edrAgentName: nil))
        XCTAssertTrue(baselines.contains("Before, it weighed mSCP: \(cut) (2)."), baselines)

        let legacy = try XCTUnwrap(TrendStore.securityScoreDefinitionNote(
            in: [
                day("2026-10-01", "fileVault,crowdstrike"),
                day("2026-10-02", "agent:\(first)=5"),
            ],
            edrAgentName: second))
        XCTAssertTrue(legacy.contains("now weighs \(cut) connected."), legacy)
        XCTAssertTrue(legacy.contains("\(cut) (2) connected. Its factors"), legacy)
    }

    /// A space before a name is not a different name to a reader, on a card as in Config Doctor.
    func testASpacedBaselineCardIsNumberedAsTheDoctorNumbersIt() {
        let row = EAResultRow(
            computerId: nil, computerName: nil, serial: nil, eaId: nil, eaName: "Col",
            device: "d1", value: AnyCodable(0))
        let baselines = [" \(first)", second].map {
            ComplianceBaselineConfig(name: $0, failuresCountColumn: "Col", ruleCount: nil)
        }
        let results = MSCPComplianceService.evaluate(rows: [row], baselines: baselines)
        XCTAssertEqual(results.map(\.displayName), [cut, "\(cut) (2)"])
        XCTAssertEqual(results.map(\.name), [" \(first)", second])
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
        let picker = MetricLabelInputs.agentLabels(agentNames: [first, second])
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
        let trends = MetricLabelInputs.agentLabels(agentNames: [first, second])
        XCTAssertEqual(trends[second], "\(cut) (2)")
        for spelling in ["\(first) ", " \(first)", first.lowercased()] {
            let picker = MetricLabelInputs.agentLabels(agentNames: [first, spelling, second])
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
        let labels = score.targetLabels(configured: ConfiguredNames())
        XCTAssertEqual(labels[one.id], cut)
        XCTAssertEqual(labels[two.id], "\(cut) (2)")
        let alone = SecurityScoreFactor.targetLabels([two], configured: ConfiguredNames())
        XCTAssertEqual(alone[two.id], cut,
                       "set up: numbered alone, the missing one would read as the first")
    }

    /// A factor list in another order than config.yaml's, or holding one look-alike alone, still
    /// reads each agent and baseline as the pickers do.
    func testTheScoreRowsNumberNamesFromTheConfiguredListsNotTheirOwn() {
        let configured = ConfiguredNames(agents: [first, second], baselines: [first, second])
        let picker = MetricLabelInputs.agentLabels(agentNames: [first, second])
        let reversed = [second, first].map { SecurityScoreFactor(.agent, weight: 10, target: $0) }
        let numbered = SecurityScoreFactor.targetLabels(reversed, configured: configured)
        for factor in reversed {
            XCTAssertEqual(numbered[factor.id], factor.target.flatMap { picker[$0] })
        }
        for kind in [SecurityScoreFactor.Kind.agent, .mscp] {
            let factor = SecurityScoreFactor(kind, weight: 10, target: second)
            let alone = SecurityScoreFactor.targetLabels([factor], configured: configured)
            XCTAssertEqual(alone[factor.id], "\(cut) (2)", "\(kind)")
        }
    }

    /// A factor holds a name trimmed and config.yaml keeps its spaces: one baseline, not two.
    func testASpacedBaselineIsNotNumberedAgainstItself() {
        let spaced = ConfiguredNames(baselines: ["\(first) "])
        let factor = SecurityScoreFactor(.mscp, weight: 10, target: first)
        XCTAssertEqual(
            SecurityScoreFactor.targetLabels([factor], configured: spaced)[factor.id], cut)
    }

    /// `agentMetrics` trims a name and `config.yaml` keeps its spaces; both number it alike.
    func testASpacedNameIsNumberedAsItsTrimmedSelf() {
        let labels = MetricLabelInputs.agentLabels(agentNames: [" \(first)", second])
        XCTAssertEqual(labels[" \(first)"], cut)
        XCTAssertEqual(labels[first], cut)
        XCTAssertEqual(labels[second], "\(cut) (2)")
    }

    func testTheTrendBasisNoteNumbersAnAgentFromTheConfiguredList() {
        let configured = ConfiguredNames(agents: [first, second])
        XCTAssertEqual(
            SecurityScoreFactor.labels(inBasis: "agent:\(second)=5", configured: configured),
            ["\(cut) (2) connected"])
        XCTAssertEqual(
            SecurityScoreFactor.labels(
                inBasis: "crowdstrike=5", edrAgentName: second, configured: configured),
            ["\(cut) (2) connected"], "an earlier build's basis names the EDR agent alone")
    }

    func testTheDoctorNumbersTwoLookAlikeAgentsAndBaselines() throws {
        let config = try ConfigLoader.loadFromString("""
            security_agents:
              - name: "\(first)"
                column: ""
                connected_value: "x"
              - name: "\(second)"
                column: ""
                connected_value: "x"
            compliance:
              enabled: true
              baselines:
                - name: "\(first)"
                  failures_count_column: "c"
                - name: "\(second)"
                  failures_count_column: "d"
            """)
        let rows = ConfigDoctorService.evaluate(
            config: config, parseError: nil, eaCoverageNames: ["c"], eaDefinitionNames: [])
        let titles = rows.filter { $0.id.hasPrefix("security_agent.") }.map(\.title)
        XCTAssertEqual(titles, ["Agent: \(cut)", "Agent: \(cut) (2)"])
        XCTAssertEqual(
            rows.filter { $0.id.hasPrefix("compliance.baseline.") }.map(\.title),
            ["Baseline: \(cut)", "Baseline: \(cut) (2)"])
    }

    /// The posture screen numbers from what its snapshot was loaded with.
    func testThePostureSnapshotCarriesTheConfiguredNames() throws {
        let profile = "namenumbering"
        let fixture = try FleetScopeWorkspace(profile: profile, test: self)
        try """
            security_agents:
              - name: "\(first)"
                column: "a"
                connected_value: "x"
              - name: "\(second)"
                column: "b"
                connected_value: "x"
            compliance:
              enabled: true
              baselines:
                - name: "\(first)"
                  failures_count_column: "c"
                - name: "\(second)"
                  failures_count_column: "d"
            """.write(to: fixture.workspace.appendingPathComponent("config.yaml"),
                      atomically: true, encoding: .utf8)
        try fixture.install()
        let snapshot = SecurityPostureService.load(profile: profile)
        XCTAssertEqual(snapshot.configured.agents, [first, second])
        XCTAssertEqual(snapshot.configured.baselines, [first, second])
        let trends = TrendStore.computeBandPoints(profile: profile, summaries: [])
        XCTAssertEqual(trends.names, [], "set up: neither baseline has history")
        XCTAssertEqual(trends.configured, [first, second])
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
    /// The device page's two risk line calls hand on the names the line is numbered from.
    func testTheDevicePageNumbersItsRiskLine() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/DevicePageView+Guidance.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(
            text.components(separatedBy: "agentName: agentName, agentNames: agentNames").count, 3)
    }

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

/// The screens that draw these names, read through the accessibility tree: what a user reads,
/// not what a helper returns.
@MainActor
final class NameNumberingScreenTests: XCTestCase {
    private let first = String(repeating: "A", count: 80) + "-one"
    private let second = String(repeating: "A", count: 80) + "-two"
    private var cut: String { ConfigSchema.displayText(first) }
    /// Not the agents' names: a name both lists hold takes the agent's number.
    private let baselines = ["-one", "-two"].map { String(repeating: "B", count: 80) + $0 }
    private var baselineCut: String { ConfigSchema.displayText(baselines[0]) }

    /// config.yaml lists both look-alikes; the first is the EDR agent.
    private func makeStore() -> WorkspaceStore {
        let store = WorkspaceStore(demoMode: false)
        store.configState.securityAgents = [first, second].map {
            ConfigSecurityAgent(name: $0, column: "c", connectedValue: "x")
        }
        return store
    }

    private func agentFactor(_ name: String) -> SecurityScoreFactor {
        SecurityScoreFactor(.agent, weight: 10, target: name)
    }

    func testTheOverviewCardsNumberAgentsFromTheConfiguredList() {
        let cards = OverviewView.agentCards(
            [first, second].map {
                SecurityAgent(name: $0, installed: 5, pct: 50, column: "c", trend: nil)
            },
            overFleet: 10, edrSeries: [], workspace: makeStore())
        XCTAssertEqual(cards.map(\.displayName), [cut, "\(cut) (2)"],
                       "the EDR agent has no card metric, so a list without it loses the (2)")
    }

    /// An unsaved edit in Config can leave the list short of an agent a card still shows.
    func testACardTheListLacksIsStillToldApart() {
        let cards = OverviewLiveDataLoader.agents(
            [first, second].map {
                SecurityAgent(name: $0, installed: 5, pct: 50, column: "c", trend: nil)
            },
            overFleet: 10, agentNames: [second])
        XCTAssertNotEqual(cards[0].displayName, cards[1].displayName)
    }

    /// The caption under the cards names the agent whose column to check, not its look-alike.
    func testTheUncollectedCaptionNumbersTheAgentItMeans() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Numbering-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("acme", isDirectory: true)
        let eaDir = workspace.appendingPathComponent("jamf-cli-data/ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)
        try Data("""
            security_agents:
              - name: "\(first)"
                column: "Collected"
                connected_value: "connected"
              - name: "\(second)"
                column: "Mistyped"
                connected_value: "connected"
            """.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
        try JSONSerialization.data(withJSONObject: [
            ["device": "mac-1", "ea_name": "Collected", "value": "connected"]])
            .write(to: eaDir.appendingPathComponent("ea-results_20261004T100000.json"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let live = try await OverviewLiveDataLoader.load(
            profile: "acme", sections: [.securityAgents])
        XCTAssertEqual(live.agentsWithoutValues, ["\(cut) (2)"])
    }

    /// Trends numbers look-alikes as config.yaml orders them, whichever of them have history:
    /// here only the second has bands.
    func testTheTrendStoreNumbersBaselinesInTheConfiguredOrder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-Numbering-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("acme", isDirectory: true)
        let dir = workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("""
            compliance:
              baselines:
                - name: "\(baselines[0])"
                  failures_count_column: "A"
                - name: "\(baselines[1])"
                  failures_count_column: "B"
            """.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
        let bands = ["pass": 1, "low": 0, "medLow": 0, "medium": 0, "high": 0, "noData": 0]
        try JSONSerialization.data(withJSONObject: [
            "date": "2026-10-01", "totalDevices": 1, "source": "jamf-cli",
            "mscpBands": [baselines[1]: bands],
        ]).write(to: dir.appendingPathComponent("summary_2026-10-01.json"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let snapshot = TrendStore.computeSnapshot(profile: "acme")

        XCTAssertEqual(snapshot.baselineNames, [baselines[1]], "the history must lack the first")
        let labels = MetricLabelInputs.baselineLabels(names: snapshot.configuredBaselineNames)
        XCTAssertEqual(labels[baselines[1]], "\(baselineCut) (2)")
    }

    /// The Trends caption under a changed score definition, from the store and the view's inputs.
    func testTheTrendsCaptionNumbersAgentsAndBaselines() throws {
        func day(_ date: String, _ basis: String) -> DailySummary {
            DailySummary(
                date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", securityScore: 50, securityScoreBasis: basis)
        }
        let store = TrendStore()
        store.apply(
            TrendStore.TrendSnapshot(
                summaries: [
                    day("2026-10-01", "agent:\(first)=5"),
                    day("2026-10-02", "agent:\(second)=5,mscp:\(baselines[1])=5"),
                ],
                latestSnapshotDate: nil, hasEverFetchedLive: true, bandSeries: [:],
                baselineNames: [], configuredBaselineNames: baselines),
            profile: "p", range: .all, generation: store.beginLoading())
        let hero = TrendsHeroModel.make(
            store: store, metric: .securityScore, range: .all, story: .guided,
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30,
                agentNames: [first, second]),
            alertLevels: [], demoProfile: nil, demoScope: .whole, percentFormat: .standard)
        let caption = try XCTUnwrap(hero.definitionCaption)
        XCTAssertTrue(caption.contains("\(cut) (2) connected"), caption)
        XCTAssertTrue(caption.contains("mSCP: \(baselineCut) (2)"), caption)
    }

    /// Only the second look-alike is listed: its row and the picker keep their config.yaml number.
    func testTheScoreCardNumbersItsRowAndPickerFromTheConfiguredList() async throws {
        let store = makeStore()
        store.securityPolicy.scoreFactors = [
            agentFactor(second), SecurityScoreFactor(.mscp, weight: 10, target: baselines[1]),
        ]
        store.securityPolicy.edrAgent = second
        let row = "\(cut) (2) connected"
        let text = try await AccessibilityTree.text(
            of: ScoreFactorsCard(pinned: ScoreFactorsSnapshot(baselines: baselines))
                .environment(store),
            showing: row)
        XCTAssertTrue(text.contains(row), "row: \(text)")
        // The row's remove button names its own row; the closed Add menu lists the other baseline.
        XCTAssertTrue(text.contains("Remove mSCP: \(baselineCut) (2)"), "baseline row: \(text)")
        XCTAssertTrue(text.contains("\(cut) (2)"), "picker: \(text)")
    }

    /// Wiring the hosted tree cannot see: the Add menu's items exist only while it is open, and
    /// the other screens need a workspace of history to draw their names.
    func testTheWiringTheTreeCannotReadIsInPlace() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views")
        for (file, wiring) in [
            ("ConfigScoreFactorsCard.swift", "rows(factors, targets: targets)"),
            ("ConfigScoreFactorsCard.swift", "options: options, targets: targets,"),
            ("ConfigScoreFactorsCard.swift", "option.label(targetLabels: targets)"),
            ("OverviewView+Layout.swift", "return Self.agentCards("),
            ("TrendsHeroChart.swift", "MetricLabelInputs.baselineLabels(names: numberedFrom)"),
            ("TrendsSupport.swift", "agentNames: agentNames"),
            ("TrendsView.swift", "configuredBaselineNames: trendStore.configuredBaselineNames"),
        ] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains(wiring), "\(file): \(wiring)")
        }
    }

    func testThePostureScoreRowsAndMissingLineNumberFromTheConfiguredList() async throws {
        let demo = DemoData.securityPostureSnapshot
        for scored in [true, false] {
            var snapshot = demo
            snapshot.scoreFactors = [SecurityScoreFactor(.sip, weight: 10), agentFactor(second)]
            var measures = demo.scoreMeasures
            measures[agentFactor(second).key] =
                scored ? SecurityScoreMeasure(passing: 1, evaluated: 1) : nil
            snapshot.scoreMeasures = measures
            snapshot.configured = ConfiguredNames(agents: [first, second])
            let wanted = "\(cut) (2) connected"
            let text = try await AccessibilityTree.text(
            of: SecurityPostureView(pinned: snapshot).environment(WorkspaceStore(demoMode: false)),
                showing: wanted)
            XCTAssertTrue(text.contains { $0.contains(wanted) }, "scored=\(scored): \(text)")
        }
    }
}
