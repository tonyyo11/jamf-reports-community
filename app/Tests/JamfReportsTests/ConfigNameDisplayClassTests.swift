import XCTest
@testable import JamfReports

/// Names from config.yaml (a custom EA, a security agent, a baseline, an alert metric, the
/// benchmark label) reach Config Doctor rows, the Overview and the Trends labels, and a peer on
/// a shared workspace can write them. Each reaches the screen through `ConfigSchema.displayText`:
/// capped, with control and format characters removed. A hostile name through every one of
/// those paths leaves none of it in the text.
@MainActor
final class ConfigNameDisplayClassTests: XCTestCase {
    private let hostile = "\u{202E}" + String(repeating: "A", count: 100) + "\u{200B}"
    /// The characters themselves inside a double-quoted YAML scalar: the loader keeps a `\u202E`
    /// escape as the six typed characters, so an escape would never put a hidden one in the name.
    private var hostileYAML: String { "\"\(hostile)\"" }

    private func assertClean(_ text: String, _ what: String, file: StaticString = #filePath,
                             line: UInt = #line) {
        XCTAssertFalse(ConfigSchema.hasHiddenCharacters(text), "\(what): hidden characters in \(text)",
                       file: file, line: line)
        XCTAssertFalse(text.contains(String(repeating: "A", count: 61)),
                       "\(what): the name is not capped in \(text)", file: file, line: line)
        XCTAssertTrue(text.contains(String(repeating: "A", count: 20)),
                      "\(what): the name is gone from \(text)", file: file, line: line)
    }

    func testEveryDoctorRowThatNamesAConfigEntryShowsItCleaned() throws {
        let yaml = """
            custom_eas:
              - name: \(hostileYAML)
                column: \(hostileYAML)
                type: boolean
            security_agents:
              - name: \(hostileYAML)
                column: ""
                connected_value: ""
            compliance:
              enabled: true
              baselines:
                - name: \(hostileYAML)
                  failures_count_column: \(hostileYAML)
            alerts:
              enabled: true
              rules:
                - metric: \(hostileYAML)
                  when: below
                  threshold: 5
            """
        let config = try ConfigLoader.loadFromString(yaml)
        var seen: Set<String> = []
        for coverage in [[], ["something else"]] {
            let rows = ConfigDoctorService.evaluate(
                config: config, parseError: nil, eaCoverageNames: coverage,
                eaDefinitionNames: coverage.isEmpty ? [] : ["other"])
            XCTAssertGreaterThanOrEqual(rows.count, 4, "\(rows.map(\.id))")
            for row in rows where row.id.hasPrefix("custom_ea.") || row.id.hasPrefix("security_agent.")
                || row.id.hasPrefix("compliance.baseline.") || row.id.hasPrefix("alerts.rule.") {
                seen.insert(String(row.id.prefix { $0 != "." }))
                let text = [row.title, row.detail, row.hint ?? ""].joined(separator: " ")
                XCTAssertFalse(ConfigSchema.hasHiddenCharacters(text), "\(row.id): \(text)")
                XCTAssertFalse(text.contains(String(repeating: "A", count: 61)), "\(row.id): \(text)")
            }
        }
        XCTAssertEqual(seen, ["custom_ea", "security_agent", "compliance", "alerts"],
                       "every kind of entry produced a row to check")
    }

    /// The accuracy checks name an EA column, an EA whose coverage fell and a baseline, all from
    /// config.yaml or the EA results a peer's config names.
    func testTheAccuracyRowsShowAColumnAnEAAndABaselineCleaned() throws {
        func hostile(_ letter: String) -> String {
            "\u{202E}" + String(repeating: letter, count: 100) + "\u{200B}"
        }
        func yaml(_ letter: String) -> String { "\"\(hostile(letter))\"" }
        let config = try ConfigLoader.loadFromString("""
            custom_eas:
              - name: "Battery"
                column: \(yaml("B"))
                type: percentage
            compliance:
              enabled: true
              failures_count_column: "Count"
              failures_list_column: "List"
              baseline_label: \(yaml("C"))
            """)
        XCTAssertEqual(config.customEas?.map(\.column), [hostile("B")], "the EA column loads as written")
        XCTAssertTrue(config.compliance?.resolvedBaselines.first?.name.hasPrefix("\u{202E}") ?? false)
        // The doctor matches a column after trimming whitespace, which takes the zero-width space off.
        let column = hostile("B").trimmingCharacters(in: .whitespaces)
        func result(_ device: String, _ eaName: String, _ value: AnyCodable) -> EAResultRow {
            EAResultRow(
                computerId: nil, computerName: nil, serial: nil, eaId: nil,
                eaName: eaName, device: device, value: value)
        }
        var eaRows = (0..<10).map {
            result("d\($0)", column, AnyCodable($0 < 2 ? "50" : "ERR"))
        }
        for device in 1...10 {
            eaRows.append(result("d\(device)", "Count", AnyCodable(5)))
            eaRows.append(result("d\(device)", "List", AnyCodable("a")))
        }
        let inputs = ConfigDoctorService.AccuracyInputs(
            computersCount: nil, eaRows: eaRows,
            coverageDrift: .computed([EAParseHealthService.CoverageDrift(
                eaName: hostile("D"), previousPct: 90, currentPct: 40)]))
        let rows = ConfigDoctorService.evaluateAccuracy(config: config, inputs: inputs)
        for (prefix, letter) in [("accuracy.parse_health.", "B"), ("accuracy.coverage_drift.", "D"),
                                 ("accuracy.cross_check.", "C")] {
            let named = rows.filter { $0.id.hasPrefix(prefix) && $0.id.contains(letter) }
            XCTAssertFalse(named.isEmpty, "\(prefix): no row in \(rows.map { $0.id })")
            for row in named {
                let text = [row.title, row.detail, row.hint ?? ""].joined(separator: " ")
                XCTAssertFalse(ConfigSchema.hasHiddenCharacters(text), "\(row.id): \(text)")
                XCTAssertFalse(text.contains(String(repeating: letter, count: 61)), "\(row.id): \(text)")
                XCTAssertTrue(text.contains(String(repeating: letter, count: 20)), "\(row.id): \(text)")
            }
        }
    }

    /// The compliance screen's card header, its donut's spoken label and the export's title each
    /// name a baseline from config.yaml; so does the Trends picker's spoken value.
    func testTheBaselineNameReachesEveryScreenSurfaceThroughDisplayText() throws {
        for (file, needles) in [
            ("Views/CompliancePostureView.swift",
             ["title: result.name", "Export \\(result.name)", "Save the \\(result.name)",
              "\"\\(result.name) compliance bands\"", "\\(result.name) Compliance Bands"]),
            ("Views/TrendsHeroChart.swift", ["accessibilityValue(selected ??"]),
        ] {
            let text = try String(
                contentsOf: URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Sources/JamfReports/\(file)"), encoding: .utf8)
            for needle in needles {
                XCTAssertFalse(text.contains(needle), "\(file) prints a baseline name as it is: \(needle)")
            }
            // A surface deleted or reformatted would pass the absence checks alone.
            // The Trends picker labels its names through `distinctDisplayTexts`, which cleans them
            // as `displayText` does; its four surfaces read the label from the one local helper.
            let cleaned = file.hasSuffix("CompliancePostureView.swift")
                ? text.components(separatedBy: "result.displayName").count - 1
                : (text.components(separatedBy: "label(name)").count - 1)
                    + (text.components(separatedBy: "map(label)").count - 1)
            XCTAssertGreaterThanOrEqual(
                cleaned, file.hasSuffix("CompliancePostureView.swift") ? 6 : 4,
                "\(file) cleans the baseline name where it prints it")
        }
    }

    /// The Overview's failing-rules label (from a benchmark, and from the configured baseline) and
    /// the agents with no values each name a config entry the Overview prints.
    func testTheOverviewCardsShowAConfigNameCleaned() async throws {
        typealias Rule = ComplianceBenchmarksService.Snapshot.Rule
        let benchmark = ComplianceBenchmarksService.Snapshot(
            rules: [Rule(rule: "Audit logging", passed: 5, failed: 7, unknown: 0, devices: 12,
                         passRate: "41%", benchmark: hostile)],
            devices: [], rulesSourceFile: nil, devicesSourceFile: nil, snapshotDate: nil)
        assertClean(OverviewLiveDataLoader.failingRules(benchmarks: benchmark).label,
                    "the benchmark label")

        let config = try ConfigLoader.loadFromString("""
            compliance:
              enabled: true
              failures_count_column: "STIG Count"
              failures_list_column: "STIG List"
              baseline_label: \(hostileYAML)
            security_agents:
              - name: "Falcon"
                column: "Falcon State"
                connected_value: "connected"
              - name: \(hostileYAML)
                column: "Ghost State"
                connected_value: "connected"
            """)
        func row(_ column: String, _ value: String) -> EAResultRow {
            EAResultRow(computerId: nil, computerName: nil, serial: nil, eaId: nil,
                        eaName: column, device: "mac-1", value: AnyCodable(value))
        }
        var data = OverviewLiveData()
        OverviewLiveDataLoader.loadFailingRules(
            into: &data, benchmarks: .empty, baseline: config.compliance?.resolvedBaselines.first,
            eaRows: [row("STIG List", "rule_a\nrule_b")])
        XCTAssertFalse(data.failingRules.isEmpty, "the baseline's list column was read")
        assertClean(data.failingRulesLabel, "the failing-rules label")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-NameDisplay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("acme", isDirectory: true)
        let eaDir = workspace.appendingPathComponent("jamf-cli-data/ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)
        try Data("""
            security_agents:
              - name: "Falcon"
                column: "Falcon State"
                connected_value: "connected"
              - name: \(hostileYAML)
                column: "Ghost State"
                connected_value: "connected"
            """.utf8).write(to: workspace.appendingPathComponent("config.yaml"))
        try JSONSerialization.data(withJSONObject: [
            ["device": "mac-1", "ea_name": "Falcon State", "value": "connected"]])
            .write(to: eaDir.appendingPathComponent("ea-results_20261004T100000.json"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let live = try await OverviewLiveDataLoader.load(profile: "acme", sections: [.securityAgents])
        XCTAssertEqual(live.agentsWithoutValues.count, 1, "the agent with no values is named")
        assertClean(live.agentsWithoutValues.first ?? "", "the agent without values")
    }

    func testTheOverviewAndTrendsLabelsShowAConfigNameCleaned() {
        assertClean(TrendSeries.Metric.agent(hostile).displayLabel, "the agent trend label")
        let store = WorkspaceStore(demoMode: true)
        store.configState.baselineLabel = hostile
        assertClean(store.complianceBenchmarkLabel ?? "", "the benchmark label")
        store.configState.baselineLabel = ""
        store.configState.complianceBenchmarks = [hostile]
        assertClean(store.complianceBenchmarkLabel ?? "", "the first benchmark")
    }
}
