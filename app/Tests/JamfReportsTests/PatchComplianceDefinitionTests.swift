import Foundation
import XCTest
@testable import JamfReports

/// Epic #207 C1: patch compliance is `Σ on_latest / Σ total` over titles that have devices,
/// on every surface. The summary writer, the Compliance Posture sheet, the Executive Summary
/// and the Patch screen all read it from `PatchStatusService.fleetCompliancePct`.
///
/// Fixture, worked by hand. Three titles of different sizes:
///   Chrome 450 of 500 = 90%, Zoom 20 of 100 = 20%, Slack 10 of 10 = 100%.
/// Device-weighted: (450 + 20 + 10) / (500 + 100 + 10) = 480 / 610 = 78.689%.
/// The per-title mean the summary used before: (90 + 20 + 100) / 3 = 70.0%.
final class PatchComplianceDefinitionTests: XCTestCase {

    private var tmpDirs: [URL] = []
    private var anchor: Date!

    override func setUp() {
        super.setUp()
        anchor = GoldenFleetClock.anchorNoon()
    }

    override func tearDown() {
        for dir in tmpDirs { try? FileManager.default.removeItem(at: dir) }
        tmpDirs.removeAll()
        super.tearDown()
    }

    private func makeRoot() -> URL {
        let root = GoldenFleetWorkspace.freshRoot()
        tmpDirs.append(root)
        return root
    }

    private static let weighted = 480.0 / 610.0 * 100.0

    private func row(_ title: String, onLatest: Int, total: Int) -> PatchStatusRow {
        PatchStatusRow(
            title: title, id: title, onLatest: onLatest, onOther: max(total - onLatest, 0),
            total: total, latest: "1.0",
            compliancePct: String(format: "%.1f%%", total > 0
                ? Double(onLatest) / Double(total) * 100 : 0)
        )
    }

    private var threeTitles: [PatchStatusRow] {
        [row("Chrome", onLatest: 450, total: 500),
         row("Zoom", onLatest: 20, total: 100),
         row("Slack", onLatest: 10, total: 10)]
    }

    private var threeTitleSnapshotRows: [[String: Any]] {
        [GoldenFleetWorkspace.patchRow(id: "1", title: "Chrome", onLatest: 450, total: 500),
         GoldenFleetWorkspace.patchRow(id: "2", title: "Zoom", onLatest: 20, total: 100),
         GoldenFleetWorkspace.patchRow(id: "3", title: "Slack", onLatest: 10, total: 10)]
    }

    // MARK: - The function

    func testFigureWeighsEveryDeviceEquallyNotEveryTitle() throws {
        let pct = try XCTUnwrap(PatchStatusService.fleetCompliancePct(threeTitles))
        XCTAssertEqual(pct, Self.weighted, accuracy: 0.0001)
        XCTAssertEqual(pct, 78.689, accuracy: 0.001)
        XCTAssertNotEqual(pct, 70.0, accuracy: 1.0, "the old per-title mean")
    }

    func testTitleWithoutDevicesIsLeftOutOfBothSums() throws {
        // Some jamf-cli builds report a parseable "0%" for a title nobody has.
        let rows = threeTitles + [row("Empty", onLatest: 0, total: 0)]
        let pct = try XCTUnwrap(PatchStatusService.fleetCompliancePct(rows))
        XCTAssertEqual(pct, Self.weighted, accuracy: 0.0001)
    }

    func testNoTitleWithDevicesIsNilNotZero() {
        XCTAssertNil(PatchStatusService.fleetCompliancePct([]))
        XCTAssertNil(PatchStatusService.fleetCompliancePct([row("Empty", onLatest: 0, total: 0)]))
    }

    /// jamf-cli can count a device twice across patch policies, so a title can report more on
    /// latest than it has devices. Each title is held to its own total, so one such title
    /// cannot lift the fleet figure, and the figure never passes 100.
    func testTitleReportingMoreOnLatestThanItsTotalIsHeldToItsTotal() throws {
        let rows = [row("Doubled", onLatest: 120, total: 100),
                    row("Half", onLatest: 50, total: 100)]
        // (min(120, 100) + 50) / (100 + 100) = 75.0; unclamped it would read 170 / 200 = 85.0.
        XCTAssertEqual(try XCTUnwrap(PatchStatusService.fleetCompliancePct(rows)), 75.0,
                       accuracy: 0.0001)

        let over = [row("Doubled", onLatest: 105, total: 100)]
        XCTAssertEqual(try XCTUnwrap(PatchStatusService.fleetCompliancePct(over)), 100.0,
                       accuracy: 0.0001)
    }

    func testNegativeOnLatestCountsAsNoneOnLatest() throws {
        let rows = [row("Bad", onLatest: -30, total: 100), row("Good", onLatest: 100, total: 100)]
        XCTAssertEqual(try XCTUnwrap(PatchStatusService.fleetCompliancePct(rows)), 50.0,
                       accuracy: 0.0001)
    }

    /// A planted snapshot with totals near Int.max used to trap the sum on every collect.
    func testRowsWithCountsPastTheLimitAreSkippedNotSummed() throws {
        let huge = [row("A", onLatest: 1, total: Int.max - 1),
                    row("B", onLatest: 1, total: Int.max - 2)]
        XCTAssertNil(PatchStatusService.fleetCompliancePct(huge))

        let mixed = threeTitles + huge + [row("C", onLatest: Int.max, total: 50),
                                          row("D", onLatest: 5, total: -3)]
        XCTAssertEqual(try XCTUnwrap(PatchStatusService.fleetCompliancePct(mixed)),
                       Self.weighted, accuracy: 0.0001)
        let counts = try XCTUnwrap(PatchStatusService.fleetComplianceCounts(mixed))
        XCTAssertEqual(counts.devices, 610)
    }

    // MARK: - The summary writer

    private func writeSummary(
        patchRows: [[String: Any]], turnedOff: Set<String>? = nil
    ) throws -> (DailySummary, URL) {
        let root = makeRoot()
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        // totalDevices > 0 or the writer emits nothing.
        try GoldenFleetWorkspace.writeJSON(
            GoldenFleetWorkspace.securitySummaryPayload(
                total: 100, filevault: 100, sip: 100, firewall: 100, gatekeeper: 100),
            to: dataDir.appendingPathComponent("security", isDirectory: true)
                .appendingPathComponent("security_\(GoldenFleetClock.stamp(anchor)).json"))
        try GoldenFleetWorkspace.writePatchStatus(dataDir: dataDir, at: anchor, rows: patchRows)

        var engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        engine.turnedOffKinds = turnedOff
        engine.emitSummaryJSON(summariesDir: summariesDir, day: anchor)
        let summary = try XCTUnwrap(SummaryJSONParser.parseDirectory(summariesDir).first)
        return (summary, summariesDir)
    }

    /// A turned-off source stops updating: its last snapshot must not read as today's figure.
    func testATurnedOffPatchSourceIsAbsentFromTheSummary() throws {
        let (summary, _) = try writeSummary(
            patchRows: threeTitleSnapshotRows, turnedOff: ["patch-status"])
        XCTAssertNil(summary.patchPct)
    }

    func testSummaryRecordsTheDeviceWeightedFigureAndItsBasis() throws {
        let (summary, dir) = try writeSummary(patchRows: threeTitleSnapshotRows)

        XCTAssertEqual(try XCTUnwrap(summary.patchPct), 78.7, accuracy: 0.001)
        XCTAssertEqual(summary.patchPctBasis, "device")
        let file = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(atPath: dir.path)
                .first { $0.hasPrefix("summary_") })
        let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
        XCTAssertTrue(text.contains("\"patchPctBasis\" : \"device\""), text)
    }

    /// A figure above 100% must never reach the permanent summary history or an alert.
    func testSummaryNeverRecordsMoreThan100Percent() throws {
        let (summary, _) = try writeSummary(patchRows: [
            GoldenFleetWorkspace.patchRow(id: "1", title: "Firefox", onLatest: 105, total: 100),
        ])

        XCTAssertEqual(try XCTUnwrap(summary.patchPct), 100.0, accuracy: 0.001)
    }

    func testSummaryWithNoTitleOnDevicesOmitsThePercentButStillNamesTheBasis() throws {
        let (summary, _) = try writeSummary(patchRows: [
            GoldenFleetWorkspace.patchRow(id: "1", title: "Empty", onLatest: 0, total: 0),
        ])

        XCTAssertNil(summary.patchPct, "no data is not 0%")
        XCTAssertEqual(summary.patchPctBasis, "device")
    }

    // MARK: - patchPctBasis in summary.json

    func testSummaryWrittenBeforeTheBasisExistedDecodesWithNone() throws {
        let json = #"""
        {"date":"2026-05-10","totalDevices":100,"patchPct":72.5,"source":"jamf-cli"}
        """#
        let summary = try JSONDecoder().decode(DailySummary.self, from: Data(json.utf8))
        XCTAssertEqual(summary.patchPct, 72.5)
        XCTAssertNil(summary.patchPctBasis)
    }

    func testBasisRoundTripsAndIsAbsentWhenNil() throws {
        func encoded(_ basis: String?) throws -> [String: Any] {
            let summary = DailySummary(
                date: "2026-05-10", totalDevices: 100, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: 80,
                patchPctBasis: basis)
            let data = try JSONEncoder().encode(summary)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        XCTAssertEqual(try encoded("device")["patchPctBasis"] as? String, "device")
        XCTAssertNil(try encoded(nil)["patchPctBasis"])
    }

    // MARK: - The workbook and the Patch screen

    func testPatchScreenFigureIsTheSameFunction() throws {
        let snapshot = PatchStatusService.Snapshot(
            titles: threeTitles, failures: [], sourceFile: nil, snapshotDate: nil)
        XCTAssertEqual(try XCTUnwrap(snapshot.fleetCompliancePct), Self.weighted, accuracy: 0.0001)

        let empty = PatchStatusService.Snapshot(
            titles: [row("Empty", onLatest: 0, total: 0)], failures: [],
            sourceFile: nil, snapshotDate: nil)
        XCTAssertNil(empty.fleetCompliancePct)
    }

    private func sheetValue(
        _ dash: CoreDashboard, sheet: String, labelPrefix: String
    ) throws -> String {
        let ws = try XCTUnwrap(dash.workbook.sheet(named: sheet), "no \(sheet) sheet")
        func text(_ value: CellValue) -> String {
            if case .string(let s) = value { return s }
            return ""
        }
        let cells = ws.dedupedCells
        let label = try XCTUnwrap(
            cells.first { $0.col == 0 && text($0.value).hasPrefix(labelPrefix) },
            "\(sheet) has no row starting \(labelPrefix)")
        let value = try XCTUnwrap(cells.first { $0.row == label.row && $0.col == 1 })
        return text(value.value)
    }

    private func dashboard(
        patchRows: [[String: Any]], config: ReportConfig = ReportConfig()
    ) throws -> CoreDashboard {
        let dataDir = makeRoot().appendingPathComponent("data", isDirectory: true)
        try GoldenFleetWorkspace.writePatchStatus(dataDir: dataDir, at: anchor, rows: patchRows)
        return CoreDashboard(config: config, dataDir: dataDir, workbook: Workbook())
    }

    func testComplianceSheetRowReadsTheDeviceWeightedFigure() throws {
        let dash = try dashboard(patchRows: threeTitleSnapshotRows)
        try dash.writeCompliancePosture()

        // 78.689 prints in the report's default format (one decimal); the old title average
        // rendered 70%.
        XCTAssertEqual(
            try sheetValue(dash, sheet: "Compliance Posture", labelPrefix: "Patch Compliance"),
            "78.7%")
    }

    func testComplianceSheetRowIsADashWhenNoTitleHasDevices() throws {
        let dash = try dashboard(patchRows: [
            GoldenFleetWorkspace.patchRow(id: "1", title: "Empty", onLatest: 0, total: 0),
        ])
        try dash.writeCompliancePosture()

        XCTAssertEqual(
            try sheetValue(dash, sheet: "Compliance Posture", labelPrefix: "Patch Compliance"),
            "\u{2014}")
    }

    /// Active devices only: the sheet scales each title by the active share, but its fleet
    /// row is the same figure as every other surface.
    private func summaryDashboard(
        patchRows: [[String: Any]], config: ReportConfig = ReportConfig()
    ) throws -> CoreDashboard {
        let dash = try dashboard(patchRows: patchRows, config: config)
        let devices: [[String: Any]] = (1...3).map {
            ["name": "Mac-\($0)", "serial": "S\($0)", "managed": true, "stale": false]
        }
        try GoldenFleetWorkspace.writeJSON(
            devices,
            to: dash.dataDir.appendingPathComponent("device-compliance", isDirectory: true)
                .appendingPathComponent("device-compliance_\(GoldenFleetClock.stamp(anchor)).json"))
        try dash.writePatchSummaryDashboard()
        return dash
    }

    func testPatchSummaryDashboardFleetRowReadsTheDeviceWeightedFigure() throws {
        let dash = try summaryDashboard(patchRows: threeTitleSnapshotRows)

        // The per-title mean the row used to show reads 70.0%.
        XCTAssertEqual(
            try sheetValue(dash, sheet: "Patch Summary Dashboard",
                           labelPrefix: "Fleet Compliance (devices on latest)"),
            "78.7%")
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Patch Summary Dashboard"))
        XCTAssertFalse(ws.dedupedCells.contains {
            if case .string(let s) = $0.value { return s.hasPrefix("Average Completion") }
            return false
        })
    }

    /// `display.percent_decimals: 0` makes the workbook's percentage text cells whole.
    func testPatchSummaryDashboardFleetRowFollowsTheWorkspacePrecision() throws {
        let config = try ConfigLoader.loadFromString("display:\n  percent_decimals: 0\n")
        let dash = try summaryDashboard(patchRows: threeTitleSnapshotRows, config: config)
        XCTAssertEqual(
            try sheetValue(dash, sheet: "Patch Summary Dashboard",
                           labelPrefix: "Fleet Compliance (devices on latest)"),
            "79%")
    }

    /// The colour band comes from the raw share, so 94.6% printed as "95%" stays yellow.
    func testColourBandIgnoresTheRounding() {
        XCTAssertEqual(CoreDashboard.colorForPct(94.6), .yellow)
        XCTAssertEqual(CoreDashboard.colorForPct(95), .green)
        XCTAssertEqual(CoreDashboard.colorForPct(.nan), .cell)
    }

    func testPatchSummaryDashboardFleetRowIsADashWhenNoTitleHasDevices() throws {
        let dash = try summaryDashboard(patchRows: [
            GoldenFleetWorkspace.patchRow(id: "1", title: "Empty", onLatest: 0, total: 0),
        ])

        XCTAssertEqual(
            try sheetValue(dash, sheet: "Patch Summary Dashboard",
                           labelPrefix: "Fleet Compliance (devices on latest)"),
            "\u{2014}")
    }

    /// A title no device reports on has no share: it is in no band, not 0% and Critical.
    func testPatchSummaryDashboardCountsATitleWithNoDevicesInNoBand() throws {
        let dash = try summaryDashboard(patchRows: threeTitleSnapshotRows + [
            GoldenFleetWorkspace.patchRow(id: "7", title: "Empty", onLatest: 0, total: 0),
        ])
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Patch Summary Dashboard"))
        let cells = ws.dedupedCells
        func count(_ label: String) throws -> String {
            let l = try XCTUnwrap(cells.first {
                if case .string(let s) = $0.value { return $0.col == 0 && s == label }
                return false
            })
            return "\(try XCTUnwrap(cells.first { $0.row == l.row && $0.col == 1 }).value)"
        }
        let before = try summaryDashboard(patchRows: threeTitleSnapshotRows)
        let beforeCells = try XCTUnwrap(before.workbook.sheet(named: "Patch Summary Dashboard"))
            .dedupedCells
        func beforeCount(_ label: String) throws -> String {
            let l = try XCTUnwrap(beforeCells.first {
                if case .string(let s) = $0.value { return $0.col == 0 && s == label }
                return false
            })
            return "\(try XCTUnwrap(beforeCells.first { $0.row == l.row && $0.col == 1 }).value)"
        }
        XCTAssertEqual(try count("High Risk (<50%)"), "int(1)")
        XCTAssertEqual(try count("High Risk (<50%)"), try beforeCount("High Risk (<50%)"))
        XCTAssertEqual(try count("Total Patch Titles"), "int(4)")
        let total = try XCTUnwrap(cells.first {
            if case .string("Total Patch Titles") = $0.value { return $0.col == 0 }
            return false
        })
        XCTAssertEqual(
            "\(try XCTUnwrap(cells.first { $0.row == total.row && $0.col == 2 }).value)",
            "string(\"3 with devices\")", "the bands below add up to the titles with devices")
    }

    /// The sheet rescales each title through Double; a total near Int.max trapped the Int
    /// conversion before such a row was skipped.
    func testPatchSummaryDashboardSkipsAPlantedSnapshotWithHugeTotals() throws {
        let dash = try summaryDashboard(patchRows: threeTitleSnapshotRows + [
            GoldenFleetWorkspace.patchRow(id: "9", title: "A", onLatest: 1, total: Int.max - 1),
            GoldenFleetWorkspace.patchRow(id: "10", title: "B", onLatest: 1, total: Int.max - 2),
        ])

        XCTAssertEqual(
            try sheetValue(dash, sheet: "Patch Summary Dashboard",
                           labelPrefix: "Fleet Compliance (devices on latest)"),
            "78.7%")
    }

    func testExecutiveSummaryRowReadsTheSameFigure() throws {
        let dash = try dashboard(patchRows: threeTitleSnapshotRows)
        try dash.writeExecutiveSummary()

        XCTAssertEqual(
            try sheetValue(dash, sheet: "Executive Summary",
                           labelPrefix: "Patch Fleet Compliance"),
            "78.7%")
    }
}
