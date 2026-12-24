import Foundation
import XCTest
@testable import JamfReports

/// A dash cell in a sortable table is spoken "Not available" (or "None"), and a text cell that a
/// narrow column cuts carries its whole value on hover, both through `TableCellText`. The View
/// modifiers cannot be read back from a hosted test (see `IconAccessibilityTests`), so the
/// choice is a pure function tested below and the source is read for the calls.
final class SpokenDashCoverageTests: XCTestCase {
    /// Each file that draws a sortable table's cells, and its calls to `spokenDash` and
    /// `tableCellText`. A removed call fails here; a file with a new `sortUsing:` table is found
    /// by the scan and fails until it is listed. A new cell in a listed file is not found, so
    /// add one to its count when you add a cell that can show "—" or that a column can cut.
    private let sites: [(table: String, cells: String, calls: Int)] = [
        ("ReportsView.swift", "ReportsView.swift", 6),
        ("GroupsView.swift", "GroupsView.swift", 8),
        ("SchedulesView.swift", "SchedulesView.swift", 3),
        ("PolicyProfileView.swift", "PolicyProfileView.swift", 7),
        ("SchoolADECard.swift", "SchoolADECard.swift", 2),
        ("AuditView.swift", "AuditView.swift", 7),
        ("DuplicateSerialsTable.swift", "DuplicateSerialsTable.swift", 3),
        ("BackupsView.swift", "BackupsView.swift", 1),
        // The Devices table draws `DeviceCell`, which every device list shares.
        ("DeviceListView+Table.swift", "DeviceRow.swift", 3),
    ]

    private var views: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
    }

    private func text(_ file: String) throws -> String {
        try String(contentsOf: views.appendingPathComponent(file), encoding: .utf8)
    }

    func testEveryDashCellStillSpeaksItsMeaning() throws {
        for (_, cells, calls) in sites {
            let source = try text(cells)
            let found = source.components(separatedBy: ".spokenDash(").count - 1
                + source.components(separatedBy: ".tableCellText(").count - 1
            XCTAssertEqual(found, calls, cells)
        }
    }

    /// The list above is a hand list; this finds the table a new screen adds.
    func testEverySortableTableFileIsListed() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: views.path)
            .filter { $0.hasSuffix(".swift") }
        let sortable = try files.filter { try text($0).contains("sortUsing:") }
        XCTAssertEqual(Set(sortable), Set(sites.map(\.table)))
    }

    func testTheDashIsSpokenNotAvailableOrNoneAndOtherTextReadsAsItIs() {
        XCTAssertEqual(TableCellText.spoken("—"), "Not available")
        XCTAssertEqual(TableCellText.spoken("—", nothing: true), "None")
        XCTAssertNil(TableCellText.spoken("Apr 25, 07:00"))
        XCTAssertNil(TableCellText.spoken("None", nothing: true))
        XCTAssertNil(TableCellText.spoken(""))
    }

    func testTheTooltipIsTheWholeValueAndTheDashHasNone() {
        XCTAssertEqual(TableCellText.hover("iPad (10th ge…"), "iPad (10th ge…")
        XCTAssertEqual(
            TableCellText.hover("Dec 3", whole: "Dec 3, 2026 at 10:00"), "Dec 3, 2026 at 10:00")
        XCTAssertEqual(TableCellText.hover("—"), "")
        XCTAssertEqual(
            TableCellText.hover("—", whole: "—, —"), "", "no tooltip after the label")
    }
}
