import Foundation
import XCTest
@testable import JamfReports

/// Where the report and its neighbours say what the scope left out (spec Design 7), over the
/// fleet-scope fixture (30 Macs: 4 unmanaged, 2 with no managed state; 10 mobile devices, 2
/// unmanaged): the workbook, the log line, the alert, the model's prompt. The note is one string
/// built once, so each surface is compared to the summary's own marker.
final class FleetScopeDisclosureTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!

    private static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    private let on = "devices:\n  exclude_unmanaged: true\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ScopeNote-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let object = try JSONSerialization.jsonObject(
                with: Data(contentsOf: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json")))
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
            try JSONSerialization.data(withJSONObject: object)
                .write(to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func summary(config yaml: String) throws -> DailySummary {
        let summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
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

    private func written(config yaml: String) throws -> (CoreDashboard, Workbook) {
        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir, workbook: workbook,
            now: Self.day)
        for (_, write) in dash.sheetPlan { try? write() }
        return (dash, workbook)
    }

    private func texts(_ name: String, in book: Workbook) -> [String] {
        (book.sheet(named: name)?.dedupedCells ?? []).compactMap {
            if case .string(let text) = $0.value { text } else { nil }
        }
    }

    // MARK: Workbook

    func testTheWorkbookSaysWhatTheSummaryRecords() throws {
        let kept = try summary(config: on)
        let marker = try XCTUnwrap(kept.fleetScope)
        let (dash, book) = try written(config: on)
        let macLines = try XCTUnwrap(dash.scopeNote).sentences.prefix {
            $0.contains("Mac")
        }
        XCTAssertEqual(
            Array(macLines),
            try XCTUnwrap(FleetScopeNote(recorded: marker, hasMobile: true)).sentences
                .prefix { $0.contains("Mac") }.map { $0 })
        let text = try XCTUnwrap(dash.scopeNoteText)
        XCTAssertTrue(text.contains("\(try XCTUnwrap(marker.macsLeftOut)) unmanaged Macs are left out"))
        XCTAssertTrue(text.contains("2 unmanaged mobile devices are left out"))
        for sheet in ["Executive Summary", "Cover"] {
            XCTAssertTrue(texts(sheet, in: book).contains(text), "\(sheet) carries the note")
        }
        XCTAssertTrue(texts("Security Posture", in: book).contains(text), "under the title")
    }

    func testOnlyTheSheetsThatFollowTheScopeCarryTheNote() throws {
        let (dash, book) = try written(config: on)
        let text = try XCTUnwrap(dash.scopeNoteText)
        let carrying = Set(book.worksheets.filter { texts($0.name, in: book).contains(text) }.map(\.name))
        let allowed: Set<String> = [
            "Executive Summary", "Cover", "Security Posture", "Device Compliance",
            "Mobile Fleet Summary", "Mobile Inventory", "Check-in Health", "Active Devices",
            "Device Security State", "Mobile Supervision Status", "Compliance Posture",
        ]
        XCTAssertFalse(carrying.isEmpty)
        XCTAssertTrue(carrying.isSubset(of: allowed), "\(carrying.subtracting(allowed))")
    }

    func testTheSwitchOffWritesNoNoteAnywhere() throws {
        let (dash, book) = try written(config: "")
        XCTAssertNil(dash.scopeNote)
        XCTAssertNil(dash.scopeNoteText)
        for sheet in book.worksheets {
            XCTAssertFalse(
                texts(sheet.name, in: book).contains { $0.contains("left out of these figures") },
                sheet.name)
            XCTAssertFalse(texts(sheet.name, in: book).contains("Unmanaged Devices"), sheet.name)
        }
    }
}
