import XCTest
@testable import JamfReports

/// `DailySummary.activeDeviceCount`: the Macs in contact within the recorded threshold when the
/// day's ages can say, and every Mac that was not stale when they cannot.
final class ActiveDeviceCountTests: XCTestCase {
    private var ages: StaleAgeCounts { .tenMacs }

    private func day(
        stale: Int? = 4, total: Int = 10, rule recorded: StaleRule? = StaleRule(days: 30),
        ages: StaleAgeCounts?
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-01", totalDevices: total, fileVaultPct: nil, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", staleRule: recorded.map(RecordedStaleRule.init), staleAges: ages)
    }

    func testADayWithItsAgesCountsTheMacsInContactAndNamesTheRest() {
        let summary = day(ages: ages)
        XCTAssertEqual(summary.activeDeviceCount, 3)
        XCTAssertEqual(summary.activeDefinition, .dated)
        XCTAssertEqual(summary.unagedMacs, 3)
        XCTAssertEqual(summary.staleCount, 4)
        XCTAssertEqual((summary.activeDeviceCount ?? 0) + (summary.staleCount ?? 0)
            + (summary.unagedMacs ?? 0), summary.totalDevices)
    }

    func testADayWrittenBeforeTheVerdictKeepsEveryMacThatWasNotStale() {
        let summary = day(ages: ages.withoutActivity)
        XCTAssertEqual(summary.activeDeviceCount, 6)
        XCTAssertEqual(summary.activeDefinition, .notStale)
        XCTAssertNil(summary.unagedMacs, "a day that cannot say shows nothing, not 0")
        XCTAssertEqual(day(ages: nil).activeDeviceCount, 6)
        XCTAssertEqual(day(rule: nil, ages: ages).activeDefinition, .notStale)
    }

    func testNoStaleCountIsNoActiveCount() {
        let summary = day(stale: nil, ages: ages)
        XCTAssertNil(summary.activeDeviceCount)
        XCTAssertNil(summary.unagedMacs)
    }

    func testAgesThatDisagreeWithTheRecordedCountAreNotTrusted() {
        // A damaged day bucket would otherwise read as an empty fleet with nothing in contact.
        let summary = day(stale: 5, ages: ages)
        XCTAssertEqual(summary.activeDefinition, .notStale)
        XCTAssertEqual(summary.activeDeviceCount, 5)
    }

    /// A peer's damaged day must not chart more active Macs than the fleet has.
    func testAnActiveCountAboveTheFleetIsNotTrusted() throws {
        let huge = try JSONDecoder().decode(StaleAgeCounts.self, from: Data("""
            {"days": {"3": 1000000}, "older": 0, "flagged": 0, "future": 0, "undated": 0,
             "binaryMissing": {}}
            """.utf8))
        let summary = day(stale: 0, total: 10, ages: huge)
        XCTAssertEqual(summary.activeDefinition, .notStale)
        XCTAssertEqual(summary.activeDeviceCount, 10)
    }

    func testTheOldDefinitionIsClampedAtZero() {
        XCTAssertEqual(day(stale: 12, total: 10, ages: nil).activeDeviceCount, 0)
    }

    func testClearingTheActivityLeavesEveryStaleFigureAlone() throws {
        let summary = day(ages: ages)
        let older = summary.withoutActivity()
        XCTAssertEqual(older.staleCount, summary.staleCount)
        XCTAssertEqual(older.staleRule, summary.staleRule)
        let kept = try XCTUnwrap(older.staleAges)
        let before = try XCTUnwrap(summary.staleAges)
        XCTAssertEqual(kept.count(atDays: 30), before.count(atDays: 30))
        XCTAssertEqual(kept.total, before.total)
        XCTAssertNil(kept.active(atDays: 30))
        XCTAssertEqual(older.withoutActivity().staleAges, older.staleAges)
    }
}

extension StaleAgeCounts {
    /// Ten Macs at 30 days: 3 active (0, 5 and 30 days), 4 stale (31, 90, never, flagged),
    /// 3 unaged (a future date, no date, and a 3-day contact with no Jamf binary).
    static var tenMacs: StaleAgeCounts {
        StaleAgeCounts(measured: [
            (.days(0), false, false), (.days(5), false, false), (.days(30), false, false),
            (.days(31), false, false), (.days(90), false, false), (.never, false, false),
            (nil, true, false), (.days(-2), false, false), (nil, false, false),
            (.days(3), false, true),
        ])
    }
}
