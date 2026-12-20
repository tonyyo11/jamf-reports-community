import XCTest
@testable import JamfReports

final class FigureSourceTests: XCTestCase {
    private func day(_ source: String, on date: String = "2026-12-01") -> DailySummary {
        DailySummary(
            date: date, totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: source)
    }

    func testEachKnownSourceHasItsOwnName() {
        XCTAssertEqual(FigureSource.name(of: [day("jamf-cli")]), "jamf-cli snapshots")
        XCTAssertEqual(FigureSource.name(of: [day("csv")]), "CSV export")
        XCTAssertEqual(FigureSource.name(of: [day("demo")]), "demo data")
    }

    func testMixedDaysNameEachSourceOnceInAFixedOrder() {
        XCTAssertEqual(
            FigureSource.name(of: [day("csv"), day("jamf-cli"), day("csv"), day("jamf-cli")]),
            "jamf-cli snapshots + CSV export")
    }

    func testAnUnknownValueIsNotCopiedAndNoDaysNameNothingKnown() {
        XCTAssertEqual(FigureSource.name(of: [day("tenant-name-here")]), "saved summaries")
        XCTAssertEqual(
            FigureSource.name(of: [day("jamf-cli"), day("tenant-name-here")]),
            "jamf-cli snapshots + saved summaries")
        XCTAssertEqual(FigureSource.name(of: []), "saved summaries")
    }

    func testDemoModeSaysDemoDataWhateverTheDaysCarry() {
        XCTAssertEqual(FigureSource.name(of: [day("jamf-cli")], demo: true), "demo data")
        XCTAssertEqual(FigureSource.name(of: [], demo: true), "demo data")
    }

    /// A day the chart does not draw has no say in the name.
    func testOnlyTheDaysADrawnChartUsesAreNamed() throws {
        let days = [day("jamf-cli", on: "2026-12-01"), day("csv", on: "2026-12-02")]
        let first = try XCTUnwrap(days[0].parsedDate)
        let second = try XCTUnwrap(days[1].parsedDate)
        XCTAssertEqual(FigureSource.name(of: days, drawnOn: [second]), "CSV export")
        XCTAssertEqual(
            FigureSource.name(of: days, drawnOn: [first, second]), "jamf-cli snapshots + CSV export")
        XCTAssertEqual(FigureSource.name(of: days, drawnOn: []), "saved summaries")
        XCTAssertEqual(FigureSource.name(of: days, drawnOn: [first], demo: true), "demo data")
    }

    /// A chart footnote that names a report command says demo data in the demo workspace, where
    /// no command ran.
    func testAFootnoteNamesItsCommandOnlyOutsideDemoMode() {
        XCTAssertEqual(
            FigureSource.named("pro report security", demo: false), "pro report security")
        XCTAssertEqual(FigureSource.named("pro report security", demo: true), "demo data")
    }

    func testNamingStoredSourcesDirectlyAgreesWithNamingTheirDays() {
        XCTAssertEqual(
            FigureSource.name(ofSources: ["csv", "jamf-cli"]), "jamf-cli snapshots + CSV export")
        XCTAssertEqual(FigureSource.name(ofSources: []), "saved summaries")
        XCTAssertEqual(FigureSource.name(ofSources: ["jamf-cli"], demo: true), "demo data")
    }

    /// The footers the image exports build, each through the static function its view calls: the
    /// command in a live workspace, demo data in the demo one, and the rest of the line unchanged.
    func testEachExportFootnoteNamesItsCommandOrDemoData() {
        XCTAssertEqual(
            CompliancePostureView.bandsFootnote(total: 1, demo: false),
            "Source: pro report security · 1 device banded by control-gap count")
        XCTAssertEqual(
            CompliancePostureView.bandsFootnote(total: 5, demo: true),
            "Source: demo data · 5 devices banded by control-gap count")
        XCTAssertEqual(
            CompliancePostureView.mscpFootnote(devicesWithData: 3, totalDevices: 4, demo: false),
            "Source: mSCP Extension Attribute · 3 of 4 devices evaluated")
        XCTAssertEqual(
            CompliancePostureView.mscpFootnote(devicesWithData: 1, totalDevices: 1, demo: true),
            "Source: demo data · 1 of 1 device evaluated")
        XCTAssertEqual(
            SecurityPostureView.osFootnote(hasTotal: true, total: 9, demo: false),
            "Source: pro report security · 9 devices")
        XCTAssertEqual(
            SecurityPostureView.osFootnote(hasTotal: false, total: 0, demo: false),
            "Source: pro report security")
        XCTAssertEqual(
            SecurityPostureView.osFootnote(hasTotal: true, total: 1, demo: false),
            "Source: pro report security · 1 device")
        XCTAssertEqual(
            UpdatesView.planStateFootnote(hasTotal: true, planTotal: 1, demo: false),
            "Source: pro report update-status · 1 plan tracked")
        XCTAssertEqual(
            SecurityPostureView.osFootnote(hasTotal: true, total: 9, demo: true),
            "Source: demo data · 9 devices")
        XCTAssertEqual(
            UpdatesView.planStateFootnote(hasTotal: true, planTotal: 4, demo: false),
            "Source: pro report update-status · 4 plans tracked")
        XCTAssertEqual(
            UpdatesView.planStateFootnote(hasTotal: true, planTotal: 4, demo: true),
            "Source: demo data · 4 plans tracked")
        XCTAssertEqual(
            ProtectView.alertsFootnote(total: 1, demo: false),
            "Source: jamf-cli protect alerts · 1 open alert")
        XCTAssertEqual(
            ProtectView.alertsFootnote(total: 3, demo: true), "Source: demo data · 3 open alerts")
        // A large fleet groups its digits, as the bar labels beside them do.
        XCTAssertEqual(
            CompliancePostureView.bandsFootnote(total: 12_345, demo: false),
            "Source: pro report security · 12,345 devices banded by control-gap count")
        XCTAssertEqual(
            CompliancePostureView.mscpFootnote(
                devicesWithData: 1_200, totalDevices: 1_234, demo: false),
            "Source: mSCP Extension Attribute · 1,200 of 1,234 devices evaluated")
        XCTAssertEqual(
            SecurityPostureView.osFootnote(hasTotal: true, total: 1_234, demo: false),
            "Source: pro report security · 1,234 devices")
        XCTAssertEqual(
            UpdatesView.planStateFootnote(hasTotal: true, planTotal: 1_234, demo: false),
            "Source: pro report update-status · 1,234 plans tracked")
        XCTAssertEqual(
            ProtectView.alertsFootnote(total: 1_234, demo: false),
            "Source: jamf-cli protect alerts · 1,234 open alerts")
    }

    /// A footnote builder takes `demo:`, and only the call can pass the workspace's own flag, so
    /// this reads the sources: every Views file that runs an image export is listed here with the
    /// call that hands the workspace's flag to the footer's source, and none passes a literal.
    /// An export in a file that is not listed fails, so a new one adds its row.
    func testEveryExportPassesTheWorkspacesDemoFlag() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        let sites: [(file: String, calls: [String])] = [
            ("CompliancePostureView.swift", [
                #"footnote: Self\.bandsFootnote\([^)]*demo: workspace\.demoMode\)"#,
                #"footnote: Self\.mscpFootnote\([^)]*demo: workspace\.demoMode\)"#]),
            ("SecurityPostureView.swift", [
                #"footnote: Self\.osFootnote\([^)]*demo: workspace\.demoMode\)"#]),
            ("UpdatesView.swift", [
                #"footnote: Self\.planStateFootnote\([^)]*demo: workspace\.demoMode\)"#]),
            ("ProtectView.swift", [
                #"footnote: Self\.alertsFootnote\([^)]*demo: workspace\.demoMode\)"#]),
            ("PatchView.swift", [
                #"source: FigureSource\.named\(FigureSource\.jamfCLI, "#
                    + #"demo: workspace\.demoMode\)"#]),
            ("ExtensionAttributesView.swift", [
                #"FigureSource\.named\("ea-results", demo: workspace\.demoMode\)"#]),
            ("TrendsView+Archive.swift", [
                #"source: hero\.figureSource\(in: trendStore, demo: workspaceStore\.demoMode\)"#]),
        ]
        let listed = Set(sites.map(\.file))
        let exporting = try FileManager.default.contentsOfDirectory(atPath: views.path)
            .filter { $0.hasSuffix(".swift") }
            .filter {
                let text = try? String(
                    contentsOf: views.appendingPathComponent($0), encoding: .utf8)
                return text?.contains("DashboardChartExport.run(") == true
                    || text?.contains("DashboardChartExport.render(") == true
            }
        XCTAssertEqual(
            Set(exporting), listed, "a Views file runs an export this test does not list")
        let literal = try NSRegularExpression(pattern: #"demo:\s*(true|false)\b"#)
        for (file, calls) in sites {
            let text = try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            for call in calls {
                let pattern = try NSRegularExpression(
                    pattern: call, options: [.dotMatchesLineSeparators])
                XCTAssertEqual(
                    pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)),
                    1, "\(file): \(call)")
            }
            XCTAssertEqual(
                literal.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)),
                0, "\(file) hard-codes the demo flag")
        }
    }
}
