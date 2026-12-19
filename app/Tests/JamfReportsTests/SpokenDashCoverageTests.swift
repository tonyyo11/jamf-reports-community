import Foundation
import XCTest

/// A dash cell in a sortable table is spoken "Not available" (or "None") through
/// `View.spokenDash`, which a hosted test cannot read back (see `IconAccessibilityTests`), so this
/// reads the source: each table file keeps the calls it had when the helper went in. A call that
/// is removed fails here; a new dash cell is not found, so add one to the count when you add
/// a cell that can show "—".
final class SpokenDashCoverageTests: XCTestCase {
    private let sites: [(file: String, calls: Int)] = [
        ("ReportsView.swift", 4), ("GroupsView.swift", 4), ("SchedulesView.swift", 3),
        ("PolicyProfileView.swift", 3), ("SchoolADECard.swift", 1), ("AuditView.swift", 2),
        ("DuplicateSerialsTable.swift", 1),
    ]

    func testEveryDashCellStillSpeaksItsMeaning() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        for (file, calls) in sites {
            let text = try String(
                contentsOf: views.appendingPathComponent(file), encoding: .utf8)
            XCTAssertEqual(text.components(separatedBy: ".spokenDash(").count - 1, calls, file)
        }
    }
}
