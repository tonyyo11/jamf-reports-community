import XCTest
@testable import JamfReports

final class PolicyHealthAbsentTests: XCTestCase {
    /// A summary field jamf-cli did not print is not 0: the sheet shows a dash.
    func testPolicyHealthSummaryShowsADashForAFieldTheSnapshotLacks() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        try GoldenFleetWorkspace.writeJSON(
            [["summary": ["total_policies": 12, "enabled": 9], "config_findings": []]],
            to: dataDir.appendingPathComponent("policy-status", isDirectory: true)
                .appendingPathComponent(
                    "policy-status_\(GoldenFleetClock.stamp(GoldenFleetClock.anchorNoon())).json"))
        let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: Workbook())
        try dash.writePolicyHealth()

        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Policy Health")).dedupedCells
        func value(_ label: String) throws -> String {
            let l = try XCTUnwrap(cells.first {
                if case .string(let s) = $0.value { return $0.col == 0 && s == label }
                return false
            })
            return "\(try XCTUnwrap(cells.first { $0.row == l.row && $0.col == 1 }).value)"
        }
        XCTAssertEqual(try value("Total Policies"), "int(12)")
        XCTAssertEqual(try value("Warnings"), "string(\"\u{2014}\")")
    }
}
