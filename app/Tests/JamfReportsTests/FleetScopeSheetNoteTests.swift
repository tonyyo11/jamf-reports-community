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

    /// The sheets whose source the scope cannot recount (device lists and counts jamf-cli reports
    /// for the whole fleet), by the sheet and the name its note gives (Decision 4, screens review).
    private static let otherWholeFleetSheets: [(sheet: String, named: String)] = [
        ("Patch Failures", "Patch Failures"), ("Update Status", "Update Status"),
        ("Update Failures", "Update Failures"), ("Compliance Devices", "Compliance Devices"),
        ("Compliance Rules", "Compliance Rules"), ("DDM Status", "DDM Status"),
        ("Blueprint Status", "Blueprint Status"), ("DDM Device Status", "DDM Device Status"),
        ("EA Coverage", "EA Coverage"), ("Policy Health", "Policy Health"),
        ("Smart Groups", "Smart Groups"), ("Group Hygiene", "Group Hygiene: Unused Groups"),
        ("Protect Overview", "Protect Overview"), ("Protect Computers", "Protect Computers"),
    ]

    private func installOtherWholeFleetSources() throws {
        let rows: [[String: Any]] = [["name": "one", "id": 1, "device": "Fleet-Mac-01"]]
        for kind in [
            "patch-device-failures", "compliance-devices",
            "compliance-rules", "ddm-status", "blueprint-status", "ddm-device-status",
            "policy-status", "groups", "protect-overview", "protect-computers",
        ] {
            try fixture.write(kind, rows: rows)
        }
        // A list of plain rows is no update scan: that tab says it could not be read and fails.
        try fixture.write("update-device-failures", rows: [[
            "total": 1, "status_summary": [Any](), "error_devices": [Any](),
            "failed_plans": [Any](),
        ]])
        try fixture.write("update-status", rows: [["total": 0, "status_summary": []]])
    }

    func testTheOtherSheetsThatCountEveryDeviceSayTheirFiguresDo() throws {
        try installOtherWholeFleetSources()
        for (sheet, named) in Self.otherWholeFleetSheets {
            let text = try XCTUnwrap(
                try note(on: sheet, config: Self.withProtect(FleetScopeWorkspace.configText)),
                "\(sheet) has no scope note")
            XCTAssertTrue(
                text.contains("These figures count every device, unmanaged ones included: \(named)."),
                text)
        }
    }

    func testTheSwitchOffWritesNoNoteOnTheOtherWholeFleetSheets() throws {
        try installOtherWholeFleetSources()
        for (sheet, _) in Self.otherWholeFleetSheets {
            XCTAssertNil(try note(on: sheet, config: Self.withProtect("")), sheet)
        }
    }

    /// A Protect tab is written only while the environment has a Protect login.
    private static func withProtect(_ yaml: String) -> String {
        yaml + "protect:\n  enabled: true\n  profile: protectlogin\n"
    }

    /// The typed EA tabs read `ea-results`, which carries a device name only, so each counts every
    /// device; the tab for an EA nothing was collected for lists no device and stays bare.
    func testTheCustomEATabsSayTheyCountEveryDeviceAndTheWarningsTabDoesNot() throws {
        let configText = FleetScopeWorkspace.configText
            + "custom_eas:\n  - name: Lab User\n    column: JNUC-2019-LabUser\n    type: text\n"
            + "  - name: Missing\n    column: Nothing Collected\n    type: text\n"
        func tabs(_ yaml: String) throws -> Workbook {
            let workbook = Workbook()
            let sheets = try XCTUnwrap(EASheets.load(
                config: try ConfigLoader.loadFromString(yaml), workbook: workbook,
                dataDir: fixture.dataDir, now: FleetScopeWorkspace.day))
            _ = sheets.writeAll(sheets: SheetsConfig())
            return workbook
        }
        func row2(_ workbook: Workbook, _ name: String) throws -> String? {
            let sheet = try XCTUnwrap(workbook.sheet(named: name), "no tab \(name)")
            return sheet.dedupedCells.first { $0.row == 2 && $0.col == 0 }.flatMap {
                if case .string(let text) = $0.value { text } else { nil }
            }
        }
        let on = try tabs(configText)
        let text = try XCTUnwrap(try row2(on, "Lab User"))
        XCTAssertTrue(
            text.contains("These figures count every device, unmanaged ones included: Lab User."),
            text)
        XCTAssertNil(try row2(on, "EA Warnings"))
        let off = try tabs(configText.replacingOccurrences(of: "exclude_unmanaged: true",
                                                           with: "exclude_unmanaged: false"))
        XCTAssertNil(try row2(off, "Lab User"))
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
