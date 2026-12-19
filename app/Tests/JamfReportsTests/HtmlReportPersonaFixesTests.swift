import XCTest
@testable import JamfReports

/// The report defects the HTML persona review found on the committed fixtures: a share with no
/// stated base, a patching summary that read "not measured" as 0, a mobile family that vanished
/// from the cards, colours below AA, and a blank cell.
@MainActor
final class HtmlReportPersonaFixesTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    /// The nine fixture kinds `verify` stages, as a report's data folder.
    private func fixtureReport() throws -> HtmlReport {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HtmlPersonaFixes-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for (kind, folder) in [
            ("overview", "overview"), ("security", "security"), ("patch-status", "patch-status"),
            ("policy-status", "policy-status"), ("computers-list", "computers"),
            ("mobile-devices-list", "mobile-devices-list"),
        ] {
            try FileManager.default.createDirectory(
                at: dataDir.appendingPathComponent(folder).deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: TestFixtures.dir("jamf-cli-data/\(kind)"),
                to: dataDir.appendingPathComponent(folder))
        }
        return HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
    }

    // MARK: - A share names its base

    func testASecurityShareIsOverTheMacsThatReportedIt() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        let html = report.buildSecurityControls(inputs).html
        XCTAssertTrue(html.contains("on for 1 of 1 reporting Macs"), html)
        XCTAssertTrue(html.contains("not reported: 100"), html)
        XCTAssertTrue(html.contains(">100%<") || html.contains(">100.0%<"), html)
        XCTAssertFalse(html.contains(">1.0%<"), "1 of 101 beside a green tile")
    }

    func testATileStatesItsStatusInWordsAsWellAsColour() {
        let report = HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: URL(fileURLWithPath: "/tmp/nonexistent"))
        let html = report.buildSummaryTiles(
            total: 10, fileVaultPct: 100, sipPct: 85, firewallPct: 40, gatekeeperPct: nil,
            fleet: nil)
        XCTAssertTrue(html.contains("On track"), html)
        XCTAssertTrue(html.contains("Check"), html)
        XCTAssertTrue(html.contains("Needs action"), html)
        XCTAssertEqual(html.components(separatedBy: "On track").count, 2, "one tile only")
    }

    // MARK: - Two sources, two figures

    func testTheHeaderNamesTheSourceWhenTheMacCountsDiffer() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.macCountsDiffer, "3 computers rows against 101 in the security report")
        let facts = report.headerFacts(inputs, profile: "")
        XCTAssertEqual(facts.first { $0.label == "Macs" }?.value, "3 (computers list)")
        XCTAssertTrue(
            report.buildSecurityControls(inputs).html.contains("from the security report"))
    }

    func testTheP0SentenceNamesTheMacsBehindTheGaps() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        let text = report.attentionItems(inputs, shown: Set(SectionID.allCases))
            .map(\.text).first { $0.contains("P0 security gap") }
        XCTAssertNotNil(text)
        XCTAssertTrue(text?.contains(" gaps on ") == true || text?.contains(" gap on ") == true,
                      text ?? "")
    }

    // MARK: - Not measured is not zero

    func testPatchingSaysNoTitleMeasuredWhereNoTitleHasAShare() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.patchStatus.allSatisfy { report.patchTitlePct($0) == nil })
        XCTAssertEqual(report.groupSummary(.patching, shown: [], inputs: inputs),
                       "no title measured")
        let queue = report.buildPatchQueue(patchStatus: inputs.patchStatus)
        XCTAssertEqual(queue.omission, "no patch title has a measured share")
    }

    func testPatchingCountsOnlyTheTitlesThatHaveAShare() throws {
        let report = try fixtureReport()
        var inputs = report.loadInputs(for: [.patchQueue])
        inputs.patchStatus = [
            ["title": "A", "total": 10, "on_latest": 4, "on_other": 6],
            ["title": "B", "total": 10, "on_latest": 10, "on_other": 0],
            ["title": "C", "total": 0, "compliance_pct": "N/A"],
        ]
        XCTAssertEqual(report.groupSummary(.patching, shown: [], inputs: inputs),
                       "1 title behind · 1 under 50%")
        let allCurrent: [[String: Any]] = [
            ["title": "B", "total": 10, "on_latest": 10, "on_other": 0],
            ["title": "C", "total": 0, "compliance_pct": "N/A"],
        ]
        XCTAssertEqual(report.buildPatchQueue(patchStatus: allCurrent).omission,
                       "every measured patch title is on its latest version")
    }

    // MARK: - A family that is not named

    func testADeviceNoFamilyNamesIsCountedAsOther() throws {
        let report = try fixtureReport()
        let snapshot = try XCTUnwrap(report.loadInputs(for: [.mobileFleet]).mobile)
        XCTAssertEqual(
            snapshot.iPadCount + snapshot.iPhoneCount + snapshot.appleTVCount
                + snapshot.visionProCount + snapshot.otherCount, snapshot.totalDevices)
        XCTAssertGreaterThan(snapshot.otherCount, 0, "the fixture holds two Android rows")
        XCTAssertTrue(report.mobileHeadline(snapshot).contains("\(snapshot.otherCount) other"))
        XCTAssertTrue(report.buildMobileFleet(snapshot).html.contains(">Other<"))
    }

    // MARK: - Colours

    func testTheAccentAsTextClearsAAOnEveryBackgroundOfItsTheme() {
        let backgrounds: [(dark: Bool, hex: [UInt32])] = [
            (false, [0xF5F7FA, 0xFFFFFF]), (true, [0x1A1A2E, 0x16213E, 0x0F3460]),
        ]
        for accent in ["#2D5EA2", "#000000", "#FFFFFF", "#FFD400", "#F00", "#123"] {
            for (dark, hexes) in backgrounds {
                for minimum in [HtmlAccentText.aa, HtmlAccentText.enhanced] {
                    let text = HtmlAccentText.text(accentHex: accent, dark: dark, minimum: minimum)
                    let rgb = HtmlAccentText.rgb(ofHex: text)
                    XCTAssertNotNil(rgb, text)
                    for background in hexes {
                        let ratio = HtmlAccentText.ratio(rgb ?? 0, background)
                        XCTAssertGreaterThanOrEqual(
                            ratio, minimum, "\(accent) \(dark ? "dark" : "light") \(text)")
                    }
                }
            }
        }
    }

    func testAnAccentThatIsAlreadyReadableStaysAsChosen() {
        XCTAssertEqual(
            HtmlAccentText.text(accentHex: "#1B3A6B", dark: false, minimum: HtmlAccentText.aa),
            "#1B3A6B")
    }

    func testTextRulesUseTheTextAccentAndNoRuleLeavesAFillAsText() throws {
        let css = HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: URL(fileURLWithPath: "/tmp/nonexistent")).buildCSS(accentColor: "#2D5EA2")
        XCTAssertTrue(css.contains("--accent-text:"))
        XCTAssertFalse(css.contains("color: var(--accent);"), "text uses --accent-text")
        XCTAssertTrue(css.contains("tr.row-warn td { color: #b84700; }"))
        XCTAssertTrue(css.contains("@media (max-width: 700px)"))
    }

    func testTheVerifyFooterIsNotFadedBelowAA() throws {
        let report = try fixtureReport()
        let document = report.buildDocument(
            outputURL: URL(fileURLWithPath: "/tmp/report.html"), mainBody: "<p>x</p>",
            inputs: report.loadInputs(for: []), profile: "p", glance: nil)
        let footer = try XCTUnwrap(
            document.components(separatedBy: "class=\"verify-footer\"").dropFirst().first)
        XCTAssertFalse(footer.prefix(120).contains("opacity"), "the footer text keeps its contrast")
    }

    // MARK: - A blank cell

    func testABlankCellIsADash() {
        let html = HtmlSectionFormatters.renderTable(
            headers: ["Name", "Serial"], rows: [["A", ""], ["B", "  "], ["C", "X1"]])
        XCTAssertEqual(html.components(separatedBy: "<td>\u{2014}</td>").count, 3, html)
        XCTAssertTrue(html.contains("<td>X1</td>"))
    }
}
