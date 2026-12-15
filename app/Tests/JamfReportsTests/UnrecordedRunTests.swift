import XCTest
@testable import JamfReports

/// Spec 1.6's run counter (P1-7a): where a figure is missing from summaries that exist, after
/// the day it was first recorded.
final class UnrecordedRunTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private static func iso(_ day: Int) -> String { String(format: "2026-11-%02d", day + 1) }

    /// The day's Date as the store reads it, so the expected runs are written in offsets.
    private func at(_ day: Int) -> Date {
        DailySummary(
            date: Self.iso(day), totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli").parsedDate
    }

    private func devices(_ word: String, _ count: Int, passcode: Bool? = true)
        -> [MobileSummary.Device] {
        (0..<count).map { _ in
            MobileSummary.Device(managed: true, passcodeCompliant: passcode, platform: word)
        }
    }

    private func mobile(_ devices: [MobileSummary.Device], platforms: Bool = true)
        -> MobileSummary? {
        var block = MobileSummary.build(devices, latestByFeed: [:], staleDays: 30, now: now)
        if !platforms { block?.platforms = nil }
        return block
    }

    /// One summary on `day`; FileVault is the Mac figure under test.
    private func day(
        _ day: Int, fileVault: Double? = 90, mobile: MobileSummary? = nil
    ) -> DailySummary {
        DailySummary(
            date: Self.iso(day), totalDevices: 10, fileVaultPct: fileVault, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: mobile?.managed, mobile: mobile)
    }

    /// Daily summaries 0..<count, FileVault absent on `missing`.
    private func history(_ count: Int, missing: Set<Int>) -> [DailySummary] {
        (0..<count).map { day($0, fileVault: missing.contains($0) ? nil : 90) }
    }

    private func runs(
        _ summaries: [DailySummary], of metric: TrendSeries.Metric = .fileVault
    ) -> [UnrecordedRun] {
        UnrecordedRunCounter.unrecordedRuns(
            of: metric, in: summaries, gaps: UnrecordedRunCounter.gaps(in: summaries))
    }

    // MARK: - Run endpoints

    func testRunEndpointsOnBetweenAndSince() {
        let found = runs(history(10, missing: [3, 5, 6, 8, 9]))
        XCTAssertEqual(found, [
            UnrecordedRun(kind: .notRecorded, from: at(3), to: at(3)),
            UnrecordedRun(kind: .notRecorded, from: at(5), to: at(6)),
            UnrecordedRun(kind: .notRecorded, from: at(8), to: nil),
        ])
    }

    func testARunIsCutByASummaryGap() {
        // Summaries on days 0-3 and 10-12: the 7-day hole between days 3 and 10 is no
        // summary at all, so the missing days 3, 10 and 11 are two runs.
        let summaries = [0, 1, 2, 3, 10, 11, 12].map {
            day($0, fileVault: [3, 10, 11].contains($0) ? nil : 90)
        }
        XCTAssertEqual(UnrecordedRunCounter.gaps(in: summaries).count, 1)
        XCTAssertEqual(runs(summaries), [
            UnrecordedRun(kind: .notRecorded, from: at(3), to: at(3)),
            UnrecordedRun(kind: .notRecorded, from: at(10), to: at(11)),
        ])
    }

    func testEarlyIslandCase() {
        // Recorded days 0-1, a stretch without it, then recorded again: the stretch is a run
        // although the island is the figure's first recorded stretch.
        XCTAssertEqual(runs(history(10, missing: [2, 3, 4, 5])), [
            UnrecordedRun(kind: .notRecorded, from: at(2), to: at(5))])
    }

    func testALeadingRunIsNoRun() {
        XCTAssertEqual(runs(history(10, missing: [0, 1, 2])), [])
        XCTAssertEqual(runs(history(10, missing: Set(0..<10))), [], "never recorded")
    }

    func testTwoSummariesOnOneDateInsideARecordedStretch() {
        var summaries = history(10, missing: [])
        summaries.insert(day(5, fileVault: nil), at: 5)
        XCTAssertEqual(summaries.filter { $0.date == Self.iso(5) }.count, 2)
        XCTAssertEqual(runs(summaries), [], "one summary of the date carries it")
        // Both lacking it: one date, one run.
        var lacking = history(10, missing: [5])
        lacking.insert(day(5, fileVault: nil), at: 5)
        XCTAssertEqual(runs(lacking), [UnrecordedRun(kind: .notRecorded, from: at(5), to: at(5))])
    }

    // MARK: - Kinds

    func testKindsNotRecordedAndNoDevices() {
        let ipad = TrendSeries.Metric.mobilePlatform("iPadOS", .passcode)
        let both = devices("iPadOS", 2) + devices("iOS", 2)
        let summaries = [
            day(0, mobile: mobile(both)),
            day(1, mobile: mobile(devices("iOS", 2))),               // platforms, no iPadOS entry
            day(2),                                                  // no mobile block
            day(3, mobile: mobile(both, platforms: false)),          // platforms nil
            day(4, mobile: mobile(devices("iPadOS", 2, passcode: nil) + devices("iOS", 2))),
            day(5, mobile: mobile(both)),
            day(6, mobile: mobile(devices("iOS", 2))),               // newest, no iPadOS
        ]
        XCTAssertEqual(runs(summaries, of: ipad), [
            UnrecordedRun(kind: .noDevices, from: at(1), to: at(1)),
            UnrecordedRun(kind: .notRecorded, from: at(2), to: at(4)),
            UnrecordedRun(kind: .noDevices, from: at(6), to: nil),
        ])
        // The all-mobile line cannot tell the two apart: always notRecorded.
        XCTAssertEqual(runs(summaries, of: .mobilePasscode), [
            UnrecordedRun(kind: .notRecorded, from: at(2), to: at(2))])
    }

    // MARK: - Gaps

    func testGapSpansWithAnExplicitLimit() {
        let dates = [0, 1, 2, 9, 10].map(at)
        let day: TimeInterval = 86_400
        XCTAssertEqual(UnrecordedRunCounter.gapSpans(dates, limit: 3 * day).map(\.from), [at(2)])
        XCTAssertEqual(UnrecordedRunCounter.gapSpans(dates, limit: 10 * day).count, 0)
        XCTAssertEqual(UnrecordedRunCounter.gapSpans(dates, limit: 0.5 * day).count, 4)
    }

    func testSpansAtTheViewsOwnLimitMatchLineGaps() {
        for offsets in [[0, 1, 2, 3, 4, 5, 6, 7, 21, 22, 23], [0, 7, 14, 21, 35, 42], [0, 1, 2]] {
            let dates = offsets.map(at)
            let mine = UnrecordedRunCounter.gapLimit(dates)
                .map { UnrecordedRunCounter.gapSpans(dates, limit: $0) } ?? []
            let views = TrendsView.lineGaps(dates)
            XCTAssertEqual(mine.map(\.from), views.map(\.from), "\(offsets)")
            XCTAssertEqual(mine.map(\.to), views.map(\.to), "\(offsets)")
        }
        XCTAssertNil(UnrecordedRunCounter.gapLimit([at(0)]))
    }

    func testGapsAreOverDistinctDates() {
        // Weekly summaries, each written twice. Over distinct dates the cadence is a week and
        // nothing is a gap; counting the duplicates puts a zero in the median and every week
        // would read as a hole.
        let summaries = [0, 7, 14, 21, 28].flatMap { [day($0), day($0)] }
        XCTAssertEqual(UnrecordedRunCounter.gaps(in: summaries).count, 0)
    }
}
