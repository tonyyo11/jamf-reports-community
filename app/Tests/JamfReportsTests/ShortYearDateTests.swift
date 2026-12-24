import XCTest
@testable import JamfReports

/// A `yyyy` formatter reads "13/01/26" as the year 13. No century is guessed: such a date is not
/// read by either date reader.
final class ShortYearDateTests: XCTestCase {

    func testNeitherReaderTakesADateWithAShortYear() {
        for text in ["13/01/26", "01/02/26", "1/2/26", "26-01-02", "26/1/2", "01.02.26",
                     "01/02/026", " 01/02/26", "01/02/26 10:30", "26-01-02T10:00:00Z",
                     "01 02 26", "01,02,26", "01 - 02 - 26", "01/02/6", "13-Jan-26", "13 January 26",
                     "Jan 13, 26", "\u{200E}01/02/26"] {
            XCTAssertNil(DateParser().parse(text), text)
            XCTAssertNil(DeviceInventoryService.parseDate(text), text)
        }
    }

    /// These stay "Unknown" in a date field: the run log does not call them two-digit years.
    func testATimeOrAVersionIsNotCountedAsAShortYear() {
        for text in ["10:30:45", "1.2.3", "14.6.1", "10.0.1.5"] {
            XCTAssertFalse(DeviceInventoryService.hasShortYear(text), text)
        }
    }

    func testAShortYearDateIsNotTakenForADayCount() {
        func days(_ contact: String) -> Int? {
            DeviceInventoryService.recordFromCompliance(
                ["name": "Mac-1", "last_contact": contact], source: "device-compliance"
            ).daysSinceContact
        }
        for contact in ["13 01 26", "13 Jan 26", "13 January 26"] {
            XCTAssertNil(days(contact), contact)
        }
        XCTAssertEqual(days("12 days"), 12)
        XCTAssertEqual(days("3 days ago"), 3)
    }

    func testAnExpiryIsReadWhereTheDayHasNoMidnightAndWithStraySpace() throws {
        func exception(_ expires: String) -> ConfigException {
            ConfigException(id: "EX-1", description: "d", signedOffBy: "A",
                            signedOffDate: "2026-01-01", expiresDate: expires)
        }
        let havana = try XCTUnwrap(TimeZone(identifier: "America/Havana"))
        XCTAssertNotNil(exception("2026-03-08").expiryDay(in: havana))
        XCTAssertFalse(exception(" 2099-01-02\n").hasUnreadExpiry)
        XCTAssertTrue(exception("2099-01-02 05").hasUnreadExpiry)
    }

    private func exceptionRow(_ expires: String?, now: Date = Date()) throws -> String {
        let line = expires.map { "\n    expires_date: \"\($0)\"" } ?? ""
        let config = try ConfigLoader.loadFromString("""
        exceptions:
          - id: "EX-1"
            description: "d"
            signed_off_by: "A"
            signed_off_date: "2026-01-01"\(line)
        """)
        var report = HtmlReport(config: config, dataDir: URL(fileURLWithPath: "/tmp/nonexistent"))
        report.now = now
        let html = report.buildExceptionList().html
        XCTAssertTrue(html.contains("EX-1"), "the row is never dropped")
        return html
    }

    /// A time zone's four digits are not the year: a one-digit day after a two-digit year
    /// read as the year 26.
    func testAOneDigitDayDoesNotLetATwoDigitYearThrough() {
        for text in ["26-01-2T10:00:00+0000", "26/01/2T10:00:00+0000", "1/2/26", "1/12/26"] {
            XCTAssertNil(DateParser().parse(text), text)
            XCTAssertNil(DeviceInventoryService.parseDate(text), text)
        }
        XCTAssertNotNil(DeviceInventoryService.parseDate("01/13/2026 10:00"))
        XCTAssertNotNil(DateParser().parse("2026-01-2T10:00:00+0000"))
    }

    /// The day an exception expires is its last day in force.
    func testAnExceptionExpiringTodayIsStillInForce() throws {
        // Late in the day: an expiry is read at noon, so only the day itself may count.
        let late = try XCTUnwrap(Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2020, month: 6, day: 15, hour: 23)))
        XCTAssertFalse(try exceptionRow("2020-06-15", now: late).contains("Expired</span>"))
        XCTAssertTrue(try exceptionRow("2000-01-01").contains("Expired</span>"))
    }

    /// What was typed reaches the report as text, never as markup.
    func testAnExceptionExpiryIsShownAndEscaped() throws {
        let hostile = try exceptionRow("<b>soon</b>")
        XCTAssertTrue(hostile.contains("Not valid</span> &lt;b&gt;soon&lt;"), hostile)
        XCTAssertFalse(hostile.contains("<b>soon"))
        XCTAssertTrue(try exceptionRow("2099-01-02").contains("<td>2099-01-02</td>"))
    }

    /// Unmarked, an unread expiry reads as a waiver that is in force, and for good.
    func testAnExceptionExpiryThatCannotBeReadIsMarkedNotValid() throws {
        for typed in ["26-01-02", "13/01/26", "12/31/2099", "2099-13-45"] {
            let html = try exceptionRow(typed)
            XCTAssertTrue(html.contains("Not valid</span> \(typed)"), typed)
            XCTAssertTrue(html.contains("class=\"exception-expired\""), typed)
        }
        for typed in ["2099-01-02", nil] {
            let html = try exceptionRow(typed)
            XCTAssertFalse(html.contains("Not valid"), "\(typed ?? "no expiry")")
            XCTAssertFalse(html.contains("class=\"exception-expired\""))
        }
    }

    func testFourDigitYearsReadAsBefore() {
        for text in ["2026-01-13", "2026-01-13 10:30:00", "01/13/2026", "01/13/2026 10:30",
                     "2026-01-13T10:30:00Z", "2015-02-17T21:33:23.712Z", "0001-01-01"] {
            XCTAssertNotNil(DateParser().parse(text), text)
        }
    }
}
