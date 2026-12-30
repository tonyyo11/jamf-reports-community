import Foundation
import XCTest
@testable import JamfReports

/// With `devices.exclude_unmanaged` absent a Jamf School workspace's summary and workbook are
/// the ones the goldens hold, recorded from the engine before the scope reached School (the
/// commit after 7581e201); regenerate them only on purpose, with `JRC_WRITE_GOLDEN=1`. The
/// summary has no `fleetScope` key.
@MainActor
final class FleetScopeSchoolDefaultOffTests: XCTestCase {
    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) var dataDir: URL!
    private nonisolated(unsafe) var summariesDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-SchoolOff-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("data", isDirectory: true)
        summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        // After the 09:00 check-ins, so no zone's clock change moves an age across a whole day.
        try SchoolScopeFleet.write(into: dataDir, stamp: "20261217T120000")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fleet-scope/\(name)")
    }

    private var recording: Bool { ProcessInfo.processInfo.environment["JRC_WRITE_GOLDEN"] == "1" }

    private func writtenSummary() throws -> [String: Any] {
        XCTAssertEqual(
            ReportEngine.writeSchoolSummary(
                dataDir: dataDir, summariesDir: summariesDir,
                landedKinds: [SchoolFleetService.devicesKind], staleDays: 30,
                day: SchoolScopeFleet.day, onLine: { _ in }),
            .wrote)
        let file = summariesDir.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: SchoolScopeFleet.day)).json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        return try XCTUnwrap(object as? [String: Any])
    }

    /// `collectedByHost` names the Mac the test runs on.
    private func normalized(_ summary: [String: Any]) throws -> String {
        var kept = summary
        kept["collectedByHost"] = nil
        let data = try JSONSerialization.data(
            withJSONObject: kept, options: [.sortedKeys, .prettyPrinted])
        return String(decoding: data, as: UTF8.self)
    }

    func testTheSchoolSummaryWithTheKeyAbsentIsTheGolden() throws {
        let summary = try writtenSummary()
        XCTAssertNil(summary["fleetScope"])
        let text = try normalized(summary)
        if recording {
            try Data(text.utf8).write(to: fixtureURL("school-summary-default-off.golden.json"))
            return
        }
        XCTAssertEqual(
            text, try String(
                contentsOf: fixtureURL("school-summary-default-off.golden.json"), encoding: .utf8))
    }

    /// The device and user tabs as the CSV folder would hold them; run times are blanked.
    private func workbookText(config: ReportConfig = ReportConfig()) throws -> String {
        let workbook = Workbook()
        let dashboard = SchoolDashboard(
            config: config, dataDir: dataDir, workbook: workbook, now: SchoolScopeFleet.day)
        for (_, write) in dashboard.sheetPlan { try? write() }
        let stamp = try NSRegularExpression(pattern: "\\d{4}-\\d\\d-\\d\\dT[0-9:]+Z")
        return workbook.worksheets.compactMap { sheet in
            sheet.csvText().map { text in
                let range = NSRange(text.startIndex..., in: text)
                return "== \(sheet.name)\n"
                    + stamp.stringByReplacingMatches(in: text, range: range, withTemplate: "<run>")
            }
        }.joined()
    }

    func testTheSchoolWorkbookWithTheKeyAbsentIsTheGolden() throws {
        let text = try workbookText()
        if recording {
            try Data(text.utf8).write(to: fixtureURL("school-workbook-default-off.golden.txt"))
            return
        }
        XCTAssertEqual(
            text, try String(
                contentsOf: fixtureURL("school-workbook-default-off.golden.txt"), encoding: .utf8))
    }

    func testAnExplicitFalseWritesTheSameSchoolWorkbook() throws {
        let absent = try workbookText()
        XCTAssertEqual(
            try workbookText(
                config: try ConfigLoader.loadFromString("devices:\n  exclude_unmanaged: false\n")),
            absent)
    }
}
