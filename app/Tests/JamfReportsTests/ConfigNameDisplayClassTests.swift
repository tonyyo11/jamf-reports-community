import XCTest
@testable import JamfReports

/// Names from config.yaml (a custom EA, a security agent, a baseline, an alert metric, the
/// benchmark label) reach Config Doctor rows, the Overview and the Trends labels, and a peer on
/// a shared workspace can write them. Each reaches the screen through `ConfigSchema.displayText`:
/// capped, with control and format characters removed. A hostile name through every one of
/// those paths leaves none of it in the text.
@MainActor
final class ConfigNameDisplayClassTests: XCTestCase {
    private static let bidi = "\\u202E"
    private static let zeroWidth = "\\u200B"
    /// As written inside a double-quoted YAML scalar.
    private let hostileYAML = "\"\(bidi)" + String(repeating: "A", count: 100) + "\(zeroWidth)\""
    private let hostile = "\u{202E}" + String(repeating: "A", count: 100) + "\u{200B}"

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
        for coverage in [[], ["something else"]] {
            let rows = ConfigDoctorService.evaluate(
                config: config, parseError: nil, eaCoverageNames: coverage,
                eaDefinitionNames: coverage.isEmpty ? [] : ["other"])
            XCTAssertGreaterThanOrEqual(rows.count, 4, "\(rows.map(\.id))")
            for row in rows where row.id.hasPrefix("custom_ea.") || row.id.hasPrefix("security_agent.")
                || row.id.hasPrefix("compliance.baseline.") || row.id.hasPrefix("alerts.rule.") {
                let text = [row.title, row.detail, row.hint ?? ""].joined(separator: " ")
                XCTAssertFalse(ConfigSchema.hasHiddenCharacters(text), "\(row.id): \(text)")
                XCTAssertFalse(text.contains(String(repeating: "A", count: 61)), "\(row.id): \(text)")
            }
        }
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
