import XCTest
@testable import JamfReports

/// A workbook chart image is dated by the data it was drawn from: the raw file read, or the
/// newest summary where no file is read.
final class ReportEngineChartDateTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chart-date-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func writeInventory(stamp: String) throws {
        let folder = dir.appendingPathComponent("inventory-summary", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = #"[{"os_version":"26.7.3","count":3},{"os_version":"15.8.3","count":1}]"#
        try Data(rows.utf8).write(
            to: folder.appendingPathComponent("inventory-summary_\(stamp).json"))
    }

    private func summary(_ date: String) -> DailySummary {
        DailySummary(date: date, totalDevices: 4, fileVaultPct: nil, compliancePct: nil,
                     staleCount: nil, osCurrentPct: 75, crowdstrikePct: nil, patchPct: nil,
                     source: "jamf-cli")
    }

    func testTheSnapshotReadReturnsTheDateOfTheFileItRead() throws {
        try writeInventory(stamp: "20260101T090000")
        try writeInventory(stamp: "20261110T090000")
        let read = try ReportEngine.loadLatestSnapshot(kind: "inventory-summary", dataDir: dir)
        XCTAssertEqual(ChartRenderer.asOfLine(read.date), "As of 2026-11-10")
        XCTAssertEqual(read.data, try ReportEngine.loadLatestSnapshotData(
            kind: "inventory-summary", dataDir: dir))
    }

    func testTheAdoptionChartIsDatedByTheInventoryFileNotTheSummary() throws {
        try writeInventory(stamp: "20261110T090000")
        let engine = ReportEngine(config: ReportConfig(), dataDir: dir)
        let os = try XCTUnwrap(engine.osAdoptionBarData(summaries: [summary("2026-12-01")]))
        let notes = try XCTUnwrap(ChartRenderer.barNotes(footnote: os.footnote, asOf: os.asOf))
        XCTAssertTrue(notes.hasPrefix("As of 2026-11-10  ·  "), notes)
    }

    func testTheAdoptionFallbackIsDatedByTheNewestSummary() throws {
        let engine = ReportEngine(config: ReportConfig(), dataDir: dir)
        let os = try XCTUnwrap(engine.osAdoptionBarData(
            summaries: [summary("2026-11-03"), summary("2026-11-12")]))
        XCTAssertEqual(
            ChartRenderer.barNotes(footnote: os.footnote, asOf: os.asOf),
            "As of 2026-11-12  ·  From the newest daily summary; no inventory summary collected.")
    }

    func testAnUnparsedSummaryDateGivesNoLine() throws {
        let engine = ReportEngine(config: ReportConfig(), dataDir: dir)
        let os = try XCTUnwrap(engine.osAdoptionBarData(summaries: [summary("not a date")]))
        XCTAssertEqual(ChartRenderer.barNotes(footnote: os.footnote, asOf: os.asOf), os.footnote)
    }
}
