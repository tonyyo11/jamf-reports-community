import Foundation
import XCTest
@testable import JamfReports

// MARK: - HtmlCleanupAndTimelineTests
//
// Tests for the cleanupAnalysis and timeline HTML section builders.
// All tests use injected dictionaries directly rather than the filesystem
// to keep them fast and deterministic.

final class HtmlCleanupAndTimelineTests: XCTestCase {

    /// The report's text names what a read refused (`BoundedFile`'s record is process-wide), so a
    /// test that asserts the text of a report built from nothing starts with no refusal in it.
    override func setUp() {
        super.setUp()
        BoundedFile.resetSizeRefusals()
    }

    // MARK: - Helpers

    private func makeReport() -> HtmlReport {
        HtmlReport(config: ReportConfig().withDefaults(), dataDir: URL(fileURLWithPath: "/tmp/nonexistent-html-tests"))
    }

    private func makeTempDir() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("HtmlCleanupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    // MARK: - cleanupAnalysis: flat-list snapshot (no detail)

    func testCleanupAnalysisEmptyWhenNoPoliciesOrProfiles() {
        let report = makeReport()
        let block = report.buildCleanupAnalysis(
            classicPolicies: [],
            classicProfiles: [],
            packages: [],
            scripts: []
        )
        // Nothing was evaluated, so there is no section and the appendix says why.
        XCTAssertTrue(block.html.isEmpty)
        XCTAssertEqual(block.omission, "no classic-policies snapshot")
        // Must not claim "None found" when data was never evaluated.
        XCTAssertFalse(block.html.contains("None found"))
    }

    func testCleanupAnalysisFlatListEmitsHonestNote() {
        let report = makeReport()
        // Flat list (id + name only — no `general` or `scope` fields).
        let flatPolicies: [[String: Any]] = [
            ["id": 1, "name": "Policy A"],
            ["id": 2, "name": "Policy B"],
        ]
        let block = report.buildCleanupAnalysis(
            classicPolicies: flatPolicies,
            classicProfiles: [],
            packages: [],
            scripts: []
        )
        // Must tell the reader detail is required, not "None found".
        XCTAssertFalse(block.html.contains("None found"),
                       "Must not claim clean when data is absent")
        XCTAssertTrue(block.html.isEmpty)
        XCTAssertTrue(
            block.omission?.contains("lists id and name only") == true,
            "Must explain that detail is missing"
        )
    }

    // MARK: - cleanupAnalysis: with detail fields

    func testCleanupDisabledPoliciesExtractsCorrectly() {
        let report = makeReport()
        let policies: [[String: Any]] = [
            ["general": ["name": "Active Policy", "enabled": true], "scope": [:]],
            ["general": ["name": "Disabled Policy", "enabled": false], "scope": [:]],
            ["general": ["name": "Another Active", "enabled": true], "scope": ["all_computers": true]],
        ]
        let disabled = report.cleanupDisabledPolicies(policies)
        XCTAssertEqual(disabled, ["Disabled Policy"])
    }

    func testCleanupDisabledPoliciesSkipsFlatRecords() {
        // Flat records (no `general`) must produce no results.
        let report = makeReport()
        let policies: [[String: Any]] = [
            ["id": 1, "name": "Flat Policy A"],
        ]
        XCTAssertTrue(report.cleanupDisabledPolicies(policies).isEmpty)
    }

    func testCleanupUnscopedPoliciesAllComputersScopeExcluded() {
        let report = makeReport()
        let policies: [[String: Any]] = [
            ["general": ["name": "All Computers", "enabled": true],
             "scope": ["all_computers": true]],
            ["general": ["name": "No Scope", "enabled": true],
             "scope": ["computers": [], "computer_groups": [], "buildings": [], "departments": []]],
        ]
        let unscoped = report.cleanupUnscopedPolicies(policies)
        XCTAssertEqual(unscoped, ["No Scope"])
    }

    func testCleanupUnscopedPoliciesExcludesDisabled() {
        let report = makeReport()
        let policies: [[String: Any]] = [
            ["general": ["name": "Disabled No Scope", "enabled": false],
             "scope": ["computers": [], "computer_groups": []]],
        ]
        // Disabled policies must NOT appear in unscoped list.
        let unscoped = report.cleanupUnscopedPolicies(policies)
        XCTAssertTrue(unscoped.isEmpty)
    }

    func testCleanupUnscopedProfilesAllComputersScopeExcluded() {
        let report = makeReport()
        let profiles: [[String: Any]] = [
            ["general": ["name": "Broad Profile"],
             "scope": ["all_computers": true]],
            ["general": ["name": "Empty Scope Profile"],
             "scope": ["computers": [], "computer_groups": [], "buildings": [], "departments": []]],
        ]
        let unscoped = report.cleanupUnscopedProfiles(profiles)
        XCTAssertEqual(unscoped, ["Empty Scope Profile"])
    }

    // MARK: - cleanupUnusedPackages: critical guard test (all-flagged-unused prevention)

    func testCleanupUnusedPackagesReturnsEmptyWhenNoPackageDetail() {
        // When no policy carries `package_configuration`, we must NOT flag all packages
        // as unused — that would be catastrophically wrong.
        let report = makeReport()
        let packages: [[String: Any]] = [
            ["id": "1", "packageName": "Firefox.pkg"],
            ["id": "2", "packageName": "Zoom.pkg"],
        ]
        let flatPolicies: [[String: Any]] = [
            ["id": 1, "name": "Policy A"],  // no package_configuration
        ]
        let result = report.cleanupUnusedPackages(packages, policies: flatPolicies)
        XCTAssertTrue(result.isEmpty, "Must not flag packages unused when detail is absent")
    }

    func testCleanupUnusedPackagesExcludesReferencedID() {
        let report = makeReport()
        let packages: [[String: Any]] = [
            ["id": "1", "packageName": "Firefox.pkg"],
            ["id": "2", "packageName": "Orphan.pkg"],
        ]
        // Policy references package id "1" only.
        let policies: [[String: Any]] = [
            ["package_configuration": ["packages": [["id": "1", "name": "Firefox.pkg"]]]],
        ]
        let result = report.cleanupUnusedPackages(packages, policies: policies)
        XCTAssertEqual(result, ["Orphan.pkg"])
        XCTAssertFalse(result.contains("Firefox.pkg"))
    }

    func testCleanupUnusedPackagesAllReferencedReturnsEmpty() {
        let report = makeReport()
        let packages: [[String: Any]] = [
            ["id": "5", "packageName": "Referenced.pkg"],
        ]
        let policies: [[String: Any]] = [
            ["package_configuration": ["packages": [["id": "5"]]]],
        ]
        XCTAssertTrue(report.cleanupUnusedPackages(packages, policies: policies).isEmpty)
    }

    // MARK: - cleanupUnusedScripts: same guard pattern

    func testCleanupUnusedScriptsReturnsEmptyWhenNoScriptDetail() {
        let report = makeReport()
        let scripts: [[String: Any]] = [["id": "1", "name": "my_script.sh"]]
        let flatPolicies: [[String: Any]] = [["id": 1, "name": "Policy A"]]
        XCTAssertTrue(report.cleanupUnusedScripts(scripts, policies: flatPolicies).isEmpty)
    }

    func testCleanupUnusedScriptsExcludesReferencedID() {
        let report = makeReport()
        let scripts: [[String: Any]] = [
            ["id": "3", "name": "Used Script"],
            ["id": "7", "name": "Orphan Script"],
        ]
        let policies: [[String: Any]] = [
            ["scripts": [["id": "3", "name": "Used Script"]]],
        ]
        let result = report.cleanupUnusedScripts(scripts, policies: policies)
        XCTAssertEqual(result, ["Orphan Script"])
        XCTAssertFalse(result.contains("Used Script"))
    }

    // MARK: - cleanupAnalysis: full detail render

    func testCleanupAnalysisRendersWithDetailFields() {
        let report = makeReport()
        let policies: [[String: Any]] = [
            ["general": ["name": "Disabled Policy", "enabled": false],
             "scope": [:]],
            ["general": ["name": "Active All Computers", "enabled": true],
             "scope": ["all_computers": true],
             "package_configuration": ["packages": [["id": "1"]]]],
        ]
        let html = report.buildCleanupAnalysis(
            classicPolicies: policies,
            classicProfiles: [],
            packages: [["id": "2", "packageName": "Orphan.pkg"]],
            scripts: []
        ).html
        XCTAssertTrue(html.contains("cleanup-analysis"))
        XCTAssertTrue(html.contains("Cleanup analysis"))
        XCTAssertTrue(html.contains("Disabled Policy"))
        // Tabs must be rendered
        XCTAssertTrue(html.contains("cleanup-tab"))
    }

    // MARK: - cleanupAnalysis: XSS in data values

    func testCleanupAnalysisXSSEscaped() {
        let report = makeReport()
        let xss = "<script>alert(1)</script>"
        let policies: [[String: Any]] = [
            ["general": ["name": xss, "enabled": false], "scope": [:]],
        ]
        let html = report.buildCleanupAnalysis(
            classicPolicies: policies,
            classicProfiles: [],
            packages: [],
            scripts: []
        ).html
        XCTAssertFalse(html.contains("<script>"), "XSS in policy names must be escaped")
        XCTAssertTrue(html.contains("&lt;script&gt;"))
    }

    // MARK: - timeline: loadSummarySnapshots via temp dir

    func testLoadSummarySnapshotsEmptyWhenDirMissing() {
        let report = makeReport()
        let (snapshots, skipped) = report.loadSummarySnapshots()
        // dataDir is /tmp/nonexistent-html-tests so snapshots/summaries doesn't exist.
        XCTAssertTrue(snapshots.isEmpty)
        XCTAssertEqual(skipped, 0)
    }

    func testLoadSummarySnapshotsParsesValidFiles() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Create the snapshots/summaries directory structure.
        let summariesDir = tmp
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
            .deletingLastPathComponent()
            .appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)

        let summary: [String: Any] = [
            "date": "2026-01-15",
            "totalDevices": 100,
            "fileVaultPct": 95.0,
            "sipPct": 99.0,
            "compliancePct": 88.5,
            "source": "jamf-cli",
            "staleCount": 5,
        ]
        let data = try JSONSerialization.data(withJSONObject: summary)
        try data.write(to: summariesDir.appendingPathComponent("summary_2026-01-15.json"))

        // HtmlReport's dataDir is workspace/jamf-cli-data; summaries are at workspace/snapshots/summaries.
        let dataDir = tmp.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let (snapshots, skipped) = report.loadSummarySnapshots()

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(snapshots.first?.date, "2026-01-15")
        XCTAssertEqual(snapshots.first?.totalDevices, 100)
        XCTAssertEqual(snapshots.first?.fileVaultPct, 95.0)
        XCTAssertEqual(snapshots.first?.sipPct, 99.0)
        XCTAssertEqual(snapshots.first?.compliancePct, 88.5)
    }

    func testLoadSummarySnapshotsHandlesIntPct() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let summariesDir = tmp
            .appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)

        // Write an integer fileVaultPct (as the dummy workspace shows: 99 not 99.0).
        let summary: [String: Any] = [
            "date": "2026-05-31",
            "totalDevices": 101,
            "fileVaultPct": 99,
            "sipPct": 1,
            "source": "jamf-cli",
            "staleCount": 101,
        ]
        let data = try JSONSerialization.data(withJSONObject: summary)
        try data.write(to: summariesDir.appendingPathComponent("summary_2026-05-31.json"))

        let dataDir = tmp.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let (snapshots, skipped) = report.loadSummarySnapshots()

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(snapshots.first?.fileVaultPct, 99.0)
        XCTAssertEqual(snapshots.first?.sipPct, 1.0)
    }

    func testLoadSummarySnapshotsSkipsATotalOutsideIntRange() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let summariesDir = tmp.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        // `Int(1e30)` traps; the file counts as skipped, like any other unreadable one.
        let summary: [String: Any] = ["date": "2026-05-31", "totalDevices": 1e30]
        try JSONSerialization.data(withJSONObject: summary)
            .write(to: summariesDir.appendingPathComponent("summary_2026-05-31.json"))

        let dataDir = tmp.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let (snapshots, skipped) = report.loadSummarySnapshots()

        XCTAssertTrue(snapshots.isEmpty)
        XCTAssertEqual(skipped, 1)
    }

    func testLoadSummarySnapshotsSortedOldestFirst() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let summariesDir = tmp.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)

        for (idx, date) in ["2026-03-01", "2026-01-01", "2026-02-01"].enumerated() {
            let s: [String: Any] = [
                "date": date, "totalDevices": idx + 1,
                "source": "jamf-cli", "staleCount": 0,
            ]
            let d = try JSONSerialization.data(withJSONObject: s)
            try d.write(to: summariesDir.appendingPathComponent("summary_\(date).json"))
        }

        let dataDir = tmp.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let (snapshots, skipped) = report.loadSummarySnapshots()

        XCTAssertEqual(snapshots.count, 3)
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(snapshots[0].date, "2026-01-01")
        XCTAssertEqual(snapshots[1].date, "2026-02-01")
        XCTAssertEqual(snapshots[2].date, "2026-03-01")
    }

    // MARK: - The newest summary is not read

    /// Oldest-first summaries whose newest file on disk was not read: `latestSummary` is nil, and
    /// nothing may take a figure from the older day in its place.
    private func unreadNewest(_ older: DailySummary) -> HtmlReport.Inputs {
        var inputs = HtmlReport.Inputs()
        inputs.summaries = [older]
        inputs.newestSummaryNotRead = true
        return inputs
    }

    func testTheHeaderTakesNoJamfCLIVersionFromAnOlderDayWhileTheNewestIsUnread() {
        let provenance = Provenance(
            runID: "r", generatedAt: Date(timeIntervalSince1970: 0), profile: "p",
            jamfCLIVersion: "jamf-cli 1.20.0", jamfTenantURL: nil, operatorUserHost: "u@h")
        var inputs = unreadNewest(DailySummary(
            date: "2026-01-01", totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            provenance: provenance))
        let report = makeReport()
        func version() -> String? {
            report.headerFacts(inputs, profile: "p").first { $0.label == "jamf-cli" }?.value
        }
        XCTAssertNil(version())
        inputs.newestSummaryNotRead = false
        XCTAssertEqual(version(), "1.20.0", "the day's own version, once it is the newest read")
    }

    func testTheStaleRuleBesideTheFigureIsNotAnOlderDaysWhileTheNewestIsUnread() {
        let counted = StaleRule(days: 90, basis: StaleBasis.default)
        let configured = StaleRule(days: 30, basis: StaleBasis.default)
        var inputs = unreadNewest(DailySummary(
            date: "2026-01-01", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: 3, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            staleRule: RecordedStaleRule(counted)))
        XCTAssertEqual(HtmlReport.staleFigureRule(inputs, configured: configured).days, 30)
        inputs.newestSummaryNotRead = false
        XCTAssertEqual(HtmlReport.staleFigureRule(inputs, configured: configured).days, 90)
    }

    // MARK: - timeline section render

    func testBuildTimelineSectionEmptyPlaceholderWhenNoSummaries() {
        let report = makeReport()
        let block = report.buildTimelineSection()
        XCTAssertEqual(block.omission, "no daily summaries yet")
        XCTAssertFalse(block.html.contains("<svg"), "No SVG expected with zero summaries")
    }

    func testBuildTimelineSectionSingleSnapshotNote() {
        let report = makeReport()
        // Inject a single snapshot by using a custom report with a temp dir containing 1 summary.
        let snapshots = [HtmlReport.SummarySnapshot(
            date: "2026-06-01",
            totalDevices: 50,
            fileVaultPct: 90.0,
            sipPct: nil,
            compliancePct: nil
        )]
        let svg = report.renderTimelineSVG(summaries: snapshots)
        XCTAssertTrue(svg.contains("empty-note"), "Single point should emit empty note from SVG helper")
    }

    func testBuildTimelineSectionMultipleSnapshotsRendersSVG() {
        let report = makeReport()
        let snapshots = [
            HtmlReport.SummarySnapshot(date: "2026-04-01", totalDevices: 90, fileVaultPct: 88.0, sipPct: 95.0, compliancePct: 70.0),
            HtmlReport.SummarySnapshot(date: "2026-05-01", totalDevices: 95, fileVaultPct: 92.0, sipPct: 97.0, compliancePct: 75.0),
            HtmlReport.SummarySnapshot(date: "2026-06-01", totalDevices: 100, fileVaultPct: 96.0, sipPct: 99.0, compliancePct: 80.0),
        ]
        let svg = report.renderTimelineSVG(summaries: snapshots)
        XCTAssertTrue(svg.contains("<svg"), "SVG element expected with multiple snapshots")
        XCTAssertTrue(svg.contains("<polyline"), "Trend polyline expected")
        XCTAssertTrue(svg.contains("FileVault"), "FileVault series label expected")
        XCTAssertFalse(svg.contains("<script>"), "No script tags in SVG")
    }

    func testBuildTimelineSectionAllNilMetricsProducesNoSeries() {
        let report = makeReport()
        // Snapshots with only totalDevices, no pct metrics.
        let snapshots = [
            HtmlReport.SummarySnapshot(date: "2026-04-01", totalDevices: 90, fileVaultPct: nil, sipPct: nil, compliancePct: nil),
            HtmlReport.SummarySnapshot(date: "2026-05-01", totalDevices: 95, fileVaultPct: nil, sipPct: nil, compliancePct: nil),
        ]
        let svg = report.renderTimelineSVG(summaries: snapshots)
        // No active series → no polyline segments (but SVG wrapper still present).
        XCTAssertTrue(svg.contains("<svg"))
        XCTAssertFalse(svg.contains("<polyline"))
    }

    // MARK: - timeline: axis, labels, dedupe

    private func snap(_ d: String, _ fv: Double?) -> HtmlReport.SummarySnapshot {
        HtmlReport.SummarySnapshot(date: d, totalDevices: 10, fileVaultPct: fv, sipPct: nil, compliancePct: nil)
    }

    private func axisLabels(_ svg: String) -> [String] {
        svg.components(separatedBy: "text-anchor=\"end\"").dropFirst().compactMap {
            $0.components(separatedBy: ">").dropFirst().first?.components(separatedBy: "<").first
        }
    }

    func testTimelinePercentAxisIsFixedZeroToHundredWithUniqueTicks() {
        let svg = makeReport().renderTimelineSVG(summaries: [snap("2026-04-01", 50.0), snap("2026-04-02", 50.3)])
        XCTAssertEqual(axisLabels(svg), ["0%", "25%", "50%", "75%", "100%"])
    }

    func testTimelineKeepsNewestPerDayAndLabelsFirstAndLast() {
        let days = (1 ... 14).map { snap(String(format: "2026-04-%02d", $0), 90) }
        let dup = days + [snap("2026-04-14", 80)]
        let svg = makeReport().renderTimelineSVG(summaries: dup)
        XCTAssertEqual(svg.components(separatedBy: "<circle").count - 1, 14, "one dot per day")
        XCTAssertEqual(svg.components(separatedBy: ">2026-04-01<").count - 1, 1)
        XCTAssertEqual(svg.components(separatedBy: ">2026-04-14<").count - 1, 1)
        XCTAssertTrue(svg.contains("80.0%") || svg.contains("80%"), "newest value kept")
        XCTAssertEqual(
            HtmlSectionFormatters.labelIndices(count: 14).last, 13)
    }

    func testTimelineSameDayOnlyShowsNote() {
        let svg = makeReport().renderTimelineSVG(summaries: [snap("2026-04-01", 90), snap("2026-04-01", 91)])
        XCTAssertTrue(svg.contains("empty-note"))
    }

    func testLegendSitsBelowDateLabels() {
        let svg = makeReport().renderTimelineSVG(summaries: [snap("2026-04-01", 90), snap("2026-04-02", 91)])
        func y(_ marker: String) -> Double? {
            guard let r = svg.range(of: marker) else { return nil }
            let head = svg[..<r.lowerBound]
            guard let yr = head.range(of: "y=\"", options: .backwards) else { return nil }
            return Double(head[yr.upperBound...].prefix { $0 != "\"" })
        }
        guard let dateY = y(">2026-04-01<"),
              let g = svg.range(of: "translate(")
        else { return XCTFail("missing date or legend") }
        let ty = svg[g.upperBound...].split(separator: ",").dropFirst().first?.split(separator: ")").first
        XCTAssertGreaterThan(Double(ty ?? "") ?? 0, dateY + 6)
    }

    func testHistoryCountAxisStartsAtZeroWithUniqueWholeTicks() {
        let entries = [
            HtmlReport.HistoryEntry(timestamp: "2026-01-01T00:00:00Z", versions: [("15", 2)]),
            HtmlReport.HistoryEntry(timestamp: "2026-01-02T00:00:00Z", versions: [("15", 3)]),
        ]
        let svg = makeReport().renderHistorySVG(history: entries)
        let labels = axisLabels(svg)
        XCTAssertEqual(labels.first, "4")
        XCTAssertEqual(labels.last, "0")
        XCTAssertEqual(Set(labels).count, labels.count)
        let flat = [
            HtmlReport.HistoryEntry(timestamp: "2026-01-01T00:00:00Z", versions: [("15", 5)]),
            HtmlReport.HistoryEntry(timestamp: "2026-01-02T00:00:00Z", versions: [("15", 5)]),
        ]
        let l2 = axisLabels(makeReport().renderHistorySVG(history: flat))
        XCTAssertEqual(Set(l2).count, l2.count)
    }

    func testHistorySameDayEntriesCollapse() {
        let e = { (t: String, c: Int) in HtmlReport.HistoryEntry(timestamp: t, versions: [("15", c)]) }
        let svg = makeReport().renderHistorySVG(history: [
            e("2026-01-01T01:00:00Z", 5), e("2026-01-01T09:00:00Z", 6), e("2026-01-02T00:00:00Z", 7),
        ])
        XCTAssertEqual(svg.components(separatedBy: "<circle").count - 1, 2)
    }

    func testPercentBarsClampAndKeyIsTruncatable() {
        let html = HtmlSectionFormatters.renderPercentBars([("A very long title", 250), ("B", -5)])
        XCTAssertTrue(html.contains("width:100%"))
        XCTAssertFalse(html.contains("250"))
        XCTAssertTrue(html.contains("title=\"A very long title\""))
        XCTAssertTrue(HtmlSectionFormatters.additionalCSS.contains("text-overflow: ellipsis"))
    }

    // MARK: - timeline: XSS in date labels

    func testTimelineSVGXSSInDateEscaped() {
        let report = makeReport()
        let xss = "<script>alert(1)</script>"
        let snapshots = [
            HtmlReport.SummarySnapshot(date: xss, totalDevices: 50, fileVaultPct: 90.0, sipPct: nil, compliancePct: nil),
            HtmlReport.SummarySnapshot(date: "2026-05-01", totalDevices: 55, fileVaultPct: 91.0, sipPct: nil, compliancePct: nil),
        ]
        let svg = report.renderTimelineSVG(summaries: snapshots)
        XCTAssertFalse(svg.contains("<script>"), "XSS in date strings must be escaped")
        XCTAssertTrue(svg.contains("&lt;script&gt;"))
    }

    // MARK: - loadSummarySnapshots: snake_case key support (Fix 7)

    func testLoadSummarySnapshotsAcceptsSnakeCaseKeys() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let summariesDir = tmp.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)

        // Python v3.5 / legacy export format: snake_case keys.
        let summary: [String: Any] = [
            "date": "2026-03-15",
            "total_devices": 120,
            "filevault_pct": 88.5,
            "sip_pct": 97.0,
            "compliance_pct": 72.3,
            "source": "csv",
            "stale_count": 8,
        ]
        let data = try JSONSerialization.data(withJSONObject: summary)
        try data.write(to: summariesDir.appendingPathComponent("summary_2026-03-15.json"))

        let dataDir = tmp.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let (snapshots, skipped) = report.loadSummarySnapshots()

        XCTAssertEqual(snapshots.count, 1, "snake_case summary must be accepted")
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(snapshots.first?.totalDevices, 120)
        XCTAssertEqual(snapshots.first?.fileVaultPct, 88.5)
        XCTAssertEqual(snapshots.first?.sipPct, 97.0)
        XCTAssertEqual(snapshots.first?.compliancePct, 72.3)
    }

    func testLoadSummarySnapshotsCountsUnparseable() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let summariesDir = tmp.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)

        // Valid file.
        let good: [String: Any] = ["date": "2026-04-01", "totalDevices": 50, "source": "jamf-cli", "staleCount": 0]
        let goodData = try JSONSerialization.data(withJSONObject: good)
        try goodData.write(to: summariesDir.appendingPathComponent("summary_2026-04-01.json"))

        // Missing totalDevices / total_devices → will be skipped.
        let bad: [String: Any] = ["date": "2026-04-02", "source": "jamf-cli"]
        let badData = try JSONSerialization.data(withJSONObject: bad)
        try badData.write(to: summariesDir.appendingPathComponent("summary_2026-04-02.json"))

        let dataDir = tmp.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let (snapshots, skipped) = report.loadSummarySnapshots()

        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(skipped, 1, "file missing totalDevices must count as skipped")
    }

    // MARK: - buildScript: cleanup-tab handler (Fix 1)

    func testBuildScriptContainsCleanupTabHandler() {
        let report = makeReport()
        let script = report.buildScript()
        XCTAssertTrue(
            script.contains("cleanup-tab"),
            "buildScript must include a click delegation handler for .cleanup-tab buttons"
        )
        XCTAssertTrue(
            script.contains("data-target"),
            "cleanup-tab handler must look up the data-target attribute to identify the target pane"
        )
        XCTAssertTrue(
            script.contains("cleanup-pane"),
            "cleanup-tab handler must toggle .active on .cleanup-pane elements"
        )
    }
}
