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

    /// The Trends tab and the filter agree on the demo workspace.
    func testTheDemoWorkspaceOffersWhatTheTabOffers() {
        let workspace = WorkspaceStore(demoMode: true)
        let offered = TrendMetricOffer.offered(
            candidates: workspace.availableMetrics, demoMode: true, isSchool: false,
            storeOffers: { _ in false }, hasMSCPBandHistory: false,
            hasPoints: { !TrendDemoSeries.points(for: $0, range: .w4,
                                                 workspace: workspace.profile).isEmpty })
        XCTAssertTrue(offered.contains(.mscpBandTrend))
        XCTAssertTrue(offered.contains(.stability))
    }
}
