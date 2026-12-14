import XCTest

@testable import JamfReports

/// `TrendStore` keeps what `points(metric:)` and `offers(_:)` answered, for the picker's per-pass
/// reads; every way the history or the range changes must drop it.
@MainActor
final class TrendStoreReadCacheTests: XCTestCase {
    private let fixture = TrendFixtureHistory.summaries(days: 60)

    func testPointsFollowTheRange() {
        let store = TrendStore(summaries: fixture, range: .all)
        XCTAssertEqual(store.points(metric: .fileVault).count, 60)
        XCTAssertEqual(store.points(metric: .fileVault).count, 60)
        store.setRange(.w4)
        let shown = store.points(metric: .fileVault)
        XCTAssertEqual(shown.count, store.filteredSummaries.count)
        XCTAssertLessThan(shown.count, 60)
    }

    func testPointsAndOffersFollowAReload() {
        let store = TrendStore(summaries: fixture, range: .all)
        XCTAssertTrue(store.offers(.mobileManaged))
        XCTAssertEqual(
            store.points(metric: .mobileManaged).count,
            fixture.filter { $0.mobileDeviceCount != nil }.count)
        let macsOnly = fixture.map { day in
            DailySummary(
                date: day.date, totalDevices: 100, fileVaultPct: 90, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli")
        }
        let generation = store.beginLoading()
        store.apply(
            TrendStore.TrendSnapshot(
                summaries: macsOnly, latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: [:], baselineNames: []),
            profile: "reload", range: .all, generation: generation)
        XCTAssertFalse(store.offers(.mobileManaged))
        XCTAssertTrue(store.points(metric: .mobileManaged).isEmpty)
        XCTAssertEqual(store.points(metric: .fileVault).count, 60)
    }
}
