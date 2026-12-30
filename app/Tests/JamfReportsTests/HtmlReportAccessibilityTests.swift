import XCTest
@testable import JamfReports

/// The markup the HTML report's accessibility notes (`ACCESSIBILITY.md`) rely on: the page
/// language, the skip link, the theme switch's state, the reduced-motion and contrast rules,
/// table headers with a scope and a caption, and a text equivalent for each history chart.
/// Every workspace and device is invented.
final class HtmlReportAccessibilityTests: XCTestCase {

    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    // MARK: - Fixtures

    private func iso(daysAgo days: Double) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(-days * 86_400 - 3_600))
    }

    private func computer(_ name: String, checkIn: Double) -> [String: Any] {
        let stamp = iso(daysAgo: checkIn)
        return [
            "id": name,
            "general": ["name": name, "lastCheckIn": stamp, "reportDate": stamp,
                        "lastContact": NSNull(), "remoteManagement": ["managed": true]],
            "hardware": ["serialNumber": "SER-\(name)"],
        ]
    }

    private func summary(daysAgo: Int, fileVault: Double) -> DailySummary {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return DailySummary(
            date: GoldenFleetClock.daySummaryString(day),
            totalDevices: 20, fileVaultPct: fileVault, compliancePct: 85, staleCount: 2,
            osCurrentPct: 60, crowdstrikePct: nil, patchPct: 70, source: "jamf-cli",
            provenance: nil, securityScore: 80, actionItemsP0: 1, complianceIsProxy: true,
            patchPctBasis: DailySummary.deviceWeightedPatchBasis)
    }

    /// A report whose workspace holds stale Macs (a table) and two daily summaries (the
    /// timeline chart).
    private func report() throws -> HtmlReport {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: GoldenFleetClock.anchorNoon(),
            rows: (1 ... 12).map { computer("Mac\($0)", checkIn: 60) })
        for (index, fileVault) in [90.0, 95.0].enumerated() {
            let day = summary(daysAgo: 1 - index, fileVault: fileVault)
            try GoldenFleetWorkspace.writeJSON(
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(day)),
                to: root.appendingPathComponent("snapshots/summaries/summary_\(day.date).json"))
        }
        return HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
    }

    private func page(_ report: HtmlReport, expandAll: Bool = false) -> String {
        var copy = report
        copy.expandAll = expandAll
        return copy.buildTemplatedHTML(
            outputURL: URL(fileURLWithPath: "/tmp/jr-a11y.html"), profileName: "",
            sections: FullInstanceTemplate().htmlSections).html
    }

    private func matches(_ pattern: String, in text: String) -> [String] {
        let regex = try? NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..., in: text)
        return (regex?.matches(in: text, range: range) ?? []).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    // MARK: - Page-level markup

    func testThePageNamesItsLanguageAndHasASkipLinkToTheMainRegion() throws {
        let html = page(try report())
        XCTAssertTrue(html.contains("<html lang=\"en\""))
        XCTAssertTrue(html.contains("<a class=\"skip-link\" href=\"#main-content\">"))
        XCTAssertTrue(html.contains("<main id=\"main-content\" tabindex=\"-1\">"),
                      "the skip link's target must take focus, or focus stays on the body")
        XCTAssertTrue(html.contains("main:focus { outline: none; }"))
        XCTAssertTrue(html.contains(".skip-link:focus { top: 0; }"),
                      "the link is off screen until it takes focus")
    }

    func testTheThemeSwitchReportsItsStateAndTheScriptKeepsItCurrent() throws {
        let html = page(try report())
        let button = try XCTUnwrap(matches("<button class=\"theme-toggle\"[^>]*>", in: html).first)
        XCTAssertTrue(button.contains("aria-pressed=\"false\""), button)
        XCTAssertTrue(button.contains("aria-label=\"Toggle theme\""), button)
        XCTAssertTrue(html.contains(
            "btn.setAttribute('aria-pressed', next === 'dark' ? 'true' : 'false')"))
    }

    func testReducedMotionAndHighContrastHaveRules() throws {
        let html = page(try report())
        XCTAssertTrue(html.contains("@media (prefers-reduced-motion: reduce)"))
        XCTAssertTrue(html.contains(":target { transition: none; }"))
        let contrast = try XCTUnwrap(html.range(of: "@media (prefers-contrast: more)"))
        let rule = String(html[contrast.lowerBound...].prefix(700))
        XCTAssertTrue(rule.contains(":root[data-theme=\"light\"]"), "a rule for each theme")
        XCTAssertTrue(rule.contains(":root[data-theme=\"dark\"]"), rule)
        XCTAssertTrue(rule.contains("a { text-decoration: underline; }"), rule)
    }

    // MARK: - Tables

    func testEveryTableHasACaptionAndEveryHeaderCellHasAScope() throws {
        for expandAll in [false, true] {
            let html = page(try report(), expandAll: expandAll)
            let tables = matches("<table", in: html)
            XCTAssertGreaterThan(tables.count, 1, "the fixture draws no tables (expandAll \(expandAll))")
            XCTAssertEqual(
                matches("<table class=\"data-table\"><caption class=\"visually-hidden\">[^<]+</caption>",
                        in: html).count,
                tables.count, "a table with no caption (expandAll \(expandAll))")
            XCTAssertTrue(matches("<th>", in: html).isEmpty, "a header cell with no scope")
            XCTAssertFalse(matches("<th scope=\"col\">", in: html).isEmpty)
        }
    }

    func testACaptionIsTheBlockTitleAndIsEscaped() {
        let html = HtmlSectionFormatters.block(
            id: "x", title: "Macs <idle> & more",
            body: HtmlSectionFormatters.renderCappedTable(
                headers: ["Name"], rows: (1 ... 15).map { ["Mac\($0)"] }))
        // The first ten rows and the "Show all" rest are two tables; both are captioned.
        XCTAssertEqual(
            html.components(
                separatedBy: "<caption class=\"visually-hidden\">Macs &lt;idle&gt; &amp; more</caption>"
            ).count - 1, 2, html)
    }

    // MARK: - History charts

    func testTheTimelineChartPointsToItsTableOfValues() throws {
        let html = page(try report())
        let svg = try XCTUnwrap(matches("<svg[^>]*class=\"history-svg\"[^>]*>", in: html).first)
        XCTAssertTrue(svg.contains("role=\"img\""), svg)
        XCTAssertTrue(svg.contains("FileVault %"), "the label names the series: \(svg)")
        XCTAssertTrue(svg.contains("Daily values table"), svg)
        // The table the label names holds a row per day.
        let daily = try XCTUnwrap(html.range(of: "Daily values (2)"))
        XCTAssertTrue(html[daily.upperBound...].prefix(900).contains("<th scope=\"col\">Date</th>"))
    }

    func testTheMacCountChartHasItsValuesAsATableToo() throws {
        let report = try report()
        let svg = report.renderHistorySVG(history: [
            .init(timestamp: "2026-11-01T08:00:00Z", versions: [("15.7", 40), ("26.1", 10)]),
            .init(timestamp: "2026-11-02T08:00:00Z", versions: [("15.7", 38), ("26.1", 14)]),
        ])
        XCTAssertTrue(svg.contains("aria-label=\"Mac count history from 2026-11-01 to 2026-11-02;"), svg)
        XCTAssertTrue(svg.contains("Values by date (2)"), svg)
        XCTAssertTrue(svg.contains("<td>2026-11-01</td><td>50</td>"), svg)
        XCTAssertTrue(svg.contains("<td>2026-11-02</td><td>52</td>"), svg)
    }

    // MARK: - WCAG AA: cleanup tabs and bar labels

    private func cleanupHTML() throws -> String {
        try report().buildCleanupAnalysis(
            classicPolicies: [["general": ["name": "Disabled Policy", "enabled": false],
                               "scope": [String: Any]()]],
            classicProfiles: [], packages: [], scripts: []
        ).html
    }

    /// The sheet with its indentation dropped, so a rule is matched at the start of a line.
    private func sheet() throws -> String {
        try report().buildCSS(accentColor: "#C9970A").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    }

    /// The declarations of every rule whose selector is exactly `selector`.
    private func declarations(_ selector: String, in css: String) -> String {
        css.components(separatedBy: "\n\(selector) {").dropFirst()
            .map { String($0.prefix { $0 != "}" }) }.joined()
    }

    /// The text of every `@media print` block.
    private func printRules(_ css: String) -> String {
        css.components(separatedBy: "@media print {").dropFirst().map { tail in
            var depth = 1
            return String(tail.prefix { char in
                depth += char == "{" ? 1 : char == "}" ? -1 : 0
                return depth > 0
            })
        }.joined()
    }

    /// 2.1.1: the script has no arrow keys, so a tab taken out of the tab order is unreachable.
    func testEveryCleanupTabStaysInTheTabOrder() throws {
        let html = try cleanupHTML()
        XCTAssertEqual(matches("role=\"tab\"", in: html).count, 5, "the fixture draws the tabs")
        XCTAssertEqual(matches("tabindex=\"-1\"", in: html), [])
        XCTAssertFalse(try report().buildScript().contains("setAttribute('tabindex'"))
    }

    func testPrintShowsEveryCleanupPaneUnderItsName() throws {
        let rules = printRules(try sheet())
        XCTAssertTrue(rules.contains(".cleanup-pane { display: block; }"),
                      "paper and PDF show only the first list")
        XCTAssertTrue(rules.contains("content: attr(data-label)"), rules)
        XCTAssertTrue(try cleanupHTML().contains("data-label=\"Unused Scripts (?)\""))
    }

    /// 1.4.3: white on the accent, and on a tint over it, fails with the default and light accents.
    func testTheActiveTabPutsNoTextOnTheAccent() throws {
        let css = try sheet()
        let active = declarations(".cleanup-tab.active", in: css)
        XCTAssertTrue(active.contains("var(--accent-text)"), "the tab still shows it is active")
        XCTAssertFalse(active.contains("background:"), active)
        XCTAssertFalse(active.contains("#fff"), active)
        XCTAssertEqual(declarations(".cleanup-tab.active .cleanup-badge", in: css), "")
    }

    /// 1.4.10: a label cut to one line with an ellipsis is lost at 320 px.
    func testABarLabelWrapsInsteadOfBeingCut() throws {
        let label = declarations(".cohort-bar-key", in: try sheet())
        XCTAssertFalse(label.isEmpty)
        XCTAssertFalse(label.contains("nowrap"), label)
        XCTAssertFalse(label.contains("ellipsis"), label)
    }
}
