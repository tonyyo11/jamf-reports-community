import XCTest
@testable import JamfReports

/// Opt-in count for the P1-7b gate: how many runs of days each figure is missing from the
/// newest 90 summaries of a folder. Prints the count per figure and nothing else (no values).
///
///     JRC_RUN_COUNT_DIR=<summaries folder> swift test --filter UnrecordedRunCount
///
/// `parseDirectory` stops before the profile-based patch and stale steps and the mobile
/// backfill, so the counts for `patch`, `stale` and the mobile figures are an upper bound.
final class UnrecordedRunCountTests: XCTestCase {

    /// The gate of spec 1.6: no figure over this many runs in the window.
    private let gate = 3
    private let window = 90

    func testPrintRunCountsPerFigure() throws {
        guard let path = ProcessInfo.processInfo.environment["JRC_RUN_COUNT_DIR"], !path.isEmpty
        else { throw XCTSkip("JRC_RUN_COUNT_DIR is unset") }
        let all = SummaryJSONParser.parseDirectory(URL(fileURLWithPath: path, isDirectory: true))
        try XCTSkipIf(all.isEmpty, "no summaries in the folder")
        let summaries = Array(all.sorted { $0.date < $1.date }.suffix(window))
        let gaps = UnrecordedRunCounter.gaps(in: summaries)
        // The band trend reads baselines, not summaries; agents come from the config.
        let figures = TrendSeries.Metric.allCases.filter { $0 != .mscpBandTrend }
            + TrendPlatforms.ordered(summaries).filter { $0.key != TrendPlatforms.macKey }
            .flatMap { platform in
                TrendSeries.MobileFigure.allCases.map {
                    TrendSeries.Metric.mobilePlatform(platform.key, $0)
                }
            }
        var over = 0
        print("run counts, newest \(summaries.count) summaries, \(gaps.count) no-snapshot spans")
        for metric in figures {
            let count = UnrecordedRunCounter.unrecordedRuns(of: metric, in: summaries, gaps: gaps)
                .count
            print("  \(metric.rawValue): \(count)")
            if count > gate { over += 1 }
        }
        print("figures over \(gate) runs: \(over)")
    }
}
