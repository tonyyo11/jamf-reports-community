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

    func testFleetDriftHeaderFollowsTheRunsNow() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        for days in [-1, 0] {
            let general: [String: Any] = ["name": "Mac-1", "lastCheckIn": isoDays(days - 1),
                                          "reportDate": isoDays(days - 1)]
            let row: [String: Any] = ["id": "1", "general": general,
                                      "hardware": ["serialNumber": "SER1"],
                                      "operatingSystem": ["version": "26.0"]]
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "computers", dataDir: dataDir,
                at: now.addingTimeInterval(Double(days) * 86_400), rows: [row])
        }
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir,
            workbook: Workbook(), now: now)
        try dash.writeFleetDrift()
        let stamp = "Generated: \(ISO8601Time.string(now))"
        XCTAssertTrue(try cellStrings(dash.workbook.sheet(named: "Fleet Drift"))
            .contains { $0.contains(stamp) }, "the header carries the run's now")
    }

    // MARK: - Contact detail, Package Lifecycle, summary

    private func cellStrings(_ sheet: Worksheet?) throws -> [String] {
        try XCTUnwrap(sheet?.dedupedCells).compactMap {
            if case .string(let s) = $0.value { return s } else { return nil }
        }
    }

    private func computer(
        _ id: Int, checkIn: Int, inventory: Int, contact: Int
    ) -> [String: Any] {
        ["id": String(id),
         "general": ["name": "Mac-\(id)", "managed": true, "lastCheckIn": isoDays(checkIn),
                     "reportDate": isoDays(inventory), "lastContact": isoDays(contact),
                     "remoteManagement": ["managed": true],
                     "mdmProfileExpiration": isoDays(-5)],
         "hardware": ["serialNumber": "SER\(id)"], "operatingSystem": ["version": "26.0"]]
    }

    func testContactGapDetailFollowsTheRunsNow() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        // Contact a day old, check-in 20 days old: a gap at `now`, nothing at the wall clock.
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: now,
            rows: [computer(1, checkIn: -20, inventory: -1, contact: -1)])
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-compliance", dataDir: dataDir, at: now,
            rows: [["name": "Mac-1", "serial": "SER1", "managed": true, "stale": false,
                    "days_since_contact": "3"]])
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir,
            workbook: Workbook(), now: now)
        try dash.writeCheckinHealth()
        let strings = try cellStrings(dash.workbook.sheet(named: "Check-in Health"))
        XCTAssertTrue(strings.contains("Last Contact") && strings.contains("Mac-1"), "\(strings)")
    }

    func testPackageAgeFollowsTheRunsNow() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "packages", dataDir: dataDir, at: now,
            rows: [["name": "Pkg", "uploadDate": isoDays(-5), "size": 1_048_576]])
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dataDir,
            workbook: Workbook(), now: now)
        try dash.writePackageLifecycle()
        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Package Lifecycle")?.dedupedCells)
        XCTAssertTrue(cells.contains { if case .int(5) = $0.value { true } else { false } },
                      "age is 5 days at the run's now")
        XCTAssertTrue(try cellStrings(dash.workbook.sheet(named: "Package Lifecycle"))
            .contains("0-30 days"))
    }

    /// The stale count and the last-seen buckets take the summary's day, not the wall clock.
    func testSummaryStaleCountAndBucketsFollowTheDay() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-now-sum-\(UUID().uuidString)", isDirectory: true)
        roots.append(dataDir)
        let stampFormat = DateFormatter()
        stampFormat.locale = Locale(identifier: "en_US_POSIX")
        stampFormat.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = stampFormat.string(from: now.addingTimeInterval(-3_600))
        func put(_ kind: String, _ payload: Any) throws {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: payload)
                .write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        try put("security", [["section": "summary", "data": [
            "total_devices": 2, "filevault_encrypted": 2, "sip_enabled": 2,
            "firewall_enabled": 2, "gatekeeper_enabled": 2]]])
        func row(_ serial: String) -> [String: Any] {
            ["name": "Mac-\(serial)", "serial": serial, "managed": true, "stale": false,
             "days_since_contact": "3"]
        }
        try put("device-compliance", [row("AAA"), row("BBB")])
        var a = computer(1, checkIn: -3, inventory: -3, contact: -1)
        var b = computer(2, checkIn: -20, inventory: -50, contact: -1)
        a["hardware"] = ["serialNumber": "AAA"]
        b["hardware"] = ["serialNumber": "BBB"]
        try put("computers", [a, b])
        let summaries = dataDir.appendingPathComponent("summaries", isDirectory: true)
        let config = try ConfigLoader.loadFromString(
            "thresholds:\n  stale_basis: [check_in, inventory]\n")
        ReportEngine(config: config, dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summaries, day: now)
        let summary = try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
        XCTAssertEqual(summary.staleCount, 1, "only the 50-day inventory is stale at the day")
        XCTAssertEqual(summary.lastSeenBuckets?.computers?.sevenDaysOrMore, 1)
        XCTAssertEqual(summary.lastSeenBuckets?.computers?.underSevenDays, 1)
    }
}
