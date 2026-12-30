import Foundation
import XCTest
@testable import JamfReports

// MARK: - CoreDashboardTests
// Tests for CoreDashboard write* methods added in the Swift parity pass.
// Each test instantiates a CoreDashboard against a temp dataDir seeded with
// fixture JSON and verifies the sheet is written without throwing.

final class CoreDashboardTests: XCTestCase {

    // MARK: - Helpers

    /// Tracks helper-created temp dirs for sweep in `tearDown`. Direct-callsite
    /// temp dirs (those built inline in test bodies) still use local `defer`
    /// cleanup.
    private var createdTempDirs: [URL] = []

    override func tearDown() {
        for url in createdTempDirs {
            try? FileManager.default.removeItem(at: url)
        }
        createdTempDirs = []
        super.tearDown()
    }

    private var fixturesDir: URL { TestFixtures.root }

    /// Copy a fixture directory into a temp dataDir and return the temp URL.
    /// Tracked for cleanup in `tearDown`.
    private func tempDataDir(copying names: [String]) throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        createdTempDirs.append(tmp)
        let src = fixturesDir.appendingPathComponent("jamf-cli-data")
        for name in names {
            let from = src.appendingPathComponent(name, isDirectory: true)
            let to = tmp.appendingPathComponent(name, isDirectory: true)
            try? TestFixtures.copyDir(from, to: to)
        }
        return tmp
    }

    /// Copy fixture dirs but rename them to match the writer's expected subdir name.
    /// Used when the fixture corpus name differs from the jamf-cli command name —
    /// e.g. `compliance-devices-nist-800-53r5-moderate` → `compliance-devices`.
    /// Tracked for cleanup in `tearDown`.
    private func tempDataDir(copyingRenamed map: [(src: String, dst: String)]) throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        createdTempDirs.append(tmp)
        let src = fixturesDir.appendingPathComponent("jamf-cli-data")
        for pair in map {
            let from = src.appendingPathComponent(pair.src, isDirectory: true)
            let to = tmp.appendingPathComponent(pair.dst, isDirectory: true)
            try? TestFixtures.copyDir(from, to: to)
        }
        return tmp
    }

    /// Seed a single fixture file into a fresh temp dataDir under the writer's
    /// expected subdir name. Use this when a fixture corpus directory contains
    /// both `*_empty.json` and `*_happy.json` so the test deterministically
    /// pins to the happy-path file rather than relying on alphabetical /
    /// mtime ordering of `loadLatestJSON`. `subdir` is the writer-expected
    /// jamf-cli command name; `fixtureRelPath` is path relative to
    /// `tests/fixtures/jamf-cli-data/`. Tracked for cleanup in `tearDown`.
    private func tempDataDir(seeding subdir: String,
                             fromFixture fixtureRelPath: String) throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        createdTempDirs.append(tmp)
        let src = fixturesDir.appendingPathComponent("jamf-cli-data/\(fixtureRelPath)")
        // Only create the writer-expected subdir when the source fixture is
        // actually present. Creating it unconditionally leaves an EMPTY subdir,
        // which makes the body-level `fileExists(subdir)` XCTSkip guards pass —
        // the test then runs against no data and the writer throws
        // `noCachedData`. That surfaced as 21 failures under `.claude/worktrees/`
        // checkouts whose corpus lacked the fixture (Epic #102).
        guard FileManager.default.fileExists(atPath: src.path) else {
            return tmp
        }
        let subdirURL = tmp.appendingPathComponent(subdir, isDirectory: true)
        try FileManager.default.createDirectory(at: subdirURL, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            src,
            to: subdirURL.appendingPathComponent(src.lastPathComponent)
        )
        return tmp
    }

    private func makeDashboard(dataDir: URL) -> CoreDashboard {
        CoreDashboard(
            config: ReportConfig(),
            dataDir: dataDir,
            workbook: Workbook()
        )
    }

    // MARK: - Inventory Summary (three-column shape)

    func testWriteInventorySummaryThreeColumns() throws {
        let dataDir = try tempDataDir(copying: ["inventory-summary"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("inventory-summary").path
        ) else { throw XCTSkip("inventory-summary fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeInventorySummary())
    }

    // MARK: - Hardware Models

    func testWriteHardwareModels() throws {
        let dataDir = try tempDataDir(copying: ["inventory-summary"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("inventory-summary").path
        ) else { throw XCTSkip("inventory-summary fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeHardwareModels())
    }

    func testWriteHardwareModelsThrowsWhenEmpty() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dash = makeDashboard(dataDir: tmp)
        XCTAssertThrowsError(try dash.writeHardwareModels()) { error in
            guard case CoreDashboardError.noCachedData = error else {
                XCTFail("Expected CoreDashboardError.noCachedData, got \(error)")
                return
            }
        }
    }

    /// A corrupt count must not trap the Hardware Models sheet, alone or added to another, and
    /// reads as not reported there, not as 0.
    func testWriteHardwareModelsSurvivesOutOfRangeCount() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        createdTempDirs.append(tmp)
        let kindDir = tmp.appendingPathComponent("inventory-summary")
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let json = """
        [{"model": "MacBookPro18,3", "os_version": "15.1", "count": 5},
         {"model": "Corrupt", "os_version": "15.1", "count": 1e300},
         {"model": "Too many", "os_version": "15.1", "count": 9223372036854775807},
         {"model": "Too many", "os_version": "15.2", "count": 1}]
        """
        try json.write(
            to: kindDir.appendingPathComponent("inventory-summary.json"),
            atomically: true, encoding: .utf8
        )

        let dash = makeDashboard(dataDir: tmp)
        try dash.writeHardwareModels()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Hardware Models"))
        let counts = ws.dedupedCells.compactMap { cell -> Int? in
            guard cell.col == 1, case .int(let n) = cell.value else { return nil }
            return n
        }
        XCTAssertEqual(counts, [5])
        let dashes = ws.dedupedCells.filter { cell in
            if cell.col == 1, case .string("\u{2014}") = cell.value { true } else { false }
        }
        XCTAssertEqual(dashes.count, 2)
    }

    /// The sheet holds the 20 most common models. One whose count does not read may be among
    /// them, so it stands first and is never cut without a word.
    func testAHardwareModelWithNoReadableCountIsNotCutFromTheSheet() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        createdTempDirs.append(tmp)
        let kindDir = tmp.appendingPathComponent("inventory-summary")
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let rows: [[String: Any]] = (1...25).map { ["model": "Model \($0)", "count": $0] }
            + [["model": "Unread", "count": 40], ["model": "Unread", "count": "many"]]
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: kindDir.appendingPathComponent("inventory-summary.json"))

        let dash = makeDashboard(dataDir: tmp)
        try dash.writeHardwareModels()
        let cells = try XCTUnwrap(dash.workbook.sheet(named: "Hardware Models")).dedupedCells
        let models = cells.compactMap { cell -> (row: Int, name: String)? in
            guard cell.col == 0, case .string(let name) = cell.value,
                  name.hasPrefix("Model ") || name == "Unread" else { return nil }
            return (cell.row, name)
        }.sorted { $0.row < $1.row }
        XCTAssertEqual(models.count, 20)
        XCTAssertEqual(models.prefix(3).map(\.name), ["Unread", "Model 25", "Model 24"])
        XCTAssertTrue(cells.contains { cell in
            if cell.row == models.first?.row, cell.col == 1,
               case .string("\u{2014}") = cell.value { true } else { false }
        })
    }

    // MARK: - Mobile Inventory

    func testWriteMobileInventory() throws {
        let dataDir = try tempDataDir(copying: ["mobile-device-inventory-details"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("mobile-device-inventory-details").path
        ) else { throw XCTSkip("mobile-device-inventory-details fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeMobileInventory())
    }

    /// Shared iPad comes from GENERAL's `sharedIpad`, the key the collected
    /// inventory carries; a device without it is blank, not "No".
    func testMobileInventorySharedIPadReadsSharedIpad() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        createdTempDirs.append(tmp)
        let kindDir = tmp.appendingPathComponent("mobile-device-inventory-details")
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let json = """
        [
          {"mobileDeviceId": "1", "general": {"displayName": "A-Shared", "sharedIpad": true}},
          {"mobileDeviceId": "2", "general": {"displayName": "B-Single", "sharedIpad": false}},
          {"mobileDeviceId": "3", "general": {"displayName": "C-Unknown"}}
        ]
        """
        try json.write(
            to: kindDir.appendingPathComponent("mobile-device-inventory-details.json"),
            atomically: true, encoding: .utf8
        )

        let dash = makeDashboard(dataDir: tmp)
        try dash.writeMobileInventory()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Mobile Inventory"))

        // Both the summary label and the column header read "Shared iPad"; the
        // summary's sits in column 0, the header row starts with "Jamf Pro ID".
        let labelRows = ws.dedupedCells.filter { cell in
            guard cell.col == 0, case .string(let text) = cell.value else { return false }
            return text == "Shared iPad" || text == "Jamf Pro ID"
        }
        let summaryRow = try XCTUnwrap(labelRows.first { cell in
            if case .string("Shared iPad") = cell.value { return true }
            return false
        }?.row)
        XCTAssertEqual(rowText(ws, row: summaryRow, columns: 2), ["Shared iPad", "1"])

        let headerRow = try XCTUnwrap(labelRows.first { cell in
            if case .string("Jamf Pro ID") = cell.value { return true }
            return false
        }?.row)
        let headers = rowText(ws, row: headerRow, columns: 20)
        let column = try XCTUnwrap(headers.firstIndex(of: "Shared iPad"))
        // Rows sort by family ("Unknown" for all three), then by name.
        let values = (1...3).map { rowText(ws, row: headerRow + $0, columns: 20)[column] }
        XCTAssertEqual(values, ["Yes", "No", ""])
    }

    // MARK: - Mobile Fleet Summary

    func testWriteMobileFleetSummary() throws {
        let dataDir = try tempDataDir(copying: [
            "mobile-device-inventory-details", "classic-ios-profiles",
        ])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("mobile-device-inventory-details").path
        ) else { throw XCTSkip("mobile-device-inventory-details fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeMobileFleetSummary())
    }

    func testWriteMobileFleetSummaryThrowsWhenNoData() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dash = makeDashboard(dataDir: tmp)
        XCTAssertThrowsError(try dash.writeMobileFleetSummary())
    }

    // MARK: - Mobile Config Profiles

    func testWriteMobileConfigProfiles() throws {
        let dataDir = try tempDataDir(copying: ["classic-ios-profiles"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("classic-ios-profiles").path
        ) else { throw XCTSkip("classic-ios-profiles fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeMobileConfigProfiles())
    }

    // MARK: - Group Hygiene

    func testWriteGroupHygiene() throws {
        let dataDir = try tempDataDir(copying: ["groups"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("groups").path
        ) else { throw XCTSkip("groups fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeGroupHygiene())
    }

    // MARK: - Server and Admin Health

    func testServerAdminHealthWritesTheCredentialRow() throws {
        let dataDir = try tempDataDir(copying: [])
        let caDir = dataDir.appendingPathComponent("certificate-authority", isDirectory: true)
        try FileManager.default.createDirectory(at: caDir, withIntermediateDirectories: true)
        let expiry = Int(Date().timeIntervalSince1970) + 40 * 86_400
        try #"{"notAfter":\#(expiry)}"#.write(
            to: caDir.appendingPathComponent("certificate-authority_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
        try dash.writeServerAdminHealth()
        XCTAssertNotNil(workbook.sheet(named: "Server and Admin Health"))
    }

    func testServerAdminHealthWritesTheSSOCertificateRow() throws {
        let dataDir = try tempDataDir(copying: [])
        for (kind, json) in [
            ("sso-certificate", #"{"expiration":\#(Int(Date().timeIntervalSince1970) + 40 * 86_400)}"#),
            ("certificate-authority",
             #"{"notAfter":\#(Int(Date().timeIntervalSince1970) + 400 * 86_400)}"#),
        ] {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try json.write(to: dir.appendingPathComponent("\(kind)_20260921T120000.json"),
                           atomically: true, encoding: .utf8)
        }
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeServerAdminHealth()
        let csv = try XCTUnwrap(try XCTUnwrap(workbook.sheet(named: "Server and Admin Health"))
            .csvText(percentFormat: .standard))
        let ca = try XCTUnwrap(csv.range(of: "Built-in CA"))
        let sso = try XCTUnwrap(csv.range(of: "SSO signing certificate"))
        XCTAssertLessThan(ca.lowerBound, sso.lowerBound)
        XCTAssertTrue(csv.contains("SSO signing certificate,"), csv)
        XCTAssertTrue(csv.contains("Expiring"), csv)
    }

    func testServerAdminHealthWritesTheNotificationsSectionByType() throws {
        let dataDir = try tempDataDir(copying: [])
        let dir = dataDir.appendingPathComponent("jamf-pro-notifications", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"[{"type":"B"},{"type":"A"},{"type":"A"}]"#.write(
            to: dir.appendingPathComponent("jamf-pro-notifications_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeServerAdminHealth()
        let sheet = try XCTUnwrap(workbook.sheet(named: "Server and Admin Health"))
        let csv = try XCTUnwrap(sheet.csvText(percentFormat: .standard))
        XCTAssertTrue(csv.contains("Notifications"), csv)
        XCTAssertTrue(csv.contains("A,2"), csv)
        XCTAssertTrue(csv.contains("B,1"), csv)
    }

    private func vppSnapshot(_ json: String) throws -> URL {
        let dataDir = try tempDataDir(copying: [])
        let dir = dataDir.appendingPathComponent(ReportEngine.volumePurchasingKind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try json.write(
            to: dir.appendingPathComponent("volume-purchasing-locations_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        return dataDir
    }

    func testServerAdminHealthWritesTheVolumePurchasingSectionAfterNotifications() throws {
        let expiry = ISO8601Time.string(Date().addingTimeInterval(400 * 86_400))
        let dataDir = try vppSnapshot("""
            [{"id":"1","locationName":"Main","tokenExpiration":"\(expiry)",\
            "totalPurchasedLicenses":100,"totalUsedLicenses":80},{"id":"2"}]
            """)
        let notes = dataDir.appendingPathComponent("jamf-pro-notifications", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try #"[{"type":"A"}]"#.write(
            to: notes.appendingPathComponent("jamf-pro-notifications_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeServerAdminHealth()
        let csv = try XCTUnwrap(try XCTUnwrap(workbook.sheet(named: "Server and Admin Health"))
            .csvText(percentFormat: .standard))
        let notifications = try XCTUnwrap(csv.range(of: "Notifications"))
        let section = try XCTUnwrap(csv.range(of: "Volume purchasing licences"))
        XCTAssertLessThan(notifications.lowerBound, section.lowerBound, "the spec's order")
        XCTAssertTrue(csv.contains(
            "Location,Token expires,Days left,State,Licences used,Licences purchased"), csv)
        XCTAssertTrue(csv.contains(",80,100"), csv)
        XCTAssertTrue(csv.contains("Unknown location"), "a location with no name: \(csv)")
        XCTAssertFalse(csv.contains("Volume purchasing token:"),
                       "the tokens sit in their own section, not under Credentials: \(csv)")
    }

    func testServerAdminHealthWritesADESyncsBetweenCredentialsAndNotifications() throws {
        let dataDir = try tempDataDir(copying: [])
        for (kind, json) in [
            ("device-enrollment-syncs",
             #"[{"instanceId":"1","syncState":"FAILED","timestamp":"2027-03-14T09:30:00Z"}]"#),
            ("jamf-pro-notifications", #"[{"type":"A"}]"#),
            ("certificate-authority",
             #"{"notAfter":\#(Int(Date().timeIntervalSince1970) + 400 * 86_400)}"#),
        ] {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try json.write(to: dir.appendingPathComponent("\(kind)_20260921T120000.json"),
                           atomically: true, encoding: .utf8)
        }
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeServerAdminHealth()
        let csv = try XCTUnwrap(try XCTUnwrap(workbook.sheet(named: "Server and Admin Health"))
            .csvText(percentFormat: .standard))
        let credentials = try XCTUnwrap(csv.range(of: "Credentials"))
        let syncs = try XCTUnwrap(csv.range(of: "ADE syncs"))
        let notifications = try XCTUnwrap(csv.range(of: "Notifications"))
        XCTAssertLessThan(credentials.lowerBound, syncs.lowerBound)
        XCTAssertLessThan(syncs.lowerBound, notifications.lowerBound)
        XCTAssertTrue(csv.contains("Instance,Newest sync,State"), csv)
        XCTAssertTrue(csv.contains("Unknown instance,2027-03-14T09:30:00Z,FAILED"), csv)
    }

    func testAnADESyncsLandingAloneWritesTheTab() throws {
        let dataDir = try tempDataDir(copying: [])
        let dir = dataDir.appendingPathComponent("device-enrollment-syncs", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "[]".write(to: dir.appendingPathComponent(
            "device-enrollment-syncs_20260921T120000.json"), atomically: true, encoding: .utf8)
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeServerAdminHealth()
        XCTAssertNotNil(workbook.sheet(named: "Server and Admin Health"))
    }

    func testAnEmptyVolumePurchasingListAloneStillWritesTheTab() throws {
        let dataDir = try vppSnapshot("[]")
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
            .writeServerAdminHealth()
        let csv = try XCTUnwrap(try XCTUnwrap(workbook.sheet(named: "Server and Admin Health"))
            .csvText(percentFormat: .standard))
        XCTAssertTrue(csv.contains("No volume purchasing locations"), csv)
    }

    func testServerAdminHealthIsSkippedWithNoLandedKind() throws {
        let dataDir = try tempDataDir(copying: [])
        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertThrowsError(try dash.writeServerAdminHealth()) {
            guard case .noServerHealthData? = $0 as? CoreDashboardError else {
                return XCTFail("expected noServerHealthData, got \($0)")
            }
        }
    }

    private final class LineBox: @unchecked Sendable { var lines: [String] = [] }

    private func serverHealthSkip(_ dataDir: URL, box: LineBox? = nil) -> String? {
        let log: (@Sendable (CLIBridge.LogLine) -> Void)? = box.map { box in
            { @Sendable line in box.lines.append(line.text) }
        }
        let dash = CoreDashboard(
            config: ReportConfig(), dataDir: dataDir, workbook: Workbook(), onLine: log)
        do { try dash.writeServerAdminHealth() } catch let error as CoreDashboardError {
            return error.skipReason
        } catch { return "\(error)" }
        return nil
    }

    func testTheTabSaysWhyItWasSkipped() throws {
        XCTAssertEqual(serverHealthSkip(try tempDataDir(copying: [])),
                       "No server-health source has been collected for this server")
        let unreadable = try tempDataDir(copying: [])
        let caDir = unreadable.appendingPathComponent("certificate-authority", isDirectory: true)
        try FileManager.default.createDirectory(at: caDir, withIntermediateDirectories: true)
        try "not json".write(
            to: caDir.appendingPathComponent("certificate-authority_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        let box = LineBox()
        XCTAssertEqual(serverHealthSkip(unreadable, box: box),
                       "The certificate-authority snapshot could not be read")
        XCTAssertTrue(box.lines.contains {
            $0.hasPrefix("[warn]") && $0.contains("certificate-authority")
        })
        let refused = try tempDataDir(copying: [])
        StateFileStore(directory: refused.appendingPathComponent("state")).record(
            .failed(exitCode: 5), report: "certificate-authority", at: Date(),
            cause: FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5))
        XCTAssertEqual(serverHealthSkip(refused),
                       "Every server-health source is not permitted or not set up on this server")
    }

    /// Server and Admin Health is followed by Deployment Health (wave C), Management Settings and
    /// the opt-in Action Logs, the last core tab.
    func testTheTabIsLastInTheFullAndOperationalTemplatesAndNotInTheSchoolWorkbook() {
        for sheets in [FullInstanceTemplate().includedSheets, OperationalTemplate().includedSheets] {
            XCTAssertEqual(Array(sheets.suffix(4)),
                           [.serverAdminHealth, .deploymentHealth, .managementSettings,
                            .actionLogs])
        }
        let plan = CoreDashboard(
            config: ReportConfig(), dataDir: FileManager.default.temporaryDirectory,
            workbook: Workbook()).sheetPlan.map(\.name)
        XCTAssertEqual(Array(plan.suffix(4)),
                       ["Server and Admin Health", "Deployment Health", "Management Settings",
                        "Action Logs"])
        XCTAssertFalse(SchoolDashboard.sheetNames.contains("Server and Admin Health"))
        XCTAssertFalse(SchoolDashboard.sheetNames.contains("Deployment Health"))
    }

    // MARK: - Smart Groups

    func testWriteSmartGroups() throws {
        let dataDir = try tempDataDir(copying: ["groups"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("groups").path
        ) else { throw XCTSkip("groups fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeSmartGroups())
    }

    // MARK: - Check-in Health

    func testWriteCheckinHealth() throws {
        let dataDir = try tempDataDir(copying: ["device-compliance"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("device-compliance").path
        ) else { throw XCTSkip("device-compliance fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeCheckinHealth())
    }

    /// `thresholds.checkin_overdue_days` decides the count; jamf-cli's `stale` flag does not.
    func testCheckinHealthCountsAgainstTheConfiguredDays() throws {
        let rows = [
            // Either side of 7 days; each flag disagrees with the date.
            row("recent-flagged", days: "6", stale: true),
            row("edge", days: "7", stale: true),
            row("late-unflagged", days: "8", stale: false),
            row("late-flagged", days: "30", stale: true),
            // No day count at all: jamf-cli's flag decides, as it did before the key was read.
            row("undated-flagged", days: nil, stale: true),
            row("undated-clear", days: nil, stale: false),
        ]
        let sheet = try checkinSheet(rows: rows, checkinOverdueDays: 7)

        XCTAssertTrue(try XCTUnwrap(text(sheet, row: 1, col: 0)).hasPrefix(subtitlePrefix(7)))
        XCTAssertEqual(count(in: sheet, label: "Total Computers"), 6)
        XCTAssertEqual(count(in: sheet, label: "Checked In (within 7 days)"), 2,
                       "6 and 7 days; the Mac with no date is not in contact")
        XCTAssertEqual(count(in: sheet, label: "Overdue (>7 days)"), 3)
        XCTAssertEqual(count(in: sheet, label: CoreDashboard.notCountedLabel), 1)
    }

    func testCheckinHealthMovesWithTheConfiguredThreshold() throws {
        let rows = [row("a", days: "3", stale: false), row("b", days: "10", stale: false)]

        let tight = try checkinSheet(rows: rows, checkinOverdueDays: 2)
        XCTAssertTrue(try XCTUnwrap(text(tight, row: 1, col: 0)).hasPrefix(subtitlePrefix(2)))
        XCTAssertEqual(count(in: tight, label: "Overdue (>2 days)"), 2)

        let loose = try checkinSheet(rows: rows, checkinOverdueDays: 14)
        XCTAssertEqual(count(in: loose, label: "Overdue (>14 days)"), 0)
    }

    /// With no `thresholds` block the sheet uses the key's own default, not `stale_device_days`.
    func testCheckinHealthDefaultsToSevenDaysNotTheStaleDeviceThreshold() throws {
        var config = ReportConfig()
        var thresholds = ThresholdsConfig()
        thresholds.staleDeviceDays = 60
        config.thresholds = thresholds
        let sheet = try checkinSheet(
            rows: [row("a", days: "10", stale: false)], config: config)
        XCTAssertEqual(count(in: sheet, label: "Overdue (>7 days)"), 1)
    }

    private func row(_ name: String, days: String?, stale: Bool) -> [String: Any] {
        var item: [String: Any] = ["name": name, "managed": true, "stale": stale]
        if let days { item["days_since_contact"] = days }
        return item
    }

    private func checkinSheet(
        rows: [[String: Any]], checkinOverdueDays: Int
    ) throws -> Worksheet {
        var config = ReportConfig()
        var thresholds = ThresholdsConfig()
        thresholds.checkinOverdueDays = checkinOverdueDays
        config.thresholds = thresholds
        return try checkinSheet(rows: rows, config: config)
    }

    private func checkinSheet(rows: [[String: Any]], config: ReportConfig) throws -> Worksheet {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-checkin-\(UUID().uuidString)")
        let kind = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
        createdTempDirs.append(dataDir)
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: kind.appendingPathComponent("device-compliance.json"))

        let workbook = Workbook()
        try CoreDashboard(config: config, dataDir: dataDir, workbook: workbook)
            .writeCheckinHealth()
        return try XCTUnwrap(workbook.sheet(named: "Check-in Health"))
    }

    private func subtitlePrefix(_ days: Int) -> String {
        "Threshold: \(days) days | Ages counted to "
    }

    private func text(_ sheet: Worksheet, row: Int, col: Int) -> String? {
        for cell in sheet.cells where cell.row == row && cell.col == col {
            if case .string(let value) = cell.value { return value }
        }
        return nil
    }

    /// The Count column of the line whose label is `label`.
    private func count(in sheet: Worksheet, label: String) -> Int? {
        guard let line = sheet.cells.first(where: {
            $0.col == 0 && text(sheet, row: $0.row, col: 0) == label
        })?.row else { return nil }
        for cell in sheet.cells where cell.row == line && cell.col == 1 {
            if case .int(let value) = cell.value { return value }
        }
        return nil
    }

    // MARK: - Active Devices

    func testWriteActiveDevices() throws {
        let dataDir = try tempDataDir(copying: ["device-compliance"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("device-compliance").path
        ) else { throw XCTSkip("device-compliance fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeActiveDevices())
    }

    // MARK: - Package Lifecycle

    func testWritePackageLifecycle() throws {
        let dataDir = try tempDataDir(copying: ["packages"])
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("packages").path
        ) else { throw XCTSkip("packages fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writePackageLifecycle())
    }

    func testPackageAgeIsUnknownForADateThatDoesNotRead() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        let dir = dataDir.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        createdTempDirs.append(dataDir)
        let slash = DateFormatter()
        slash.locale = Locale(identifier: "en_US_POSIX")
        slash.dateFormat = "MM/dd/yyyy HH:mm:ss"
        let recent = slash.string(from: Date().calendarDays(ago: 5))
        let rows: [[String: Any]] = [
            ["packageName": "Reads", "fileName": "a.pkg", "size": 1_048_576, "uploadDate": recent],
            ["packageName": "Garbled", "fileName": "b.pkg", "size": 1_048_576,
             "uploadDate": "sometime in May"],
        ]
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: dir.appendingPathComponent("packages_20261004T100000.json"))
        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: dataDir, workbook: workbook)
        try dash.writePackageLifecycle()
        let cells = (workbook.sheet(named: "Package Lifecycle")?.dedupedCells ?? [])
        let strings = cells.compactMap { cell -> String? in
            if case let .string(s) = cell.value { return s } else { return nil }
        }
        let ints = cells.compactMap { cell -> Int? in
            if case let .int(i) = cell.value { return i } else { return nil }
        }
        XCTAssertTrue(strings.contains("0-30 days"), "the slash form reads")
        XCTAssertTrue(strings.contains("Unknown"), "a garbled date has no age bucket")
        XCTAssertTrue(ints.contains(5))
    }

    // MARK: - Patch Velocity note row (2.6 Fix 2)

    /// Seed one dated `patch-status` snapshot into `dataDir/patch-status/`.
    private func writePatchStatusSnapshot(
        dataDir: URL, stamp: String,
        rows: [(id: String, title: String, onLatest: Int, total: Int)]
    ) throws {
        let dir = dataDir.appendingPathComponent("patch-status", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let objects: [[String: Any]] = rows.map { r in
            [
                "title": r.title, "id": r.id,
                "on_latest": r.onLatest, "on_other": max(0, r.total - r.onLatest),
                "total": r.total, "latest": "1.0", "compliance_pct": "0%",
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: objects)
        try data.write(to: dir.appendingPathComponent("patch-status_\(stamp).json"))
    }

    /// Seed a merged `patch-release-dates` snapshot into `dataDir`.
    private func writePatchReleaseDates(
        dataDir: URL, rows: [(id: String, title: String, iso: String)]
    ) throws {
        let dir = dataDir.appendingPathComponent("patch-release-dates", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let objects: [[String: Any]] = rows.map {
            ["title_id": $0.id, "title": $0.title, "latest_version": "1.0", "release_date": $0.iso]
        }
        let data = try JSONSerialization.data(withJSONObject: objects)
        try data.write(to: dir.appendingPathComponent("patch-release-dates_20260101T000000.json"))
    }

    private func noteRowText(_ ws: Worksheet) -> String? {
        ws.dedupedCells.compactMap { cell -> String? in
            guard case let .string(s) = cell.value else { return nil }
            return s.contains("Release dates unavailable") ? s : nil
        }.first
    }

    /// Velocity rows present but every title lacks a release date (no
    /// `patch-release-dates` snapshot has ever been collected) — the sheet
    /// must call that out rather than render a silent "—" that reads as
    /// "everyone's on time".
    func testWritePatchVelocityShowsNoteRowWhenReleaseDatesUnavailable() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-velocity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try writePatchStatusSnapshot(
            dataDir: tmp, stamp: "20260101T100000",
            rows: [(id: "1", title: "Firefox", onLatest: 80, total: 100)]
        )

        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: tmp, workbook: workbook)
        try dash.writePatchVelocity()

        let ws = try XCTUnwrap(workbook.sheet(named: "Patch Velocity"))
        XCTAssertNotNil(noteRowText(ws),
                        "Missing release dates must be called out, not rendered as silent dashes")
    }

    /// Same velocity data, but with a matching `patch-release-dates` snapshot —
    /// the note row must not appear.
    func testWritePatchVelocityOmitsNoteRowWhenReleaseDatesPresent() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-velocity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try writePatchStatusSnapshot(
            dataDir: tmp, stamp: "20260101T100000",
            rows: [(id: "1", title: "Firefox", onLatest: 80, total: 100)]
        )
        try writePatchReleaseDates(
            dataDir: tmp, rows: [(id: "1", title: "Firefox", iso: "2026-01-01T00:00:00Z")]
        )

        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: tmp, workbook: workbook)
        try dash.writePatchVelocity()

        let ws = try XCTUnwrap(workbook.sheet(named: "Patch Velocity"))
        XCTAssertNil(noteRowText(ws),
                     "Note row must not appear once release dates are available")
    }

    // MARK: - Environment Stats (no fixture — expected to throw)

    func testWriteEnvironmentStatsThrowsWhenNoFixture() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dash = makeDashboard(dataDir: tmp)
        XCTAssertThrowsError(try dash.writeEnvironmentStats())
    }

    // MARK: - Audit Summary (no fixture — expected to throw)

    /// An audit never collected is the quiet skip, not a failure: the run ends clean and the
    /// tab is not written. An audit that is there and cannot be read is another test's case.
    func testWriteAuditSummaryThrowsWhenNoFixture() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let workbook = Workbook()
        let dash = CoreDashboard(config: ReportConfig(), dataDir: tmp, workbook: workbook)
        XCTAssertThrowsError(try dash.writeAuditSummary()) {
            XCTAssertTrue($0 is SheetSkippable, "\($0)")
        }
        XCTAssertNil(workbook.sheet(named: "Audit Summary"))
    }

    // MARK: - Sheet plan ordering

    func testSheetPlanContainsAllExpectedSheets() {
        let dash = makeDashboard(dataDir: FileManager.default.temporaryDirectory)
        let names = dash.sheetPlan.map(\.name)
        // New framing sheets prepended; ordering updated per user-research findings.
        let expected = [
            // Framing / exec-priority
            "Executive Summary", "Cover", "Compliance Posture",
            "Fleet Overview", "Security Posture", "Patch Compliance",
            "Device Compliance", "Audit Summary",
            // Inventory & hardware
            "Inventory Summary", "Hardware Models",
            "Mobile Fleet Summary", "Mobile Inventory",
            // Configuration health
            "Policy Health", "Profile Status", "Mobile Config Profiles", "App Status",
            "Software Installs", "Package Lifecycle",
            "EA Coverage", "EA Definitions", "Environment Stats",
            // Device health
            "Check-in Health", "Management Health", "Active Devices", "Fleet Drift",
            "Group Hygiene",
            // Update & patch details
            "Patch Failures", "Update Status", "Update Failures", "Smart Groups",
            "Patch Summary Dashboard", "Patch Velocity", "Patch Version History",
            // Device security & supervision detail
            "Device Security State", "Mobile Supervision Status",
            // Platform / DDM (optional)
            "Compliance Devices", "Compliance Rules", "DDM Status", "Blueprint Status",
            "DDM Device Status", "MDM Command Health",
            // Protect (optional)
            "Protect Overview", "Protect Alerts", "Protect Computers",
            "Protect Plans", "Protect Settings", "Protect Threat Overview",
            // OS currency
            "OS Currency",
            // mSCP / STIG compliance
            "mSCP Compliance", "Compliance Trend",
            // Server and admin health
            "Server and Admin Health",
            "Deployment Health",
            "Management Settings",
            "Action Logs",
        ]
        for name in expected {
            XCTAssertTrue(names.contains(name), "Sheet plan missing: \(name)")
        }
        XCTAssertEqual(names.count, expected.count,
                       "Sheet plan count mismatch. Got: \(names)")
    }

    // MARK: - New decoder types

    func testMobileDeviceInventoryItemDecoding() throws {
        let json = """
        [{"mobileDeviceId":"1","deviceType":"iOS","general":{"displayName":"Test iPad",
        "serialNumber":"ABC123","osVersion":"17.0","managed":true,"supervised":true,
        "lastInventoryUpdateDate":"2024-01-15T10:30:00.000Z",
        "deviceOwnershipType":"Institutional","activationLockEnabled":false,
        "passcodeCompliant":true,"dataProtectionEnabled":true,"jailbreakDetected":"Not Detected"},
        "userAndLocation":{"username":"jdoe","emailAddress":"jdoe@example.com",
        "department":"IT","building":"HQ"}}]
        """
        let items = try JSONDecoder().decode([MobileDeviceInventoryItem].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].mobileDeviceId, "1")
        XCTAssertEqual(items[0].general?.displayName, "Test iPad")
        XCTAssertEqual(items[0].general?.osVersion, "17.0")
        XCTAssertEqual(items[0].general?.managed, true)
        XCTAssertEqual(items[0].userAndLocation?.username, "jdoe")
        XCTAssertEqual(items[0].userAndLocation?.department, "IT")
    }

    func testMobileConfigProfileRowDecoding() throws {
        let json = """
        [{"id":1,"name":"WiFi Profile","category":"Network","site":"Main","description":"Corp WiFi"}]
        """
        let rows = try JSONDecoder().decode([MobileConfigProfileRow].self, from: Data(json.utf8))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].name, "WiFi Profile")
        XCTAssertEqual(rows[0].category, "Network")
    }

    // MARK: - Fixture-backed decoder tests

    func testMobileDeviceInventoryFixtureDecoding() throws {
        let fixtureURL = fixturesDir
            .appendingPathComponent("jamf-cli-data/mobile-device-inventory-details")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            throw XCTSkip("Fixture not available")
        }
        let files = TestFixtures.listDir(fixtureURL).filter { $0.pathExtension == "json" }
        guard let first = files.first else { throw XCTSkip("No JSON files in fixture") }
        let data = try Data(contentsOf: first)
        XCTAssertNoThrow(try JSONDecoder().decode([MobileDeviceInventoryItem].self, from: data))
    }

    // MARK: - Platform compliance + DDM/Blueprint writers
    //
    // S-11 acceptance: each writer that touches raw `[String: Any]` access has a
    // fixture-backed test that exercises the happy path. The fixture corpus uses
    // baseline-suffixed dir names (e.g. `compliance-devices-nist-800-53r5-moderate`)
    // while writers read from the unsuffixed jamf-cli command name — so these tests
    // copy-with-rename to bridge the two.

    func testWriteComplianceDevices() throws {
        let baseline = "compliance-devices-nist-800-53r5-moderate"
        let dataDir = try tempDataDir(
            seeding: "compliance-devices",
            fromFixture: "\(baseline)/platform_compliance_devices_happy.json"
        )
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("compliance-devices").path
        ) else { throw XCTSkip("compliance-devices fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeComplianceDevices())
    }

    func testWriteComplianceRules() throws {
        let baseline = "compliance-rules-nist-800-53r5-moderate"
        let dataDir = try tempDataDir(
            seeding: "compliance-rules",
            fromFixture: "\(baseline)/platform_compliance_rules_happy.json"
        )
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("compliance-rules").path
        ) else { throw XCTSkip("compliance-rules fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeComplianceRules())
    }

    /// A rule jamf-cli gives no pass rate is not a 0% result: it gets the neutral style, not red.
    func testComplianceRulesPassRateColoursOnlyRealPercentages() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let subdir = tmp.appendingPathComponent("compliance-rules", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        let json = """
        [{"benchmark":"B","rule":"high","ruleId":"1","passed":19,"failed":1,"unknown":0,
          "devices":20,"passRate":"96.5%"},
         {"benchmark":"B","rule":"mid","ruleId":"2","passed":17,"failed":3,"unknown":0,
          "devices":20,"passRate":"85%"},
         {"benchmark":"B","rule":"low","ruleId":"3","passed":2,"failed":18,"unknown":0,
          "devices":20,"passRate":"10.0%"},
         {"benchmark":"B","rule":"blank","ruleId":"4","passed":0,"unknown":0,
          "devices":0,"passRate":""},
         {"benchmark":"B","rule":"missing","ruleId":"5","devices":0},
         {"benchmark":"B","rule":"text","ruleId":"6","devices":0,"passRate":"n/a"}]
        """
        try Data(json.utf8).write(to: subdir.appendingPathComponent("compliance-rules.json"))

        let dash = makeDashboard(dataDir: tmp)
        try dash.writeComplianceRules()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Compliance Rules"))
        func rateFormat(of rule: String) -> CellFormat? {
            guard let row = ws.dedupedCells.first(where: { cell in
                if case .string(rule) = cell.value { return cell.col == 1 }
                return false
            })?.row else { return nil }
            return ws.dedupedCells.first { $0.row == row && $0.col == 6 }?.format
        }
        XCTAssertEqual(rateFormat(of: "high"), .green)
        XCTAssertEqual(rateFormat(of: "mid"), .yellow)
        XCTAssertEqual(rateFormat(of: "low"), .red)
        XCTAssertEqual(rateFormat(of: "blank"), .cell)
        XCTAssertEqual(rateFormat(of: "missing"), .cell)
        XCTAssertEqual(rateFormat(of: "text"), .cell)
    }

    func testWriteDDMStatus() throws {
        let dataDir = try tempDataDir(
            seeding: "ddm-status",
            fromFixture: "ddm-status/platform_ddm_status_happy.json"
        )
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("ddm-status").path
        ) else { throw XCTSkip("ddm-status fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeDDMStatus())
    }

    func testWriteBlueprintStatus() throws {
        let dataDir = try tempDataDir(
            seeding: "blueprint-status",
            fromFixture: "blueprint-status/platform_blueprint_status_happy.json"
        )
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("blueprint-status").path
        ) else { throw XCTSkip("blueprint-status fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeBlueprintStatus())
    }

    // MARK: - Protect writers

    /// Text of one sheet row: strings as written, integers in decimal, "" for anything else.
    private func rowText(_ ws: Worksheet, row: Int, columns: Int) -> [String] {
        var text = Array(repeating: "", count: columns)
        for cell in ws.dedupedCells where cell.row == row && cell.col < columns {
            switch cell.value {
            case .string(let value): text[cell.col] = value
            case .int(let value): text[cell.col] = String(value)
            default: break
            }
        }
        return text
    }

    /// jamf-cli writes `dataType`; the sheet read `data_type` and left the column blank.
    func testWriteEADefinitionsReadsDataType() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        let subdir = tmp.appendingPathComponent("computer-extension-attributes", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let json = """
        [{"id":"7","name":"Battery Cycle Count","description":"Cycles","dataType":"INTEGER",
          "inputType":"SCRIPT","enabled":true}]
        """
        try Data(json.utf8).write(
            to: subdir.appendingPathComponent("computer-extension-attributes.json")
        )

        let dash = makeDashboard(dataDir: tmp)
        try dash.writeEADefinitions()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "EA Definitions"))
        XCTAssertEqual(rowText(ws, row: 3, columns: 4), ["ID", "Name", "Data Type", "Description"])
        XCTAssertEqual(rowText(ws, row: 4, columns: 4),
                       ["7", "Battery Cycle Count", "Integer", "Cycles"],
                       "the label the app's EA Definitions screen shows")
    }

    /// The legacy `ea-definitions` kind spells it `data_type`; no type reads Unknown.
    func testWriteEADefinitionsReadsLegacyDataType() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        let subdir = tmp.appendingPathComponent("ea-definitions", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let json = """
        [{"id":"8","name":"Cert Expiry","description":"Cert","data_type":"DATE"},
         {"id":"9","name":"No Type","description":"None"}]
        """
        try Data(json.utf8).write(to: subdir.appendingPathComponent("ea-definitions.json"))

        let dash = makeDashboard(dataDir: tmp)
        try dash.writeEADefinitions()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "EA Definitions"))
        XCTAssertEqual(rowText(ws, row: 4, columns: 4), ["8", "Cert Expiry", "Date", "Cert"])
        XCTAssertEqual(rowText(ws, row: 5, columns: 4), ["9", "No Type", "Unknown", "None"])
    }

    /// No `protect-overview` fixture exists in the corpus, so write jamf-cli's overview
    /// shape inline: section, resource and value, plus `status` on highlighted lines.
    func testWriteProtectOverview() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let subdir = tmp.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        let json = """
        [{"resource":"Computers","section":"Endpoints","value":"1,204"},
         {"resource":"Alerts","section":"Endpoints","status":"yellow",
          "value":"3 New  1 In Progress"},
         {"resource":"Plans","section":"Security Configuration","value":"4"}]
        """
        try Data(json.utf8).write(to: subdir.appendingPathComponent("protect-overview.json"))

        let dash = makeDashboard(dataDir: tmp)
        XCTAssertNoThrow(try dash.writeProtectOverview())
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Protect Overview"))
        XCTAssertEqual(rowText(ws, row: 3, columns: 3), ["Section", "Resource", "Value"])
        XCTAssertEqual(rowText(ws, row: 4, columns: 3), ["Endpoints", "Computers", "1,204"])
        XCTAssertEqual(rowText(ws, row: 6, columns: 3), ["Security Configuration", "Plans", "4"])
        let highlighted = ws.dedupedCells.first { $0.row == 5 && $0.col == 2 }
        XCTAssertEqual(highlighted?.format, .yellow)
    }

    /// A workspace that turned Protect off keeps its `protect-*` snapshots; the workbook writes
    /// no Protect tab from them, and the registry skips them with the reason.
    func testProtectTabsAreWrittenOnlyWhileProtectIsEnabled() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let subdir = tmp.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: subdir.appendingPathComponent("protect-overview.json"))
        let template = CustomTemplate(includedSheets: [.protectOverview])

        func run(_ yaml: String) throws -> (written: [String], skips: [String]) {
            let dash = CoreDashboard(
                config: try ConfigLoader.loadFromString(yaml), dataDir: tmp, workbook: Workbook())
            let lines = ProductGuardLines()
            let result = SheetRegistry(plan: dash.sheetPlan)
                .writeSelected(template: template, onLine: lines.add)
            XCTAssertTrue(result.failures.isEmpty)
            return (result.written, lines.all)
        }
        for off in ["jamf_cli:\n  data_dir: x\n", "protect:\n  enabled: false\n"] {
            let result = try run(off)
            XCTAssertEqual(result.written, [], off)
            XCTAssertEqual(result.skips, ["[skip] Protect Overview: protect.enabled is off"])
        }
        XCTAssertEqual(try run("protect:\n  enabled: true\n").written, ["Protect Overview"])
    }

    /// A Protect-only environment (`profiles:` with only `protect`) still writes the Protect tabs.
    func testAProtectOnlyEnvironmentWritesTheProtectTabs() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let subdir = tmp.appendingPathComponent("protect-overview", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        try Data(#"[{"resource":"Computers","section":"Endpoints","value":"1"}]"#.utf8)
            .write(to: subdir.appendingPathComponent("protect-overview.json"))
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString("profiles:\n  protect: po\n"),
            dataDir: tmp, workbook: Workbook())
        let result = SheetRegistry(plan: dash.sheetPlan).writeSelected(
            template: CustomTemplate(includedSheets: [.protectOverview]), onLine: { _ in })
        XCTAssertEqual(result.written, ["Protect Overview"])
    }

    /// Protect writer fixture dirs contain both `*_empty.json` and `*_happy.json`.
    /// `loadLatestJSON` picks by mtime, which on freshly-checked-out trees is
    /// effectively alphabetical — so the empty file wins and the writer hits its
    /// guard-empty early-return rather than the loop body. Seeding only the
    /// happy file pins the test to the path it claims to cover.

    func testWriteProtectAlerts() throws {
        let dataDir = try tempDataDir(
            seeding: "protect-alerts",
            fromFixture: "protect-alerts/alerts_happy.json"
        )
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("protect-alerts").path
        ) else { throw XCTSkip("protect-alerts fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeProtectAlerts())
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Protect Alerts"))
        XCTAssertEqual(rowText(ws, row: 3, columns: 6),
                       ["Host", "Analytics", "Severity", "Status", "Event Type", "Created"])
        XCTAssertEqual(rowText(ws, row: 4, columns: 6), [
            "lab-mac-01.example", "Suspicious Process Execution, Unsigned Binary Launch",
            "High", "New", "GPProcessEvent", "2026-05-01T08:00:00.000Z",
        ])
        // The fixture's last alert has no computer, so its Host cell is empty.
        XCTAssertEqual(rowText(ws, row: 7, columns: 2), ["", "Gatekeeper Override"])
    }

    /// A Resolved or AutoResolved alert keeps its row and status but is not coloured as live.
    func testProtectAlertTabsColourOnlyOpenAlerts() throws {
        let dataDir = try tempDataDir(copying: [])
        let dir = dataDir.appendingPathComponent("protect-alerts", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let alerts: [[String: Any]] = [
            ["uuid": "a1", "severity": "High", "status": "AutoResolved", "computer": "mac-closed",
             "eventType": "GPFSEvent", "created": "2026-11-09T00:00:00Z"],
            ["uuid": "a2", "severity": "High", "status": "InProgress", "computer": "mac-open",
             "eventType": "GPProcessEvent", "created": "2026-11-10T00:00:00Z"],
        ]
        try JSONSerialization.data(withJSONObject: alerts)
            .write(to: dir.appendingPathComponent("protect-alerts_20261111T000000.json"))

        let dash = makeDashboard(dataDir: dataDir)
        try dash.writeProtectAlerts()
        try dash.writeProtectThreatOverview()
        // Both tabs put the host in column 0 and the severity in column 2.
        for sheet in ["Protect Alerts", "Protect Threat Overview"] {
            let cells = try XCTUnwrap(dash.workbook.sheet(named: sheet)).dedupedCells
            func severityFormat(host: String) -> CellFormat? {
                let row = cells.first {
                    guard $0.col == 0, case .string(let text) = $0.value else { return false }
                    return text == host
                }?.row
                return cells.first { $0.row == row && $0.col == 2 }?.format
            }
            XCTAssertEqual(severityFormat(host: "mac-open"), .red, sheet)
            XCTAssertEqual(severityFormat(host: "mac-closed"), .cell, sheet)
        }
    }

    func testWriteProtectComputers() throws {
        let dataDir = try tempDataDir(
            seeding: "protect-computers",
            fromFixture: "protect-computers/computers_happy.json"
        )
        guard FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent("protect-computers").path
        ) else { throw XCTSkip("protect-computers fixture not available") }

        let dash = makeDashboard(dataDir: dataDir)
        XCTAssertNoThrow(try dash.writeProtectComputers())
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Protect Computers"))
        XCTAssertEqual(rowText(ws, row: 4, columns: 8), [
            "lab-mac-01.example", "SYNTH0000001", "Engineering Lab", "15.7.3", "Connected",
            "2026-05-01T09:45:00.000Z", "Yes", "Authorized",
        ])
        XCTAssertEqual(Array(rowText(ws, row: 5, columns: 8)[6...7]), ["No", "Unauthorized"])
        // The third computer has no plan or web protection value, and Unknown access.
        XCTAssertEqual(rowText(ws, row: 6, columns: 8), [
            "build-mini-02.example", "SYNTH0000003", "", "14.7.6", "Connected",
            "2026-05-01T09:50:00.000Z", "", "Unknown",
        ])
        let denied = ws.dedupedCells.first { $0.row == 5 && $0.col == 7 }
        XCTAssertEqual(denied?.format, .yellow, "Unauthorized full disk access is highlighted")
    }

    // Negative cases: (1) no fixture dir at all → loadLatestJSON throws
    // .noCachedData and the error propagates out of the writer. (2) fixture
    // present, decodes to [] → writer silently returns and no sheet is
    // appended to the workbook. Both branches are exercised here.

    func testProtectComputersThrowsWhenNoCachedData() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dash = makeDashboard(dataDir: tmp)
        XCTAssertThrowsError(try dash.writeProtectComputers()) { error in
            guard case CoreDashboardError.noCachedData = error else {
                XCTFail("Expected CoreDashboardError.noCachedData, got \(error)")
                return
            }
        }
    }

    /// One representative test for the empty-array silent-return pattern that
    /// repeats across the eight Protect/Platform writers (PR-6 review CONSIDER).
    /// When the JSON file exists and decodes to `[]`, `writeProtectComputers`
    /// must NOT throw and must NOT add a sheet — the workbook stays empty.
    func testProtectComputersSilentReturnOnEmptyArray() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-empty-array-\(UUID().uuidString)")
        let subdir = tmp.appendingPathComponent("protect-computers", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("[]".utf8).write(to: subdir.appendingPathComponent("empty.json"))

        let workbook = Workbook()
        let dash = CoreDashboard(
            config: ReportConfig(),
            dataDir: tmp,
            workbook: workbook
        )
        XCTAssertNoThrow(try dash.writeProtectComputers(),
                         "Empty array must not raise — silent return is the contract")
        XCTAssertNil(workbook.sheet(named: "Protect Computers"),
                     "Empty array must not produce a sheet; got a stray sheet in the workbook")
    }

    // MARK: - Unmeasured values

    private func seed(_ kind: String, _ json: String) throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        let dir = tmp.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        createdTempDirs.append(tmp)
        try json.write(to: dir.appendingPathComponent("\(kind).json"),
                       atomically: true, encoding: .utf8)
        return tmp
    }

    /// The workbook's Protect OS text is its own composition, unchanged: "x.y.0" keeps its 0.
    func testProtectWorkbookOSTextKeepsItsOriginalComposition() throws {
        let dataDir = try seed("protect-computers", """
        [{"hostname":"a","osMajor":15,"osMinor":7,"osPatch":0},
         {"hostname":"b","osMajor":15,"osMinor":7,"osPatch":3},
         {"hostname":"c","osString":"14.7.6"}, {"hostname":"d"}]
        """)
        let dash = makeDashboard(dataDir: dataDir)
        try dash.writeProtectComputers()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Protect Computers"))
        let os = (4...7).map { rowText(ws, row: $0, columns: 4)[3] }
        XCTAssertEqual(os, ["15.7.0", "15.7.3", "14.7.6", ""])
    }

    func testPostureOSCountsLeaveOutUnknownVersions() throws {
        let dataDir = try seed("security", """
        [{"section":"os_version","os_version":"Unknown","count":7,"pct":"7%"},
         {"section":"os_version","os_version":"","count":2,"pct":"2%"},
         {"section":"os_version","os_version":"26.7.0","count":3,"pct":"3%"}]
        """)
        XCTAssertEqual(makeDashboard(dataDir: dataDir).macosOSCounts(), ["26.7": 3])
    }

    /// A security report that is there and cannot be read leaves the macOS counts unknown, so the
    /// OS Currency rows show a dash, not 0 Macs on the latest release; no report at all is 0.
    func testPostureOSCountsAreUnknownWhenTheReportCannotBeRead() throws {
        BoundedFile.resetSizeRefusals()
        defer { BoundedFile.resetSizeRefusals() }
        XCTAssertNil(makeDashboard(dataDir: try seed("security", "{\"not\":\"a list\"}"))
            .macosOSCounts())
        BoundedFile.resetSizeRefusals()
        let none = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: none, withIntermediateDirectories: true)
        createdTempDirs.append(none)
        XCTAssertEqual(makeDashboard(dataDir: none).macosOSCounts(), [:])
    }

    /// A title with no share (N/A, no devices) is not below full, so it gets no Days Behind.
    func testNoShareTitleGetsNoDaysBehind() throws {
        let dataDir = try seed("patch-status", """
        [{"title":"NoDevices","id":"1","on_latest":0,"on_other":0,"total":0,
          "latest":"1.0","compliance_pct":"N/A"},
         {"title":"Behind","id":"2","on_latest":5,"on_other":0,"total":10,
          "latest":"1.0","compliance_pct":"50%"}]
        """)
        let releases = dataDir.appendingPathComponent("patch-release-dates")
        try FileManager.default.createDirectory(at: releases, withIntermediateDirectories: true)
        try """
        [{"title_id":"1","title":"NoDevices","latest_version":"1.0","release_date":"2025-01-01"},
         {"title_id":"2","title":"Behind","latest_version":"1.0","release_date":"2025-01-01"}]
        """.write(to: releases.appendingPathComponent("r.json"), atomically: true, encoding: .utf8)
        let dash = makeDashboard(dataDir: dataDir)
        try dash.writePatch()
        let ws = try XCTUnwrap(dash.workbook.sheet(named: "Patch Compliance"))
        XCTAssertEqual(rowText(ws, row: 4, columns: 8)[7], "\u{2014}")
        XCTAssertNotEqual(rowText(ws, row: 5, columns: 8)[7], "\u{2014}")
    }

    func testServerAdminHealthWritesAdminHygieneOnlyForOptedInSources() throws {
        let dataDir = try tempDataDir(copying: [])
        func save(_ kind: String, _ json: String) throws {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try json.write(to: folder.appendingPathComponent("\(kind)_20260921T120000.json"),
                           atomically: true, encoding: .utf8)
        }
        try save("jamf-pro-notifications", #"[{"type":"A"}]"#)
        try save("admin-accounts", #"{"total":4,"fullAccessLocal":1,"fullAccessFederated":2,"#
            + #""withFailedLogins":0,"passwordOlderThanYear":3,"passwordAgeUnknown":0,"failedLoginsUnknown":0}"#)
        func csv(optIn: Set<String>) throws -> String {
            let workbook = Workbook()
            try CoreDashboard(
                config: ReportConfig(), dataDir: dataDir, workbook: workbook, optInKinds: optIn)
                .writeServerAdminHealth()
            let sheet = try XCTUnwrap(workbook.sheet(named: "Server and Admin Health"))
            return try XCTUnwrap(sheet.csvText(percentFormat: .standard))
        }
        XCTAssertFalse(try csv(optIn: []).contains("Admin hygiene"))
        let text = try csv(optIn: ["admin-accounts"])
        XCTAssertTrue(text.contains("Admin hygiene"), text)
        XCTAssertTrue(text.contains("Admin accounts,Full access, federated,2")
            || text.contains("\"Full access, federated\",2"), text)
        XCTAssertTrue(text.contains("A,1"), "the notifications section above is intact: \(text)")
    }
}
