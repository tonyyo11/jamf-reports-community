import Foundation
import XCTest
@testable import JamfReports

/// Tests for the "OS Currency" CoreDashboard sheet and related SheetID/SectionID
/// registration requirements.
@MainActor
final class OSCurrencySheetTests: XCTestCase {

    private nonisolated(unsafe) var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OSCurrencyTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    // MARK: - SheetID registration

    func testOSCurrencySheetIDExists() {
        XCTAssertEqual(SheetID.osCurrency.rawValue, "OS Currency")
    }

    func testOSCurrencySectionIDExists() {
        XCTAssertEqual(SectionID.osCurrency.rawValue, "os_currency")
    }

    func testFullInstanceTemplateIncludesOSCurrencySheet() {
        XCTAssertTrue(
            FullInstanceTemplate().includedSheets.contains(.osCurrency),
            "FullInstanceTemplate must include .osCurrency"
        )
    }

    func testFullInstanceTemplateIncludesOSCurrencySection() {
        XCTAssertTrue(
            FullInstanceTemplate().htmlSections.contains(.osCurrency),
            "FullInstanceTemplate must include .osCurrency HTML section"
        )
    }

    // MARK: - Sheet plan registration

    func testSheetPlanContainsOSCurrency() {
        let config = ReportConfig()
        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: config, dataDir: tmpDir, workbook: workbook)
        let planNames = dashboard.sheetPlan.map { $0.name }
        XCTAssertTrue(planNames.contains("OS Currency"),
                      "CoreDashboard.sheetPlan must contain 'OS Currency'")
    }

    // MARK: - Note row when SOFA cache absent

    func testWritesNoteRowWhenNoSOFACache() {
        let config = ReportConfig()
        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: config, dataDir: tmpDir, workbook: workbook)
        // Should not throw — graceful empty state
        XCTAssertNoThrow(try dashboard.writeOSCurrency())
        let ws = workbook.sheet(named: "OS Currency")
        XCTAssertNotNil(ws, "Worksheet should exist even without SOFA cache")
        // The note row must be present
        let cells = ws?.dedupedCells ?? []
        let noteCell = cells.first { cell in
            if case let .string(s) = cell.value {
                return s.contains("SOFA feed unavailable")
            }
            return false
        }
        XCTAssertNotNil(noteCell, "Note row must contain 'SOFA feed unavailable'")
    }

    // MARK: - Sheet writes data when SOFA cache present

    func testWritesDataWhenSOFACachePresent() throws {
        // Copy the macos fixture into the expected location.
        try copyMacOSFixture()

        let config = ReportConfig()
        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: config, dataDir: tmpDir, workbook: workbook)
        XCTAssertNoThrow(try dashboard.writeOSCurrency())

        let ws = try XCTUnwrap(workbook.sheet(named: "OS Currency"))
        let cells = ws.dedupedCells
        // Headers must be present
        let hasLatestVersionHeader = cells.contains { cell in
            if case let .string(s) = cell.value { return s == "Latest Version" }
            return false
        }
        XCTAssertTrue(hasLatestVersionHeader, "Header row must include 'Latest Version'")
        // Platform label must match Python's SOFA_PLATFORM_LABELS["macos"]
        let hasMacOSPlatform = cells.contains { cell in
            if case let .string(s) = cell.value { return s == "macOS" }
            return false
        }
        XCTAssertTrue(hasMacOSPlatform, "Platform label must be 'macOS' (matches Python parity)")
    }

    // MARK: - A release with no list of exploited vulnerabilities

    func testAnAbsentExploitedListIsADashNotZero() throws {
        let sofaDir = tmpDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofaDir, withIntermediateDirectories: true)
        let json = #"{"OSVersions": [{"OSVersion": "Sequoia 15", "Latest": "#
            + #"{"ProductVersion": "15.7.7", "ReleaseDate": "2026-05-11T00:00:00Z"}},"#
            + #"{"OSVersion": "Tahoe 26", "Latest": {"ProductVersion": "26.7.3", "#
            + #""ReleaseDate": "2026-11-20T00:00:00Z", "#
            + #""ActivelyExploitedCVEs": ["CVE-2026-0003"]}}]}"#
        try Data(json.utf8).write(to: sofaDir.appendingPathComponent("macos_data_feed.json"))

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: ReportConfig(), dataDir: tmpDir, workbook: workbook)
        try dashboard.writeOSCurrency()
        let cells = try XCTUnwrap(workbook.sheet(named: "OS Currency")).dedupedCells
        let version = try XCTUnwrap(cells.first {
            if case .string("15.7.7") = $0.value { return true }
            return false
        })
        let cves = try XCTUnwrap(cells.first { $0.row == version.row && $0.col == 6 })
        XCTAssertEqual("\(cves.value)", "string(\"\u{2014}\")")
        let listed = try XCTUnwrap(cells.first {
            if case .string("26.7.3") = $0.value { return true }
            return false
        })
        let one = try XCTUnwrap(cells.first { $0.row == listed.row && $0.col == 6 })
        XCTAssertEqual("\(one.value)", "int(1)")
        XCTAssertEqual(one.format, .red)

        let html = HtmlReport(config: ReportConfig().withDefaults(), dataDir: tmpDir)
            .buildOSCurrencySection().html
        XCTAssertTrue(html.contains("15.7.7"), html)
        XCTAssertFalse(html.contains("<td>0</td></tr>"), html)
        XCTAssertTrue(html.contains("<td>\u{2014}</td></tr>"), html)
        XCTAssertTrue(html.contains("<td style=\"color:var(--red)\">1</td></tr>"), html)
    }

    // MARK: - EOL row emitted for old-major devices

    func testEOLRowEmittedWhenOldMajorDevicesPresent() throws {
        try copyMacOSFixture()
        // Write a minimal security snapshot with a device on macOS 13.
        try writeSecuritySnapshot()

        let config = ReportConfig()
        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: config, dataDir: tmpDir, workbook: workbook)
        XCTAssertNoThrow(try dashboard.writeOSCurrency())

        let ws = try XCTUnwrap(workbook.sheet(named: "OS Currency"))
        let cells = ws.dedupedCells
        let hasEOLRow = cells.contains { cell in
            if case let .string(s) = cell.value { return s.contains("Out of support (EOL)") }
            return false
        }
        XCTAssertTrue(hasEOLRow,
                      "EOL row must be emitted when devices are on majors older than SOFA families")
    }

    // MARK: - iOS counts come from the single mobile snapshot

    /// Collect no longer writes `mobile-device-inventory-details`; the sheet counts iOS
    /// devices from `mobile-devices-list`. All six fixture devices run iOS 7 or 8, older
    /// than every major the iOS feed tracks.
    func testIOSEOLRowCountsDevicesFromTheListSnapshot() throws {
        let sofaDir = tmpDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofaDir, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            TestFixtures.dir("sofa/ios_data_feed.json"),
            to: sofaDir.appendingPathComponent("ios_data_feed.json"))
        let listDir = tmpDir.appendingPathComponent("mobile-devices-list", isDirectory: true)
        try FileManager.default.createDirectory(at: listDir, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            TestFixtures.dir(
                "jamf-cli-data-mobile-sections/mobile-devices-list/"
                + "mobile-devices-list_2026-10-02T120000000000.json"),
            to: listDir.appendingPathComponent("mobile-devices-list_2026-10-02T120000000000.json"))

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: ReportConfig(), dataDir: tmpDir, workbook: workbook)
        try dashboard.writeOSCurrency()

        let cells = try XCTUnwrap(workbook.sheet(named: "OS Currency")).dedupedCells
        let eolRow = try XCTUnwrap(cells.first { cell in
            if case .string("Out of support (EOL)") = cell.value { return cell.col == 1 }
            return false
        }?.row)
        let devices = try XCTUnwrap(cells.first { $0.row == eolRow && $0.col == 8 })
        guard case .int(let count) = devices.value else {
            return XCTFail("EOL device count is not an integer cell: \(devices.value)")
        }
        XCTAssertEqual(count, 6)
    }

    // MARK: - macOS counts come from the security report

    /// A security report that is there and cannot be read leaves the macOS row's fleet columns as
    /// dashes, as an unreadable mobile list does; with no report at all they are 0.
    func testTheMacRowShowsDashesWhenTheSecurityReportCannotBeRead() throws {
        BoundedFile.resetSizeRefusals()
        defer { BoundedFile.resetSizeRefusals() }
        let sofaDir = tmpDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofaDir, withIntermediateDirectories: true)
        try TestFixtures.copyFile(
            TestFixtures.dir("sofa/macos_data_feed.json"),
            to: sofaDir.appendingPathComponent("macos_data_feed.json"))
        func fleetCell(_ col: Int) throws -> String {
            let workbook = Workbook(accentColor: "#2D5EA2")
            try CoreDashboard(config: ReportConfig(), dataDir: tmpDir, workbook: workbook)
                .writeOSCurrency()
            let cells = try XCTUnwrap(workbook.sheet(named: "OS Currency")).dedupedCells
            let platform = try XCTUnwrap(cells.first {
                if case .string("macOS") = $0.value { return $0.col == 0 }
                return false
            })
            let cell = try XCTUnwrap(cells.first { $0.row == platform.row && $0.col == col })
            return "\(cell.value)"
        }
        XCTAssertEqual(try fleetCell(7), "int(0)", "no security report: 0 on the latest release")
        let folder = tmpDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{\"not\":\"a list\"}".utf8)
            .write(to: folder.appendingPathComponent("security.json"))
        for col in 7...9 {
            XCTAssertEqual(try fleetCell(col), "string(\"\u{2014}\")", "column \(col)")
        }
    }

    // MARK: - tvOS and visionOS

    /// An Apple TV is counted against the tvOS feed only: its row carries the fleet columns, and
    /// the iOS row does not take it (before, every mobile device counted against iOS).
    func testAnAppleTVCountsOnTheTVOSRowAndNotTheIOSRow() throws {
        let sofaDir = tmpDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofaDir, withIntermediateDirectories: true)
        for (name, dir) in [("ios", "sofa"), ("tvos", "sofa-captured"), ("visionos", "sofa-captured")] {
            try TestFixtures.copyFile(
                TestFixtures.dir("\(dir)/\(name)_data_feed.json"),
                to: sofaDir.appendingPathComponent("\(name)_data_feed.json"))
        }
        let listDir = tmpDir.appendingPathComponent("mobile-devices-list", isDirectory: true)
        try FileManager.default.createDirectory(at: listDir, withIntermediateDirectories: true)
        let rows = [("AppleTV14,1", "26.6.1"), ("AppleTV14,1", "26.5"),
                    ("RealityDevice14,1", "26.6.1"), ("iPhone15,4", "26.5")].enumerated().map {
            #"{"id":"\#($0.offset + 1)","hardware":{"modelIdentifier":"\#($0.element.0)"},"#
                + #""general":{"osVersion":"\#($0.element.1)","managed":true}}"#
        }
        try Data("[\(rows.joined(separator: ","))]".utf8).write(
            to: listDir.appendingPathComponent("mobile-devices-list_2026-10-02T120000000000.json"))

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: ReportConfig(), dataDir: tmpDir, workbook: workbook)
        try dashboard.writeOSCurrency()

        let cells = try XCTUnwrap(workbook.sheet(named: "OS Currency")).dedupedCells
        func figure(_ platform: String, _ family: String, col: Int) throws -> String {
            let name = try XCTUnwrap(cells.first {
                if case .string(let s) = $0.value { return $0.col == 1 && s == family }
                return false
            })
            XCTAssertEqual("\(try XCTUnwrap(cells.first { $0.row == name.row && $0.col == 0 }).value)",
                           "string(\"\(platform)\")")
            return "\(try XCTUnwrap(cells.first { $0.row == name.row && $0.col == col }).value)"
        }
        XCTAssertEqual(try figure("tvOS", "tvOS 26", col: 7), "int(1)")
        XCTAssertEqual(try figure("tvOS", "tvOS 26", col: 8), "int(1)")
        XCTAssertEqual(try figure("visionOS", "visionOS 26", col: 7), "int(1)")
    }

    /// An inventory row from a newer legacy `mobile-device-inventory-details` snapshot names no
    /// model, so the older list's row with its id says it is an Apple TV; the sheet counts it on
    /// the tvOS row as the Devices list and the Health Audit card do, and not on iOS.
    func testALegacyInventoryRowWithNoModelCountsWithItsListRow() throws {
        let sofaDir = tmpDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofaDir, withIntermediateDirectories: true)
        for (name, dir) in [("ios", "sofa"), ("tvos", "sofa-captured")] {
            try TestFixtures.copyFile(
                TestFixtures.dir("\(dir)/\(name)_data_feed.json"),
                to: sofaDir.appendingPathComponent("\(name)_data_feed.json"))
        }
        func write(_ kind: String, _ stamp: String, _ json: String) throws {
            let dir = tmpDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        try write("mobile-devices-list", "20261001T120000",
                  #"[{"id":"7","hardware":{"modelIdentifier":"AppleTV14,1"}}]"#)
        try write("mobile-device-inventory-details", "20261002T120000",
                  #"[{"mobileDeviceId":"7","deviceType":"iOS","#
                    + #""general":{"osVersion":"26.6.1","managed":true}}]"#)

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(config: ReportConfig(), dataDir: tmpDir, workbook: workbook)
        try dashboard.writeOSCurrency()
        let cells = try XCTUnwrap(workbook.sheet(named: "OS Currency")).dedupedCells
        func onLatest(_ family: String) throws -> String {
            let name = try XCTUnwrap(cells.first {
                if case .string(let s) = $0.value { return $0.col == 1 && s == family }
                return false
            })
            return "\(try XCTUnwrap(cells.first { $0.row == name.row && $0.col == 7 }).value)"
        }
        XCTAssertEqual(try onLatest("tvOS 26"), "int(1)")
        XCTAssertEqual(try onLatest("iOS 26"), "int(0)")
    }

    // MARK: - Helpers

    private func copyMacOSFixture() throws {
        let fixtureURL = TestFixtures.dir("sofa/macos_data_feed.json")
        let sofaDir = tmpDir.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofaDir, withIntermediateDirectories: true)
        let dest = sofaDir.appendingPathComponent("macos_data_feed.json")
        try TestFixtures.copyFile(fixtureURL, to: dest)
    }

    /// Write a minimal security snapshot containing macOS 13 devices (EOL).
    private func writeSecuritySnapshot() throws {
        let json = """
        [
          {"section": "summary", "data": {"total_devices": 110,
           "filevault_encrypted": 100, "sip_enabled": 105,
           "firewall_enabled": 108, "gatekeeper_enabled": 110}},
          {"section": "os_version", "os_version": "15.7.3", "count": 100, "pct": "90%"},
          {"section": "os_version", "os_version": "13.7.0", "count": 10, "pct": "9%"}
        ]
        """
        let dir = tmpDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("security_20260601T120000.json")
        try Data(json.utf8).write(to: file)
    }
}
