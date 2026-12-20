import XCTest
@testable import JamfReports

/// A summary day (`yyyy-MM-dd`) has one calculator, `SummaryJSONParser.dateFormatter`: the
/// writer of the days the computers list alone placed prints with it and `isDay` checks with it.
/// Each test sets the process's zone and puts it back, as `SOFAReleaseDayZoneTests` does.
final class SummaryDayZoneTests: XCTestCase {

    private var savedZone: TimeZone!

    override func setUp() {
        super.setUp()
        savedZone = NSTimeZone.default
    }

    /// Setting the formatter's zone to nil makes it follow the process's zone again, as the
    /// app's own formatter does (`testResettingTheFormatterZoneMakesItFollowTheProcessZone`).
    override func tearDown() {
        NSTimeZone.default = savedZone
        SummaryJSONParser.dateFormatter.timeZone = nil
        super.tearDown()
    }

    func testResettingTheFormatterZoneMakesItFollowTheProcessZone() throws {
        SummaryJSONParser.dateFormatter.timeZone = try XCTUnwrap(
            TimeZone(identifier: "Pacific/Auckland"))
        SummaryJSONParser.dateFormatter.timeZone = nil
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        XCTAssertEqual(SummaryJSONParser.dateFormatter.timeZone.identifier, "Pacific/Honolulu")
    }

    private let on = FleetScope(excludesUnmanaged: true)

    private var placedByTheListAlone: ComputerSnapshot {
        ComputerSnapshot(rows: [], keys: on.unmanagedKeys(computers: [], compliance: nil))
    }

    /// Real zones whose clocks skip 00:00 on a day, with that day: it has no local midnight.
    private static let zonesWithoutMidnight = [
        ("America/Havana", 2026, 3, 8), ("America/Sao_Paulo", 2018, 11, 4),
        ("Asia/Beirut", 2026, 3, 29), ("America/Santiago", 2026, 9, 6),
        ("Africa/Cairo", 2026, 4, 24), ("Atlantic/Azores", 2026, 3, 29),
    ]

    func testADayWithNoLocalMidnightIsADayTheCheckAccepts() throws {
        for (name, year, month, day) in Self.zonesWithoutMidnight {
            let zone = try XCTUnwrap(TimeZone(identifier: name))
            NSTimeZone.default = zone
            SummaryJSONParser.dateFormatter.timeZone = zone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let noon = try XCTUnwrap(calendar.date(from: DateComponents(
                year: year, month: month, day: day, hour: 12)))
            XCTAssertEqual(calendar.component(.hour, from: calendar.startOfDay(for: noon)), 1,
                           "\(name): the day starts at 01:00, so it has no midnight")

            let written = SnapshotFleetDrift.daysPlacedByRowsAlone(
                [(noon, placedByTheListAlone)], scope: on)
            XCTAssertEqual(written, [String(format: "%04d-%02d-%02d", year, month, day)], name)
            XCTAssertTrue(written.allSatisfy(ComputerChanges.isDay), "\(name): \(written)")
        }
    }

    /// A day the writer prints is the day of the part's own stamp, in each of those zones, also
    /// for a stamp inside the hour the day skipped (a Mac in another zone wrote it).
    func testAStampDayIsTheDayWrittenInAZoneWithNoMidnight() throws {
        for (name, year, month, day) in Self.zonesWithoutMidnight {
            let zone = try XCTUnwrap(TimeZone(identifier: name))
            NSTimeZone.default = zone
            SummaryJSONParser.dateFormatter.timeZone = zone
            let text = String(format: "%04d-%02d-%02d", year, month, day)
            for time in ["003000", "120000"] {
                let stamp = String(format: "%04d%02d%02dT", year, month, day) + time
                XCTAssertEqual(FleetChangeSummary.day(ofStamp: stamp), text, "\(name) \(stamp)")
                var part = ComputerChanges(
                    currentStamp: stamp, baselineStamp: stamp, currentCount: 1, priorCount: 1)
                part.scope = RecordedFleetScope.unmanagedOut
                part.unkeyedDays = [text]
                XCTAssertTrue(part.isValid, "\(name) \(stamp)")
                let card = OverviewChanges(
                    day: text, computers: part, benchmarks: nil, patch: nil, agents: [])
                XCTAssertEqual(card.computersSince, text, "\(name) \(stamp): the caption's day")
            }
        }
    }

    /// The writer prints the day the shared formatter prints for a date, not one from a
    /// formatter of its own: with the two set to different zones they would name different days.
    func testTheWriterPrintsTheDayTheSharedFormatterPrints() throws {
        let honolulu = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        let auckland = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))
        NSTimeZone.default = honolulu
        SummaryJSONParser.dateFormatter.timeZone = auckland
        // 2026-03-08 20:00 UTC: the 8th in Honolulu, the 9th in Auckland.
        let date = Date(timeIntervalSince1970: 1_773_000_000)
        let own = DateFormatter()
        own.locale = Locale(identifier: "en_US_POSIX")
        own.dateFormat = "yyyy-MM-dd"
        own.timeZone = honolulu
        XCTAssertEqual(own.string(from: date), "2026-03-08")
        XCTAssertEqual(SummaryJSONParser.dateFormatter.string(from: date), "2026-03-09")

        let written = SnapshotFleetDrift.daysPlacedByRowsAlone(
            [(date, placedByTheListAlone)], scope: on)
        XCTAssertEqual(written, ["2026-03-09"])
    }
}
