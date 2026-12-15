import XCTest
@testable import JamfReports

/// The figure Trends opens on (spec 1.4): the first figure of the largest platform's heading,
/// with the two fallbacks, read over `TrendPlatforms` and `TrendMetricGroups`.
@MainActor
final class TrendOpeningFigureTests: XCTestCase {
    private typealias Metric = TrendSeries.Metric

    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func devices(_ word: String, _ count: Int) -> [MobileSummary.Device] {
        (0..<count).map { _ in MobileSummary.Device(managed: true, platform: word) }
    }

    private func day(
        _ date: String, macs: Int = 0, mobile: [MobileSummary.Device]? = nil
    ) -> DailySummary {
        let block = mobile.flatMap {
            MobileSummary.build($0, latestByFeed: [:], staleDays: 30, now: now)
        }
        return DailySummary(
            date: date, totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: block?.managed, mobile: block)
    }

    /// What `TrendsView.pickerOffer` offers: two Mac figures, the all-mobile figure and every
    /// platform line the list holds.
    private func opening(_ platforms: [TrendPlatform], macs: Bool = true) -> Metric? {
        let offer = TrendMetricGroups.pickerOffer(
            demoMode: false, demoPlatforms: [], livePlatforms: platforms,
            available: (macs ? [.stability, .activeDevices] : []) + [.mobileManaged],
            offer: { $0 })
        return TrendOpeningFigure.openingMetric(groups: offer.groups, platforms: offer.platforms)
    }

    func testMacsLargestOpensOnTheFirstMacFigure() {
        let platforms = TrendPlatforms.ordered([
            day("2026-10-19", macs: 50, mobile: devices("iPadOS", 10))])
        XCTAssertEqual(platforms.first?.key, "macOS")
        XCTAssertEqual(opening(platforms), .stability)
    }

    func testIPadLargestOpensOnTheFirstIPadOSFigure() {
        let platforms = TrendPlatforms.ordered([
            day("2026-10-19", macs: 5, mobile: devices("iPadOS", 10) + devices("iOS", 2))])
        XCTAssertEqual(platforms.first?.key, "iPadOS")
        XCTAssertEqual(opening(platforms), .mobilePlatform("iPadOS", .managed))
        XCTAssertEqual(opening(platforms)?.group, .platform("iPadOS"))
    }

    func testTieOpensOnMacs() {
        let platforms = TrendPlatforms.ordered([
            day("2026-10-19", macs: 7, mobile: devices("iPadOS", 7))])
        XCTAssertEqual(platforms.map(\.devices), [7, 7])
        XCTAssertEqual(opening(platforms), .stability)
    }

    func testPlatformWithNoOfferedFigureFallsToAllMobile() {
        let platforms = [TrendPlatform(key: "iOS", devices: 9)]
        // The workspace's Trends offer no figure of that platform's, only the all-mobile one.
        let groups = TrendMetricGroups.grouped([.mobileManaged, .stability], platforms: platforms)
        XCTAssertEqual(
            TrendOpeningFigure.openingMetric(groups: groups, platforms: platforms), .mobileManaged)
    }

    func testNoPlatformsFallsToFirstOfferedFigure() {
        let groups = TrendMetricGroups.grouped([.protectComputers, .jamfProNotifications], platforms: [])
        XCTAssertEqual(
            TrendOpeningFigure.openingMetric(groups: groups, platforms: []), .protectComputers)
        XCTAssertNil(TrendOpeningFigure.openingMetric(groups: [], platforms: []))
    }

    func testMobileOnlyColdLoadOpensOnAMobileHeading() {
        let platforms = TrendPlatforms.ordered([day("2026-10-19", mobile: devices("iOS", 4))])
        XCTAssertEqual(platforms.map(\.key), ["iOS"], "no Macs, so no macOS heading")
        let figure = opening(platforms, macs: false)
        XCTAssertEqual(figure?.group, .platform("iOS"))
    }

    func testRuleIsStableAcrossBackfillWhenTheNewestDayHasMobile() {
        let newest = day("2026-10-19", macs: 5, mobile: devices("iPadOS", 10))
        // What the backfill adds: older days, one with a larger count of another platform.
        let older = [
            day("2026-10-17", macs: 5, mobile: devices("iPadOS", 3) + devices("tvOS", 40)),
            day("2026-10-18", macs: 5),
        ]
        let before = TrendStore(summaries: [newest]).platforms
        let after = TrendStore(summaries: older + [newest]).platforms
        XCTAssertEqual(before.first?.key, "iPadOS")
        XCTAssertEqual(opening(before), opening(after))
        XCTAssertEqual(opening(after), .mobilePlatform("iPadOS", .managed))
    }
}
