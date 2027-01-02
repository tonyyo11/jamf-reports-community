import XCTest
@testable import JamfReports

final class ManagementSettingsSheetTests: XCTestCase {

    private func dataDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-settings-sheet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func texts(_ sheet: Worksheet) -> [Int: [Int: String]] {
        sheet.cells.reduce(into: [:]) { result, cell in
            if case .string(let text) = cell.value { result[cell.row, default: [:]][cell.col] = text }
        }
    }

    func testEachGroupHasItsValuesAndLastChange() throws {
        let dir = try dataDir()
        // Local noon, so the printed day holds in every time zone.
        let noon = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2027, month: 4, day: 10, hour: 12)))
        let history = [["date": ISO8601Time.string(noon)]]
        try ManagementSettingsTests.land(
            try ManagementSettingsTests.reduced(.sso, history: history), kind: "sso-settings",
            in: dir, stamp: "20261201T080000")
        try ManagementSettingsTests.land(
            try ManagementSettingsTests.reduced(.logRetention), kind: "log-flushing", in: dir,
            stamp: "20261201T080000")
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook)
            .writeManagementSettings()
        let rows = texts(try XCTUnwrap(workbook.sheet(named: "Management Settings")))
        let all = rows.values.flatMap(\.values)
        XCTAssertTrue(all.contains("SSO"))
        XCTAssertTrue(all.contains("SSO bypass allowed"))
        XCTAssertTrue(all.contains("2027-04-10"))
        XCTAssertTrue(all.contains("Log retention"))
        XCTAssertTrue(all.contains("No change history for this group"))
        XCTAssertTrue(all.contains("Runs at 01:00"))
        XCTAssertFalse(all.contains("Check-in"), "a group never collected has no section")
        XCTAssertEqual(rows.values.filter { $0[0] == "Setting" }.count, 2)
    }

    /// Report generation runs the writer inside `Localization.english`, so the tab reads English
    /// whatever the app's language, a pseudo-localized run included.
    func testRestrictedSoftwareHasItsOwnSectionWithItsRecordCount() throws {
        let dir = try dataDir()
        try ManagementSettingsTests.land(
            try ManagementSettingsTests.reduced(.restrictedSoftware),
            kind: "restricted-software", in: dir, stamp: "20261201T080000")
        let workbook = Workbook()
        try Localization.english {
            try CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook)
                .writeManagementSettings()
        }
        let rows = texts(try XCTUnwrap(workbook.sheet(named: "Management Settings")))
        let all = rows.values.flatMap(\.values)
        XCTAssertTrue(all.contains("Restricted software"))
        XCTAssertTrue(all.contains("Records"))
        XCTAssertTrue(all.contains("2 records"))
        XCTAssertTrue(all.contains("No change history for this group"))
        XCTAssertFalse(all.contains { $0.contains("Example Restricted") }, "no record name")
    }

    func testTheTabIsSkippedWhenNoGroupWasCollected() throws {
        XCTAssertThrowsError(try CoreDashboard(
            config: ReportConfig(), dataDir: try dataDir(), workbook: Workbook())
            .writeManagementSettings())
    }
}
