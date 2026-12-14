import XCTest

@testable import JamfReports

/// The picker's headings and their order, from the figures a workspace offers and its platform
/// list (`TrendMetricGroups.grouped`), for each kind of workspace.
@MainActor
final class TrendMetricGroupsTests: XCTestCase {
    typealias Metric = TrendSeries.Metric
    typealias Group = TrendSeries.Metric.Group

    private func platform(_ key: String, _ devices: Int) -> TrendPlatform {
        TrendPlatform(key: key, devices: devices)
    }

    private func headings(_ offered: [Metric], _ platforms: [TrendPlatform]) -> [Group] {
        TrendMetricGroups.grouped(offered, platforms: platforms).map(\.group)
    }

    private let macs: [Metric] = [.stability, .fileVault, .osCurrent, .stale]

    func testMacsOnlyOffersMacsProductsServerDeployment() {
        let offered: [Metric] = macs + [.protectComputers, .securityCloudDevices,
                                        .lapsPending, .appInstallersAtLevel]
        let groups = TrendMetricGroups.grouped(offered, platforms: [platform("macOS", 500)])
        XCTAssertEqual(groups.map(\.group),
                       [.macs, .protect, .securityCloud, .server, .deployment])
        XCTAssertEqual(groups.map(\.metrics), [
            macs, [.protectComputers], [.securityCloudDevices], [.lapsPending],
            [.appInstallersAtLevel],
        ])
    }

    /// Macs lead whatever their count; platforms follow in the list's order, then All mobile.
    func testMixedHasOneHeadingPerPlatformThenAllMobile() {
        let platforms = [platform("iPadOS", 900), platform("macOS", 40), platform("iOS", 30),
                         platform("Other", 2)]
        let offered = macs + Metric.mobileMetrics
            + TrendMetricGroups.platformLines(for: platforms)
        XCTAssertEqual(headings(offered, platforms), [
            .macs, .platform("iPadOS"), .platform("iOS"), .platform("Other"), .allMobile,
        ])
    }

    func testSchoolHasNoServerOrDeploymentHeading() {
        let platforms = [platform("macOS", 60), platform("iPadOS", 40), platform("watchOS", 3)]
        let offered = Metric.schoolMetrics + TrendMetricGroups.platformLines(for: platforms)
        XCTAssertEqual(headings(offered, platforms), [
            .macs, .platform("iPadOS"), .platform("watchOS"), .allMobile,
        ])
        let groups = TrendMetricGroups.grouped(offered, platforms: platforms)
        XCTAssertEqual(groups.first { $0.group == .macs }?.metrics,
                       [.managedDevices, .stale, .osCurrent], "School's three Mac figures")
    }

    func testSchoolWithProtectAndSecurityCloud() {
        let platforms = [platform("iPadOS", 40)]
        let offered = Metric.schoolMetrics + TrendMetricGroups.platformLines(for: platforms)
            + [.protectComputers, .securityCloudMatched]
        XCTAssertEqual(headings(offered, platforms), [
            .macs, .platform("iPadOS"), .allMobile, .protect, .securityCloud,
        ])
    }

    func testProtectOnlyHasOnlyProductHeadings() {
        let offered = Metric.protectMetrics + Metric.securityCloudMetrics
        XCTAssertEqual(headings(offered, []), [.protect, .securityCloud])
    }

    /// A platform needs an offered line to head anything, and a line whose platform the list
    /// does not hold adds no heading.
    func testAHeadingWithNoOfferedLineIsAbsent() {
        let platforms = [platform("iPadOS", 9), platform("tvOS", 2)]
        let iPadLines = TrendMetricGroups.platformLines(for: [platform("iPadOS", 9)])
        XCTAssertEqual(headings(macs + iPadLines, platforms), [.macs, .platform("iPadOS")])
        let stray = [Metric.mobilePlatform("visionOS", .managed)]
        XCTAssertEqual(headings(macs + stray, platforms), [.macs])
        XCTAssertEqual(headings([], platforms), [])
    }

    func testWithinAHeadingTheOfferedOrderIsKept() {
        let offered: [Metric] = [.stale, .stability, .protectOpenAlerts, .fileVault,
                                 .protectComputers]
        let groups = TrendMetricGroups.grouped(offered, platforms: [])
        XCTAssertEqual(groups.map(\.metrics),
                       [[.stale, .stability, .fileVault], [.protectOpenAlerts, .protectComputers]])
    }

    func testPlatformLinesSkipMacOSAndKeepFigureOrder() {
        let lines = TrendMetricGroups.platformLines(
            for: [platform("macOS", 524), platform("iPadOS", 9), platform("tvOS", 2)])
        XCTAssertEqual(lines.count, 2 * TrendSeries.MobileFigure.allCases.count)
        XCTAssertFalse(lines.contains { $0.group == .platform("macOS") })
        XCTAssertEqual(lines.prefix(7).compactMap(\.mobilePlatformFigure),
                       TrendSeries.MobileFigure.allCases)
        XCTAssertEqual(lines.prefix(7).map(\.group), Array(repeating: .platform("iPadOS"), count: 7))
        XCTAssertEqual(lines.suffix(7).map(\.group), Array(repeating: .platform("tvOS"), count: 7))
        XCTAssertEqual(TrendMetricGroups.platformLines(for: [platform("macOS", 1)]), [])
    }

    func testWatchOSHeadingWord() {
        XCTAssertEqual(Group.platform("watchOS").title, "watchOS")
        XCTAssertEqual(Group.platform("visionOS").title, "visionOS")
    }

    func testGroupTitleForOtherIsOtherMobileDevices() {
        XCTAssertEqual(Group.platform("Other").title, "Other mobile devices")
    }

    // MARK: pickerOffer

    /// A store that holds another workspace's history: iPadOS and visionOS only.
    private let liveStore = TrendStore(summaries: TrendFixtureHistory.summaries(), range: .all)

    /// Offers every candidate it is given, so a test sees the composition and not the filter.
    private let everything: ([Metric]) -> [Metric] = { $0 }

    func testDemoReadsItsOwnPlatformsNotTheSharedStores() {
        let demo = DemoData.platforms(for: DemoData.org.profile)
        XCTAssertNotEqual(demo.map(\.key), liveStore.platforms.map(\.key))
        let offer = TrendMetricGroups.pickerOffer(
            demoMode: true, demoPlatforms: demo, livePlatforms: liveStore.platforms,
            available: macs, offer: everything)
        XCTAssertEqual(offer.platforms.map(\.key), demo.map(\.key))
        let liveOnly = Set(liveStore.platforms.map(\.key)).subtracting(demo.map(\.key))
        XCTAssertFalse(liveOnly.isEmpty, "the fixture history has a platform the demo lacks")
        XCTAssertFalse(offer.metrics.contains { liveOnly.contains($0.mobilePlatformKey ?? "") })
        XCTAssertTrue(offer.groups.map(\.group).allSatisfy {
            if case .platform(let key) = $0 { !liveOnly.contains(key) } else { true }
        })
    }

    func testLiveReadsTheStoresPlatformsAndNeverBuildsTheDemoList() {
        var demoRead = false
        let offer = TrendMetricGroups.pickerOffer(
            demoMode: false, demoPlatforms: { demoRead = true; return [] }(),
            livePlatforms: liveStore.platforms, available: macs, offer: everything)
        XCTAssertFalse(demoRead, "a live workspace must not build the demo fleets")
        XCTAssertEqual(offer.platforms.map(\.key), liveStore.platforms.map(\.key))
        XCTAssertEqual(
            offer.metrics,
            macs + TrendMetricGroups.platformLines(for: liveStore.platforms))
    }

    /// The filter sees the available figures and the platform lines as two lists, in that order.
    func testEachListGoesThroughTheOfferFilter() {
        var seen: [[Metric]] = []
        let platforms = [platform("macOS", 5), platform("iOS", 3)]
        let offer = TrendMetricGroups.pickerOffer(
            demoMode: false, demoPlatforms: [], livePlatforms: platforms, available: macs,
            offer: { seen.append($0); return $0.filter { $0 != .stale } })
        XCTAssertEqual(seen, [macs, TrendMetricGroups.platformLines(for: platforms)])
        XCTAssertFalse(offer.metrics.contains(.stale))
        XCTAssertEqual(offer.groups.map(\.group), [.macs, .platform("iOS")])
    }

    func testTheFixedHeadingsReadAsTheDesignNamesThem() {
        XCTAssertEqual(
            [Group.macs, .allMobile, .protect, .securityCloud, .server, .deployment].map(\.title),
            ["Macs", "All mobile devices", "Jamf Protect", "Jamf Security Cloud", "Server",
             "Deployment"])
    }
}

private extension TrendSeries.Metric {
    var mobilePlatformKey: String? {
        if case .mobilePlatform(let key, _) = self { key } else { nil }
    }

    var mobilePlatformFigure: TrendSeries.MobileFigure? {
        if case .mobilePlatform(_, let figure) = self { figure } else { nil }
    }
}
