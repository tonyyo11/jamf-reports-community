import XCTest
@testable import JamfReports

/// The Trends tab's offered metrics, for a live, a demo, a School and a mobile-only workspace.
@MainActor
final class TrendMetricOfferTests: XCTestCase {
    private func offered(
        _ candidates: [TrendSeries.Metric], demoMode: Bool = false, isSchool: Bool = false,
        storeOffers: Set<TrendSeries.Metric> = [], bands: Bool = false,
        points: Set<TrendSeries.Metric> = []
    ) -> [TrendSeries.Metric] {
        TrendMetricOffer.offered(
            candidates: candidates, demoMode: demoMode, isSchool: isSchool,
            storeOffers: { storeOffers.contains($0) }, hasMSCPBandHistory: bands,
            hasPoints: { points.contains($0) })
    }

    private let mac: [TrendSeries.Metric] = [.stability, .mscpBandTrend, .securityScore, .stale,
                                             .osCurrent, .fileVault]

    func testLiveOffersWhatTheStoreOffersWithBandsAndScoreOnlyWhereTheyExist() {
        let all = Set(mac)
        XCTAssertEqual(offered(mac, storeOffers: all, points: [.stale, .osCurrent]),
                       [.stability, .stale, .osCurrent, .fileVault])
        XCTAssertEqual(offered(mac, storeOffers: all, bands: true, points: [.securityScore]),
                       [.stability, .mscpBandTrend, .securityScore, .stale, .osCurrent, .fileVault])
        XCTAssertEqual(offered(mac, storeOffers: [.fileVault], bands: true), [.fileVault])
    }

    /// The demo fleet shows its bands without live history; a device-type metric shows where
    /// the demo series has points, whatever the store offers.
    func testDemoOffersItsOwnSeries() {
        let candidates = mac + [.mobileManaged]
        XCTAssertEqual(offered(candidates, demoMode: true, points: [.securityScore]),
                       [.stability, .mscpBandTrend, .securityScore, .stale, .osCurrent, .fileVault])
        XCTAssertEqual(offered(candidates, demoMode: true, storeOffers: [.mobileManaged],
                               points: [.mobileManaged]).last, .mobileManaged)
        XCTAssertFalse(offered(candidates, demoMode: true, storeOffers: [.mobileManaged])
            .contains(.mobileManaged))
    }

    /// School records stale and OS currency only for Macs.
    func testSchoolDropsStaleAndOSCurrencyWithoutPoints() {
        XCTAssertEqual(offered([.stale, .osCurrent, .fileVault], isSchool: true,
                               storeOffers: [.stale, .osCurrent, .fileVault], points: [.osCurrent]),
                       [.osCurrent, .fileVault])
    }

    func testMobileOnlyOffersTheMobileMetricsTheStoreOffers() {
        let mobile = Array(TrendSeries.Metric.mobileMetrics)
        XCTAssertEqual(offered(mac + mobile, storeOffers: Set(mobile)), mobile)
    }

    /// A platform line is offered where a day carries it: the store's answer live, the demo
    /// series' points in demo.
    func testAPlatformLineIsOfferedOnlyWhereADayCarriesIt() {
        let line = TrendSeries.Metric.mobilePlatform("iPadOS", .managed)
        let candidates: [TrendSeries.Metric] = [.fileVault, line]
        XCTAssertEqual(offered(candidates, storeOffers: [.fileVault, line]), [.fileVault, line])
        XCTAssertEqual(offered(candidates, storeOffers: [.fileVault]), [.fileVault])
        XCTAssertEqual(offered(candidates, demoMode: true, storeOffers: [line], points: [line]),
                       [.fileVault, line])
        XCTAssertEqual(offered(candidates, demoMode: true, storeOffers: [line]), [.fileVault],
                       "demo reads its own series, not the store")
    }

    /// The demo offers a platform line only where its own series has points: the School demo
    /// caches no SOFA feed, so none of its platforms has an OS-current line.
    func testDemoOffersAPlatformLineOnlyWhereItsSeriesHasPoints() {
        for workspace in [DemoData.org.profile, DemoData.schoolWorkspace] {
            let lines = TrendMetricGroups.platformLines(for: DemoData.platforms(for: workspace))
            XCTAssertFalse(lines.isEmpty, workspace)
            let hasPoints: (TrendSeries.Metric) -> Bool = {
                !TrendDemoSeries.points(for: $0, range: .all, workspace: workspace, scope: .whole).isEmpty
            }
            let offered = TrendMetricOffer.offered(
                candidates: lines, demoMode: true, isSchool: workspace == DemoData.schoolWorkspace,
                storeOffers: { _ in false }, hasMSCPBandHistory: false, hasPoints: hasPoints)
            XCTAssertEqual(offered, lines.filter(hasPoints), workspace)
            XCTAssertFalse(offered.isEmpty, workspace)
        }
        let school = DemoData.schoolWorkspace
        for platform in ["iPadOS", "tvOS"] {
            XCTAssertTrue(TrendDemoSeries.points(
                for: .mobilePlatform(platform, .osCurrent), range: .all, workspace: school, scope: .whole).isEmpty)
            XCTAssertFalse(TrendDemoSeries.points(
                for: .mobilePlatform(platform, .managed), range: .all, workspace: school, scope: .whole).isEmpty)
        }
    }

    /// The Trends tab and the filter agree on the demo workspace.
    func testTheDemoWorkspaceOffersWhatTheTabOffers() {
        let workspace = WorkspaceStore(demoMode: true)
        let offered = TrendMetricOffer.offered(
            candidates: workspace.availableMetrics, demoMode: true, isSchool: false,
            storeOffers: { _ in false }, hasMSCPBandHistory: false,
            hasPoints: { !TrendDemoSeries.points(for: $0, range: .w4,
                                                 workspace: workspace.profile, scope: .whole).isEmpty })
        XCTAssertTrue(offered.contains(.mscpBandTrend))
        XCTAssertTrue(offered.contains(.stability))
    }
}
