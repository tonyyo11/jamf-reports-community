import XCTest
@testable import JamfReports

/// The 2912 visual pass: demo figures that stand for one count agree wherever they show, and the
/// demo's dates agree with its snapshot day.
@MainActor
final class DemoVisualPass2912Tests: XCTestCase {
    private let profile = DemoData.org.profile

    private func store() async -> FleetDeviceStore {
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile,
            rules: DeviceRules(
                staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                certWarningDays: 30, diskLevels: .defaults, securityAgent: nil),
            demoMode: true, products: DemoData.environmentProducts(for: profile))
        return store
    }

    func testTheOverviewStaleTileEqualsTheOutreachTiersAndTheDevicesStore() async throws {
        let tile = try XCTUnwrap(DemoData.trends(for: profile)[.stale]?.last)
        let outreach = DemoData.outreachRecords.filter(\.stale).count
        XCTAssertEqual(Int(tile.rounded()), 26)
        XCTAssertEqual(Int(tile.rounded()), outreach)
        XCTAssertEqual(try XCTUnwrap(DemoData.fleetSummaries(for: profile).last?.staleCount), outreach)
        let stale = await store().devices.filter { $0.platform == .macOS && ($0.staleAge.map { $0 > .days(30) } ?? false) }
        XCTAssertEqual(stale.count, outreach)
        let active = try XCTUnwrap(DemoData.trends(for: profile)[.activeDevices]?.last)
        XCTAssertEqual(Int(active), DemoData.totalDevices - outreach)
    }

    func testTrendsEndOnTheCountsOtherScreensShow() throws {
        let trends = DemoData.trends(for: profile)
        XCTAssertEqual(trends[.fileVault]?.last, DemoData.coverage(DemoData.securityControls.fileVault))
        XCTAssertEqual(trends[.managedDevices]?.last, Double(DemoData.totalDevices))
        XCTAssertEqual(trends[.mscpBandTrend]?.last, 502)
    }

    func testCountsSplitByPlatformSumToTheAllMobileCountEveryWeek() {
        for workspace in DemoData.cliProfiles.map(\.name) {
            let series = DemoData.trends(for: workspace)
            let platforms = DemoData.platforms(for: workspace)
            for figure in TrendSeries.MobileFigure.allCases
            where [.managed, .stale, .jailbroken].contains(figure) {
                guard let pool = series[figure.metric] else { continue }
                let lines = platforms.compactMap { series[.mobilePlatform($0.key, figure)] }
                XCTAssertFalse(lines.isEmpty, "\(workspace) \(figure)")
                for week in pool.indices {
                    XCTAssertEqual(lines.reduce(0) { $0 + $1[week] }, pool[week],
                                   "\(workspace) \(figure) week \(week)")
                }
            }
        }
    }

    func testTheNewestTrendDayIsTheSnapshotDay() throws {
        let day = DemoData.trendDates.last
        XCTAssertEqual(day, "2026-04-25")
        XCTAssertEqual(DemoData.fleetSummaries(for: profile).last?.date, day)
    }

    func testDemoFleetMacsShowADateNotAnAge() async throws {
        let macs = await store().devices.filter { $0.platform == .macOS }
        XCTAssertEqual(macs.count, DemoData.fleetMacs.count)
        XCTAssertTrue(macs.allSatisfy { $0.lastContact != nil }, "every Mac has a contact day")
        let record = try XCTUnwrap(DemoData.fleetInventory.devices.first { $0.daysSinceContact == 14 })
        let contact = try XCTUnwrap(record.contactDate)
        XCTAssertEqual(
            DemoData.referenceDate.timeIntervalSince(contact) / 86_400, 14, accuracy: 0.01)
        XCTAssertEqual(record.stale, record.daysSinceContact.map { $0 > 30 })
    }

    func testSecurityCloudPlatformsAreNamedAsThePlatformsAre() {
        XCTAssertEqual(SecurityRiskRow.platformName("MAC_OS"), "macOS")
        XCTAssertEqual(SecurityRiskRow.platformName("IOS"), "iOS")
        XCTAssertEqual(SecurityRiskRow.platformName("ipad_os"), "iPadOS")
        XCTAssertEqual(SecurityRiskRow.platformName("ANDROID"), "Android")
        XCTAssertEqual(SecurityRiskRow.platformName("Chromebook"), "Chromebook")
    }

    func testTheOverTimeLineDropsTheCurrentYear() {
        let now = Date()
        let line = SecurityCloudPartModel.OverTime(high: 0, medium: 5, date: now, opens: .trends)
        let text = SecurityCloudPartModel.overTimeText(line)
        XCTAssertFalse(text.contains(String(Calendar.current.component(.year, from: now))), text)
    }
}
