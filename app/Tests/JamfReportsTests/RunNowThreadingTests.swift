import XCTest
@testable import JamfReports

/// A run has one `now`: days left, days since and expiry all follow it, not the wall clock.
/// The fixed time is in the past, so a site that asks the clock itself gives another answer.
final class RunNowThreadingTests: XCTestCase {

    private let now = ISO8601DateFormatter().date(from: "2026-03-01T12:00:00Z")!
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    private func isoDays(_ days: Int) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(days) * 86_400))
    }

    func testHtmlDaysAgoAndExceptionExpiryFollowTheRunsNow() throws {
        let config = try ConfigLoader.loadFromString("""
        exceptions:
          - id: "EX-1"
            description: "Not yet expired"
            signed_off_by: "A"
            signed_off_date: "2026-01-01"
            expires_date: "2026-03-05"
        """)
        var report = HtmlReport(config: config, dataDir: URL(fileURLWithPath: "/tmp/nonexistent"))
        report.now = now
        XCTAssertEqual(report.daysAgo(from: isoDays(-9)), 9)
        let html = report.buildExceptionList().html
        XCTAssertFalse(html.contains("Expired"), "2026-03-05 is four days after the run's now")
    }

    func testEADaysUntilFollowsTheRunsNow() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-now-\(UUID().uuidString)", isDirectory: true)
        roots.append(dataDir)
        let dir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rows: [[String: Any]] = [["definition_id": "1", "device": "Mac-1",
                                      "ea_name": "Cert", "value": isoDays(10)]]
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: dir.appendingPathComponent("ea-results_20261004T100000.json"))
        var config = ReportConfig()
        config.customEas = [CustomEAConfig(name: "Cert", column: "Cert", type: .date)]
        let workbook = Workbook()
        let sheets = try XCTUnwrap(EASheets.load(
            config: config, workbook: workbook, dataDir: dataDir, now: now))
        sheets.writeAll(sheets: SheetsConfig())
        let cells = try XCTUnwrap(workbook.sheet(named: "Cert")?.dedupedCells)
        let days = cells.first {
            if case .string("10") = $0.value { return $0.col == 3 } else { return false }
        }
        XCTAssertNotNil(days, "Days Until is 10 against the run's now: \(cells.map(\.value))")
    }

    func testManagementHealthHeaderFollowsTheRunsNow() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let general: [String: Any] = ["name": "Mac-1", "managed": true,
                                      "lastCheckIn": isoDays(-1), "reportDate": isoDays(-1),
                                      "remoteManagement": ["managed": true]]
        let row: [String: Any] = ["id": "1", "general": general,
                                  "hardware": ["serialNumber": "SER1"],
                                  "operatingSystem": ["version": "26.0"],
                                  "security": ["recoveryLockEnabled": true]]
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: now, rows: [row])
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir,
            workbook: Workbook(), now: now)
        try dash.writeManagementHealth()
        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Management Health")?.dedupedCells)
        let stamp = "Generated: \(ISO8601Time.string(now))"
        XCTAssertTrue(cells.contains {
            if case .string(let s) = $0.value { return s.contains(stamp) } else { return false }
        }, "the header carries the run's now")
    }
}
