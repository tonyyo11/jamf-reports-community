import XCTest

@testable import JamfReports

/// The picker's headings and their order, from the figures a workspace offers and its platform
/// list (`TrendMetricGroups.grouped`), for each kind of workspace.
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

    func testTheFixedHeadingsReadAsTheDesignNamesThem() {
        XCTAssertEqual(
            [Group.macs, .allMobile, .protect, .securityCloud, .server, .deployment].map(\.title),
            ["Macs", "All mobile devices", "Jamf Protect", "Jamf Security Cloud", "Server",
             "Deployment"])
    }
}

private extension TrendSeries.Metric {
    var mobilePlatformFigure: TrendSeries.MobileFigure? {
        if case .mobilePlatform(_, let figure) = self { figure } else { nil }
    }
}
