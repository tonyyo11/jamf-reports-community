import XCTest
@testable import JamfReports

/// The dates the GUI prints follow the Mac's region (order, month name, 12 or 24 hour clock).
/// Every test injects the locale and zone, so none reads this Mac's.
@MainActor
final class ScreenDateRegionTests: XCTestCase {

    /// 22 December 2026 14:05 UTC.
    private let moment = Date(timeIntervalSince1970: 1_797_948_300)
    private let utc = TimeZone(identifier: "UTC")!

    /// ICU releases differ on two glue details, so both are folded: a narrow no-break space
    /// before "PM" (ICU 72 and later) and "at" or a comma between the day and the time.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: " at ", with: ", ")
            .replacingOccurrences(of: " um ", with: ", ")
    }

    func testDateAndTimeFollowTheRegion() {
        func shown(_ id: String) -> String {
            plain(FileDisplay.date(moment, locale: Locale(identifier: id), timeZone: utc))
        }
        XCTAssertEqual(shown("en_GB"), "22 Dec 2026, 14:05")
        XCTAssertEqual(shown("en_US"), "Dec 22, 2026, 2:05 PM")
        XCTAssertEqual(shown("de_DE"), "22. Dez. 2026, 14:05")
    }

    /// The Mac's region speaks, not English: French month names reach the screen.
    func testAFrenchRegionPrintsFrenchMonthNames() {
        let text = plain(FileDisplay.date(
            moment, locale: Locale(identifier: "fr_FR"), timeZone: utc))
        XCTAssertTrue(text.contains("d\u{E9}c."), text)
        XCTAssertFalse(text.contains("Dec"), text)
        XCTAssertTrue(text.contains("14:05"), text)
    }

    /// Day before month, to the character: a formatter change cannot swap them without a failure.
    /// The second form is the one other macOS releases' region data may print.
    func testAFrenchTableCellPrintsTheDayBeforeTheMonth() {
        let fifthOfMarch = Date(timeIntervalSince1970: 1_772_701_620)  // 2026-03-05 09:07 UTC
        let text = plain(FileDisplay.shortDate(
            fifthOfMarch, locale: Locale(identifier: "fr_FR"), timeZone: utc))
        XCTAssertTrue(["5 mars \u{E0} 09:07", "5 mars, 09:07"].contains(text), text)
    }

    /// The screens call the one-argument forms: they are the Mac's region and zone, nothing fixed.
    /// A test cannot change the Mac's region, so the source says it.
    func testTheOneArgumentFormsUseTheMacsRegionAndZone() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Services/ReportLibrary.swift"),
            encoding: .utf8)
        let macs = "locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)"
        XCTAssertEqual(source.components(separatedBy: macs).count - 1, 2)
        XCTAssertEqual(
            FileDisplay.date(moment),
            FileDisplay.date(moment, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent))
        XCTAssertEqual(
            FileDisplay.shortDate(moment),
            FileDisplay.shortDate(
                moment, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent))
    }

    /// A backup's row shows the table form, and Protect shows an old date as the region's day.
    func testBackupAndProtectCellsKeepTheirForms() throws {
        let backup = BackupRecord(
            name: "n", label: "l", created: moment, sizeBytes: 1, fileCount: 1,
            url: URL(fileURLWithPath: "/tmp/nonexistent"))
        XCTAssertEqual(backup.createdLabel, FileDisplay.shortDate(moment))
        // Local noon: the day is shown in the Mac's zone.
        let noon = try XCTUnwrap(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 22, hour: 12)))
        let shown = ProtectView.createdText(
            noon, now: noon.addingTimeInterval(90 * 86_400),
            locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(shown, "22.12.2026")
    }

    func testDateAndShortDatePrintInTheCallersZone() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let british = Locale(identifier: "en_GB")
        XCTAssertEqual(
            plain(FileDisplay.date(moment, locale: british, timeZone: tokyo)),
            "22 Dec 2026, 23:05")
        XCTAssertEqual(
            plain(FileDisplay.shortDate(moment, locale: british, timeZone: tokyo)),
            "22 Dec, 23:05")
    }

    func testAnUnreadableDateIsADashNotADayInYearOne() {
        XCTAssertEqual(FileDisplay.date(.distantPast), "—")
        XCTAssertEqual(FileDisplay.day(.distantPast), "—")
        XCTAssertEqual(FileDisplay.shortDate(.distantPast), "—")
    }

    func testDayFollowsTheRegion() {
        func shown(_ id: String) -> String {
            FileDisplay.day(moment, locale: Locale(identifier: id), timeZone: utc)
        }
        XCTAssertEqual(shown("en_GB"), "22/12/2026")
        XCTAssertEqual(shown("en_US"), "12/22/2026")
        XCTAssertEqual(shown("de_DE"), "22.12.2026")
    }

    func testShortDateKeepsNoYearAndFollowsTheRegion() {
        func shown(_ id: String) -> String {
            plain(FileDisplay.shortDate(moment, locale: Locale(identifier: id), timeZone: utc))
        }
        XCTAssertEqual(shown("en_GB"), "22 Dec, 14:05")
        XCTAssertEqual(shown("en_US"), "Dec 22, 2:05 PM")
        XCTAssertEqual(shown("de_DE"), "22. Dez., 14:05")
    }

    /// The zone moves the printed day: the same moment is the 23rd in Tokyo.
    func testTheZoneIsTheCallersNotTheMachines() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let text = FileDisplay.day(moment, locale: Locale(identifier: "en_GB"), timeZone: tokyo)
        XCTAssertEqual(text, "22/12/2026", "14:05 UTC is 23:05 on the 22nd in Tokyo")
        let later = moment.addingTimeInterval(3600)
        XCTAssertEqual(
            FileDisplay.day(later, locale: Locale(identifier: "en_GB"), timeZone: tokyo),
            "23/12/2026")
    }

    /// The exported chart image is output, not a screen: its day stays year-month-day.
    func testTheExportedChartImageKeepsAFixedDay() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let later = moment.addingTimeInterval(3_600)
        XCTAssertEqual(BarChartExportView.exportDay(later, timeZone: utc), "2026-12-22")
        XCTAssertEqual(BarChartExportView.exportDay(later, timeZone: tokyo), "2026-12-23")
    }
}
