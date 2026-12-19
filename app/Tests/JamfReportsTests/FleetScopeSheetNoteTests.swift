import Foundation
import XCTest
@testable import JamfReports

/// The workbook sheets whose figures count every device say so (unmanaged-exclusion design,
/// Decision 4), over the fleet-scope fixture with the switch on: Fleet Overview, Patch
/// Compliance, Inventory Summary and Hardware Models are whole fleet; OS Currency counts its
/// mobile rows under the scope and its macOS row over every Mac, so its note names both.
final class FleetScopeSheetNoteTests: XCTestCase {

    private var fixture: FleetScopeWorkspace!
    private let profile = "fleetscopesheets"

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: profile, test: self)
        try fixture.install()
        try fixture.write("inventory-summary", rows: [
            ["model": "MacBook Pro", "os_version": "15.2", "count": 20],
            ["model": "Mac mini", "os_version": "15.1", "count": 10],
        ])
        try fixture.write("patch-status", rows: [
            ["title": "Google Chrome", "id": "1", "on_latest": 20, "on_other": 10, "total": 30,
             "latest": "130.0", "compliance_pct": "66.7%"],
        ])
    }

    /// The text of the sheet's row-2 note, the yellow line under the subtitle.
    private func note(on name: String, config yaml: String? = nil) throws -> String? {
        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml ?? FleetScopeWorkspace.configText),
            dataDir: fixture.dataDir, workbook: workbook, now: FleetScopeWorkspace.day)
        let write = try XCTUnwrap(dash.sheetPlan.first { $0.name == name }, name).write
        try write()
        let sheet = try XCTUnwrap(workbook.sheet(named: name), "\(name) was written")
        return sheet.dedupedCells.first { $0.row == 2 && $0.col == 0 }.flatMap {
            if case .string(let text) = $0.value { text } else { nil }
        }
    }

    func testTheWholeFleetSheetsSayTheirFiguresCountEveryDevice() throws {
        for name in ["Fleet Overview", "Patch Compliance", "Inventory Summary", "Hardware Models"] {
            let text = try XCTUnwrap(try note(on: name), "\(name) has no scope note")
            XCTAssertTrue(
                text.contains("These figures count every device, unmanaged ones included"), text)
            XCTAssertFalse(text.contains("left out of these figures"), "\(name) leaves nothing out")
        }
    }

    func testOSCurrencyNamesTheMobileCountItLeavesOutAndTheMacRowItDoesNot() throws {
        let text = try XCTUnwrap(try note(on: "OS Currency"), "OS Currency has no scope note")
        XCTAssertTrue(text.contains("2 unmanaged mobile devices are left out of these figures."), text)
        XCTAssertTrue(
            text.contains("The exception is the macOS row, which counts every Mac, unmanaged ones included."),
            text)
        XCTAssertFalse(text.contains("These figures count every device"),
                       "one sheet, one 'these figures': the second sentence names the exception: \(text)")
        XCTAssertFalse(text.contains("unmanaged Macs are left out"), "the Mac row leaves none out")
    }

    func testTheSwitchOffWritesNoNoteOnTheseSheets() throws {
        for name in [
            "Fleet Overview", "Patch Compliance", "Inventory Summary", "Hardware Models",
            "OS Currency",
        ] {
            XCTAssertNil(try note(on: name, config: ""), name)
        }
    }
}
