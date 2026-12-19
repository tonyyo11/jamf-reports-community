import XCTest

@testable import JamfReports

/// The work the grouped Trends picker's body does on each pass, over a one-year history: the
/// offer (`TrendMetricGroups.pickerOffer`, its filter and grouping) and each offered pill's
/// `points(metric:)` and `changeSeries`. Median of 20 runs after 3 warm-ups, against the 16 ms
/// host budget. The first pass after a load (a fresh store each) is printed, not asserted: the
/// store keeps its answers until the history changes, so only the repeat passes are per-redraw.
/// The first demo platform read is timed once, cold. None of it times SwiftUI's own layout.
/// Run it optimized for a real figure: `JRC_TREND_TIMING=1 swift test --scratch-path
/// .build/opt -Xswiftc -O --filter TrendPickerTimingTests`.
@MainActor
final class TrendPickerTimingTests: XCTestCase {
    typealias Metric = TrendSeries.Metric

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["JRC_TREND_TIMING"] == "1", "timing is opt-in")
    }

    private static func seconds(_ elapsed: Duration) -> Double {
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// Median seconds of `work` over 20 runs after 3 warm-ups.
    private func median(_ work: () -> Void) -> Double {
        for _ in 0..<3 { work() }
        let clock = ContinuousClock()
        let runs = (0..<20).map { _ in Self.seconds(clock.measure(work)) }.sorted()
        return (runs[9] + runs[10]) / 2
    }

    /// The first read builds the demo platform lists, on the main actor, inside a view body.
    /// A cold read happens once per process, so this runs first (XCTest orders by name) and
    /// is not repeated. The demo series every demo screen shares are built beforehand: only
    /// what the platform list adds is timed.
    func testAFirstDemoPlatformReadIsUnderOneFrame() {
        _ = DemoData.trends(for: DemoData.org.profile)
        let seconds = Self.seconds(ContinuousClock().measure {
            _ = DemoData.platforms(for: DemoData.org.profile)
        })
        print(String(format: "first demo platform read (cold, ms): %.3f", seconds * 1000))
        XCTAssertLessThan(
            seconds, 0.016, "over the 16 ms budget; build the lists off the main actor")
    }

    /// The view's `pickerOffer` and each pill's reads, over `store` as the live source.
    private func pickerPass(_ store: TrendStore) {
        let candidates = Metric.allCases + Metric.mobileMetrics + Metric.protectMetrics
            + Metric.securityCloudMetrics + Metric.serverHealthMetrics + Metric.deploymentMetrics
            + Metric.managementMetrics
        let offer = TrendMetricGroups.pickerOffer(
            demoMode: false, demoPlatforms: [], livePlatforms: store.platforms,
            available: candidates,
            offer: { metrics in
                TrendMetricOffer.offered(
                    candidates: metrics, demoMode: false, isSchool: false,
                    storeOffers: { store.offers($0) }, hasMSCPBandHistory: false,
                    hasPoints: { !store.points(metric: $0).isEmpty })
            })
        _ = offer.groups
        for metric in offer.metrics {
            let series = store.points(metric: metric)
            _ = TrendsHeroModel.changeSeries(for: metric, series, store: store, demoMode: false)
        }
    }

    func testPickerBodyWorkOverAYearStaysUnderOneFrame() {
        let history = TrendFixtureHistory.summaries(days: 365)
        let clock = ContinuousClock()
        let first = (0..<20).map { _ -> Double in
            let fresh = TrendStore(summaries: history, range: .all)
            return Self.seconds(clock.measure { pickerPass(fresh) })
        }.sorted()
        let store = TrendStore(summaries: history, range: .all)
        XCTAssertEqual(store.summaryCount, 365)
        let repeatPass = median { pickerPass(store) }
        print(String(
            format: "trend picker body work, 365 days (ms): first pass after a load %.3f, "
                + "repeat pass %.3f",
            (first[9] + first[10]) / 2 * 1000, repeatPass * 1000))
        XCTAssertLessThan(repeatPass, 0.016, "over the 16 ms budget")
    }
}
