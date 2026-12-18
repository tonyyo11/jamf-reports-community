import Foundation
import XCTest
@testable import JamfReports

/// With `devices.exclude_unmanaged` absent the summary the engine writes over the fleet-scope
/// fixture (4 unmanaged Macs, 2 with no managed state, 2 unmanaged mobile devices) is the one the
/// golden holds, and it has no `fleetScope` key. The golden was recorded from the engine before
/// the scope reached it (commit 7835ece2 plus the config and seam files, which no output reads);
/// regenerate it only on purpose, with `JRC_WRITE_GOLDEN=1`.
final class FleetScopeDefaultOffTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!
    private var summariesDir: URL!

    private static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ScopeOff-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json"),
                to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func writtenSummary(config: ReportConfig = ReportConfig()) throws -> [String: Any] {
        let engine = ReportEngine(config: config, dataDir: dataDir)
        let outcome = engine.emitSummaryJSON(
            summariesDir: summariesDir, liveKinds: ["computers", "security", "mobile-devices-list"],
            day: Self.day)
        XCTAssertEqual(outcome, .wrote)
        let file = summariesDir.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        return try XCTUnwrap(object as? [String: Any])
    }

    private var goldenURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fleet-scope/summary-default-off.golden.json")
    }

    /// `staleSource` stamps the snapshot in the machine's time zone, so it differs by Mac.
    private func normalized(_ summary: [String: Any]) throws -> Data {
        var kept = summary
        kept["staleSource"] = nil
        return try JSONSerialization.data(
            withJSONObject: kept, options: [.sortedKeys, .prettyPrinted])
    }

    func testTheSummaryWithTheKeyAbsentIsTheGolden() throws {
        let summary = try writtenSummary()
        XCTAssertNil(summary["fleetScope"])
        let data = try normalized(summary)
        if ProcessInfo.processInfo.environment["JRC_WRITE_GOLDEN"] == "1" {
            try data.write(to: goldenURL)
            return
        }
        let golden = try Data(contentsOf: TestFixtures.dir(
            "fleet-scope/summary-default-off.golden.json"))
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       String(decoding: golden, as: UTF8.self))
    }

    func testAnExplicitFalseIsTheSameAsAbsent() throws {
        let absent = try normalized(try writtenSummary())
        try FileManager.default.removeItem(at: summariesDir)
        let off = try normalized(try writtenSummary(
            config: try ConfigLoader.loadFromString("devices:\n  exclude_unmanaged: false\n")))
        XCTAssertEqual(String(decoding: off, as: UTF8.self),
                       String(decoding: absent, as: UTF8.self))
    }

    // MARK: Workbook

    /// Every tab the plan writes over the fixture, as the CSV folder would hold it. A tab with no
    /// source skips, as in a run. Run times are blanked (they follow the machine's zone), and so
    /// is the Cover's title line, which holds the product's name.
    private func workbookText(config: ReportConfig = ReportConfig()) throws -> String {
        let workbook = Workbook()
        let dashboard = CoreDashboard(
            config: config, dataDir: dataDir, workbook: workbook, now: Self.day)
        for (_, write) in dashboard.sheetPlan { try? write() }
        let stamp = try NSRegularExpression(pattern: "\\d{4}-\\d\\d-\\d\\dT[0-9:]+Z")
        return workbook.worksheets.compactMap { sheet in
            sheet.csvText().map { text in
                var body = text
                if sheet.name == "Cover" { body = "<title>\n" + text.drop { $0 != "\n" }.dropFirst() }
                let range = NSRange(body.startIndex..., in: body)
                return "== \(sheet.name)\n"
                    + stamp.stringByReplacingMatches(in: body, range: range, withTemplate: "<run>")
            }
        }.joined()
    }

    private var workbookGoldenURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fleet-scope/workbook-default-off.golden.txt")
    }

    func testTheWorkbookWithTheKeyAbsentIsTheGolden() throws {
        let text = try workbookText()
        if ProcessInfo.processInfo.environment["JRC_WRITE_GOLDEN"] == "1" {
            try Data(text.utf8).write(to: workbookGoldenURL)
            return
        }
        let golden = try String(contentsOf: workbookGoldenURL, encoding: .utf8)
        XCTAssertEqual(text, golden)
    }

    func testAnExplicitFalseWritesTheSameWorkbook() throws {
        let absent = try workbookText()
        let off = try workbookText(
            config: try ConfigLoader.loadFromString("devices:\n  exclude_unmanaged: false\n"))
        XCTAssertEqual(off, absent)
    }
}
