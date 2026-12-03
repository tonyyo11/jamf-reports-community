import XCTest
@testable import JamfReports

/// A figure Jamf did not send is a dash in the workbook, never 0 (L71).
final class WorkbookAbsentCountTests: XCTestCase {
    private func dashboard(kind: String, rows: [[String: Any]]) throws -> (CoreDashboard, URL) {
        let root = GoldenFleetWorkspace.freshRoot()
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        try GoldenFleetWorkspace.writeJSON(
            rows,
            to: dataDir.appendingPathComponent(kind, isDirectory: true).appendingPathComponent(
                "\(kind)_\(GoldenFleetClock.stamp(GoldenFleetClock.anchorNoon())).json"))
        return (CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: Workbook()), root)
    }

    private func texts(_ dash: CoreDashboard, _ sheet: String) throws -> [String] {
        try XCTUnwrap(dash.workbook.sheet(named: sheet)).dedupedCells.map { "\($0.value)" }
    }

    func testPatchFailureWithNoAttemptShowsADash() throws {
        let (dash, root) = try dashboard(kind: "patch-device-failures", rows: [
            ["policy": "Firefox 130.0", "device": "MacBook-001", "serial": "ABC123"]])
        defer { try? FileManager.default.removeItem(at: root) }
        try dash.writePatchFailures()
        let cells = try texts(dash, "Patch Failures")
        XCTAssertFalse(cells.contains("int(0)"), "\(cells)")
        XCTAssertTrue(cells.contains("string(\"\u{2014}\")"))
    }

    func testGroupWithNoMemberCountIsNotUnusedAndSmartGroupShowsADash() throws {
        let (dash, root) = try dashboard(kind: "groups", rows: [
            ["groupName": "No count", "groupType": "computer", "groupJamfProId": "1", "smart": true],
            ["groupName": "Empty", "groupType": "computer", "groupJamfProId": "2",
             "membershipCount": 0, "smart": false]])
        defer { try? FileManager.default.removeItem(at: root) }
        try dash.writeGroupHygiene()
        let hygiene = try texts(dash, "Group Hygiene")
        XCTAssertTrue(hygiene.contains("string(\"Empty\")"))
        XCTAssertFalse(hygiene.contains("string(\"No count\")"), "\(hygiene)")
        try dash.writeSmartGroups()
        let smart = try texts(dash, "Smart Groups")
        XCTAssertFalse(smart.contains("string(\"Zero members\")"), "\(smart)")
        XCTAssertTrue(smart.contains("string(\"\u{2014}\")"))
    }

    func testDDMRowWithNoCountsShowsDashes() throws {
        let (dash, root) = try dashboard(kind: "ddm-status", rows: [["source": "Disk", "type": "x"]])
        defer { try? FileManager.default.removeItem(at: root) }
        try dash.writeDDMStatus()
        let cells = try texts(dash, "DDM Status")
        XCTAssertFalse(cells.contains("int(0)"), "\(cells)")
    }
}
