import Foundation
import XCTest
@testable import JamfReports

/// The HTML report over the fleet-scope fixture (30 Macs: 4 unmanaged, 2 with no managed state,
/// one pair sharing a serial, a security row with no serial; 10 mobile devices, 2 unmanaged)
/// with `devices.exclude_unmanaged` on, compared to the daily summary over the same files. The
/// default-off twin is `FleetScopeDefaultOffTests`; the PDF renders this same page.
final class FleetScopeHtmlTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!

    private static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ScopeHtml-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            try install(kind, object: try fixture(kind))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func fixture(_ kind: String) throws -> Any {
        try JSONSerialization.jsonObject(
            with: Data(contentsOf: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json")))
    }

    private func install(_ kind: String, object: Any, hoursAgo: Double = 1) throws {
        let target = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600 * hoursAgo))
        try JSONSerialization.data(withJSONObject: object)
            .write(to: target.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    private let on = "devices:\n  exclude_unmanaged: true\n"

    private func report(_ yaml: String? = nil) throws -> HtmlReport {
        let config = try yaml.map { try ConfigLoader.loadFromString($0) } ?? ReportConfig()
        return HtmlReport(config: config, dataDir: dataDir, now: Self.day)
    }

    private func inputs(_ yaml: String? = nil) throws -> (HtmlReport, HtmlReport.Inputs) {
        let report = try report(yaml)
        return (report, report.loadInputs(for: Set(SectionID.allCases)))
    }

    /// The summary the engine writes over the same files, where the HTML report reads it.
    private func summary(config yaml: String) throws -> DailySummary {
        let summariesDir = root.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try? FileManager.default.removeItem(at: summariesDir)
        let engine = ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summariesDir,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day),
            .wrote)
        let file = summariesDir.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    private func page(_ yaml: String? = nil) async throws -> String {
        let out = root.appendingPathComponent("report-\(UUID().uuidString).html")
        try await report(yaml).generate(outputURL: out, profileName: "scope")
        return try String(contentsOf: out, encoding: .utf8)
    }

    /// The tile figure beside `label` in the security controls row.
    private func tile(_ label: String, in html: String) -> String? {
        let pattern = "<div class=\"tile-value\">([^<]*)</div>\\s*<div class=\"tile-label\">"
            + NSRegularExpression.escapedPattern(for: label) + "</div>"
        guard let match = html.range(of: pattern, options: .regularExpression) else { return nil }
        let text = String(html[match])
        return text.range(of: ">[^<]+<", options: .regularExpression)
            .map { String(text[$0].dropFirst().dropLast()) }
    }

    // MARK: Agreement with the summary

    func testTheSecurityTilesAndTheMacCountAreTheSummarysFigures() async throws {
        let kept = try summary(config: on)
        let html = try await page(on)
        XCTAssertEqual(kept.totalDevices, 26)
        XCTAssertEqual(tile("Computers", in: html), "26")
        XCTAssertEqual(tile("FileVault", in: html), "92.3%")
        XCTAssertEqual(tile("SIP", in: html), "96.2%")
        XCTAssertEqual(tile("Firewall", in: html), "46.2%")
        XCTAssertEqual(kept.fileVaultPct, 92.3)
        XCTAssertEqual(kept.sipPct, 96.2)
        XCTAssertEqual(kept.firewallPct, 46.2)
        XCTAssertTrue(html.contains("<span class=\"fact\">Macs: <strong>26</strong></span>"),
                      "the header agrees with the tile")
    }

    func testThePDFSourceCountsTheSameMacs() async throws {
        let out = root.appendingPathComponent("pdf-source.html")
        var pdf = try report(on)
        pdf.expandAll = true
        try await pdf.generate(outputURL: out, profileName: "scope")
        let html = try String(contentsOf: out, encoding: .utf8)
        XCTAssertEqual(tile("Computers", in: html), "26")
        XCTAssertEqual(tile("Firewall", in: html), "46.2%")
    }

    func testTheStaleFigureAndTheKeptListsAgreeWithTheSummary() throws {
        let kept = try summary(config: on)
        let (_, scoped) = try inputs(on)
        XCTAssertEqual(scoped.computers.count, 30, "the raw list stays whole")
        XCTAssertEqual(scoped.macRows.count, 26)
        XCTAssertEqual(scoped.complianceRows.count, 26)
        XCTAssertEqual(scoped.totalDevices, 26)
        XCTAssertEqual(scoped.agentFleetDevices, 30, "agent coverage divides by every Mac")
        XCTAssertEqual(HtmlReport.staleFigure(scoped)?.count, kept.staleCount)
        XCTAssertEqual(scoped.scopeRun?.macsLeftOut, 4)
    }

    func testTheStaleCountOfTheKeptRowsIsTheSummarysWithoutTheBinaryMissingMacs() throws {
        let (report, scoped) = try inputs(on)
        let (_, whole) = try inputs()
        XCTAssertLessThan(scoped.staleMacCount, whole.staleMacCount)
        let stale = report.staleComputers(scoped.macRows, now: Self.day).count
        XCTAssertEqual(stale, scoped.staleMacCount)
        let names = report.staleComputers(scoped.macRows, now: Self.day)
            .map { report.inventoryName($0.item) }
        XCTAssertFalse(names.contains("Fleet-Mac-01"), "an unmanaged Mac is not counted")
    }

    // MARK: Whole fleet on purpose

    func testBinaryMissingMacsKeepTheirCountAndTheirRowsWhenUnmanaged() throws {
        let (report, scoped) = try inputs(on)
        let (_, whole) = try inputs()
        XCTAssertEqual(whole.binaryMissingCount, 2)
        XCTAssertEqual(scoped.binaryMissingCount, 2, "Mac 3 is unmanaged and still counted")
        XCTAssertEqual(scoped.keptBinaryMissingCount, 1, "only Mac 10 is among the kept Macs")
        let listed = report.interventionMacs(scoped.interventionRows, now: Self.day)
            .filter(\.binaryMissing).map { report.inventoryName($0.item) }.sorted()
        XCTAssertEqual(listed, ["Fleet-Mac-03", "Fleet-Mac-10"])
    }

    func testTheIncludesNoteCountsTheBinaryMissingMacsTheSummaryHolds() throws {
        _ = try summary(config: on)
        let (_, scoped) = try inputs(on)
        XCTAssertEqual(HtmlReport.staleFigure(scoped)?.includingBinaryMissing, 1)
        XCTAssertEqual(HtmlReport.binaryMissingNote(scoped),
                       "includes 1 without the Jamf binary, listed apart")
    }

    func testP0ManagementAndTheSafetyNetAreTheSameWithTheSwitchOnAndOff() throws {
        _ = try summary(config: on)
        let (_, scoped) = try inputs(on)
        let (_, whole) = try inputs()
        XCTAssertEqual(scoped.p0Gaps, whole.p0Gaps)
        XCTAssertEqual(scoped.wholeFleet?.p0, whole.fleet?.p0)
        XCTAssertEqual(HtmlReport.managementSentences(scoped.management),
                       HtmlReport.managementSentences(whole.management))
        XCTAssertEqual(scoped.safetyNet?.attentionSentence, whole.safetyNet?.attentionSentence)
    }

    // MARK: Mobile

    func testTheMobileSectionCountsTheKeptDevicesAndNamesWhatWasLeftOut() async throws {
        let (_, scoped) = try inputs(on)
        XCTAssertEqual(scoped.mobile?.totalDevices, 8)
        XCTAssertEqual(scoped.mobileLeftOut, 2)
        let html = try await page(on)
        XCTAssertTrue(html.contains("Mobile devices (8)"))
        XCTAssertTrue(html.contains("Unmanaged left out"))
        XCTAssertFalse(html.contains("<div class=\"count-label\">Managed</div>"))
        let (_, whole) = try inputs()
        XCTAssertEqual(whole.mobile?.totalDevices, 10)
        XCTAssertNil(whole.mobileLeftOut)
    }

    // MARK: Edges

    func testAnUnreadableComputersFileLeavesEveryMacFigureWholeFleet() throws {
        for kind in ["computers", "device-compliance"] {
            try FileManager.default.removeItem(at: dataDir.appendingPathComponent(kind))
        }
        let (_, scoped) = try inputs(on)
        XCTAssertNil(scoped.keptComputers)
        XCTAssertEqual(scoped.totalDevices, 30)
        XCTAssertNil(scoped.scopeRun?.macsLeftOut)
    }

    func testAnOverviewOnlyTotalStaysWholeFleet() throws {
        try FileManager.default.removeItem(at: dataDir.appendingPathComponent("security"))
        let (_, scoped) = try inputs(on)
        let (_, whole) = try inputs()
        XCTAssertEqual(scoped.totalDevices, whole.totalDevices, "server-wide, and captioned so")
        XCTAssertNil(scoped.scopeRun?.keptMacs)
        XCTAssertTrue(scoped.totalIsWholeFleet)
        let (report, _) = try inputs(on)
        XCTAssertTrue(report.scopeNote(scoped)?.wholeFleetFigures.contains("Total Computers") == true)
        XCTAssertFalse(whole.totalIsWholeFleet)
    }

    /// The P0 Macs are counted over every Mac in the security report; with the switch on the
    /// header counts the kept Macs, so the sentence names its source. Off, the counts agree.
    func testTheP0SentenceNamesTheSecurityReportOnlyWhenTheHeaderCountsOtherMacs() throws {
        for (yaml, named) in [(on, true), (nil, false)] as [(String?, Bool)] {
            let (report, built) = try inputs(yaml)
            // A missing sentence fails here; a nil would read as "not named" and pass when off.
            let text = try XCTUnwrap(
                report.attentionItems(built, shown: Set(SectionID.allCases))
                    .map(\.text).first { $0.contains("P0 security gap") })
            XCTAssertEqual(text.contains(" in the security report"), named, text)
        }
    }

    func testTheSwitchOffBuildsNoScopeAndKeepsEveryList() throws {
        let (_, whole) = try inputs()
        XCTAssertNil(whole.scopeRun)
        XCTAssertNil(whole.keptComputers)
        XCTAssertNil(whole.interventionComputers)
        XCTAssertNil(whole.wholeFleetDevices)
        XCTAssertEqual(whole.macRows.count, 30)
        XCTAssertEqual(whole.agentFleetDevices, whole.totalDevices)
    }
}
