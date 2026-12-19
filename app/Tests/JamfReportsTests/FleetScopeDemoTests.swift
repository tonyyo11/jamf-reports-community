import XCTest
@testable import JamfReports

/// The demo fleet under `devices.exclude_unmanaged` (spec Decision 13, Design 9): demo mobile
/// devices 10 and 20 are unmanaged, so 25 devices are 23 with the switch on, on every screen that
/// reads the count, and with it off every demo figure is the one the demo always showed.
@MainActor
final class FleetScopeDemoTests: XCTestCase {
    private static let on = FleetScope(excludesUnmanaged: true)
    private let prod = DemoData.org.profile

    private func encoded(_ summary: DailySummary?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(try XCTUnwrap(summary))
    }

    // MARK: Switch off

    func testTheSwitchOffIsTheWholeFleetTheDemoAlwaysShowed() throws {
        let whole = DemoData.scoped(.whole)
        XCTAssertEqual(whole.mobileCount, DemoData.mobileDeviceCount)
        XCTAssertEqual(whole.mobileSummary, DemoData.mobileSummary)
        XCTAssertEqual(whole.deviceMaps, DemoData.summaryDeviceMaps)
        XCTAssertEqual(whole.mobileFormFactorCounts, DemoData.mobileFormFactorCounts)
        XCTAssertEqual(whole.mobileSummary?.unmanaged, 2)
        XCTAssertNil(whole.marker(hasMobile: true))
        XCTAssertNil(DemoData.scopeNote(for: prod, scope: .whole))
        for workspace in DemoData.cliProfiles.map(\.name) {
            let summaries = DemoData.fleetSummaries(for: workspace, scope: .whole)
            XCTAssertTrue(summaries.allSatisfy { $0.fleetScope == nil }, workspace)
            XCTAssertEqual(
                try encoded(summaries.last),
                try encoded(DemoData.fleetSummaries(for: workspace).last), workspace)
        }
        XCTAssertEqual(
            DemoData.trends(for: prod, scope: .whole), DemoData.trends(for: prod))
        XCTAssertEqual(DemoData.fleetSummaries(for: prod, scope: .whole).last?.mobileDeviceCount,
                       DemoData.mobileDeviceCount)
    }

    // MARK: Switch on, one reader at a time

    func testTheKeptDevicesAreTheManagedOnes() {
        let fleet = DemoData.scoped(Self.on)
        XCTAssertEqual(fleet.mobileCount, 23)
        XCTAssertEqual(fleet.mobile.richDevices.count, 23)
        let ids = Set(fleet.mobile.richDevices.map(\.mobileDeviceId))
        XCTAssertFalse(ids.contains("1010"))
        XCTAssertFalse(ids.contains("1020"))
        XCTAssertEqual(fleet.mobileLeftOut, 2)
        XCTAssertEqual(fleet.mobileUnknown, 0)
        XCTAssertEqual(fleet.macsLeftOut, 0, "every demo Mac is managed")
        XCTAssertEqual(fleet.macRecords.count, DemoData.totalDevices)
    }

    func testTheMobileSummaryAndTheMapsCountTheKeptDevices() throws {
        let fleet = DemoData.scoped(Self.on)
        let summary = try XCTUnwrap(fleet.mobileSummary)
        XCTAssertEqual(summary.devices, 23)
        XCTAssertEqual(summary.managed, 23)
        XCTAssertEqual(summary.unmanaged, 0)
        XCTAssertEqual(summary.platforms?.values.compactMap(\.devices).reduce(0, +), 23)
        XCTAssertEqual(fleet.mobileFormFactorCounts?.values.reduce(0, +), 23)
        XCTAssertEqual(fleet.deviceMaps.lastSeen?.mobile?.total, 23)
        let nonMacOS = fleet.deviceMaps.osMajor?.filter { !$0.key.hasPrefix("macOS ") }
        XCTAssertEqual(nonMacOS?.values.reduce(0, +), 23)
        XCTAssertEqual(
            fleet.deviceMaps.lastSeen?.computers?.total,
            DemoData.scoped(.whole).deviceMaps.lastSeen?.computers?.total, "the Macs are unchanged")
    }

    func testEveryDayWithMobileFiguresCountsTheSameDevicesAndSaysSo() throws {
        let summaries = DemoData.fleetSummaries(for: prod, scope: Self.on)
        let newest = try XCTUnwrap(summaries.last)
        XCTAssertEqual(newest.mobileDeviceCount, 23)
        XCTAssertEqual(newest.mobile?.devices, 23)
        XCTAssertEqual(newest.fleetScope?.mobileLeftOut, 2)
        XCTAssertEqual(newest.fleetScope?.macsLeftOut, 0)
        XCTAssertEqual(newest.scopeNote?.mobileLeftOut, 2)
        XCTAssertTrue(
            try XCTUnwrap(newest.scopeNote).sentences
                .contains("2 unmanaged mobile devices are left out of these figures."))
        let withMobile = summaries.filter { $0.mobile != nil }
        XCTAssertGreaterThan(withMobile.count, 1)
        // One basis for the whole history, or the changes card would see a flip.
        XCTAssertEqual(Set(withMobile.map { $0.scopeBasis(.mobile) }),
                       [RecordedFleetScope.unmanagedOut])
        XCTAssertEqual(Set(summaries.map { $0.scopeBasis(.macs) }),
                       [RecordedFleetScope.unmanagedOut])
        XCTAssertTrue(withMobile.allSatisfy { $0.mobileDeviceCount == 23 })
    }

    func testTheTrendSeriesEndOnTheKeptFigures() throws {
        let kept = DemoData.trends(for: prod, scope: Self.on)
        let newest = try XCTUnwrap(DemoData.fleetSummaries(for: prod, scope: Self.on).last)
        let metrics: [TrendSeries.Metric] = [
            .mobileManaged, .mobileStale, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
            .mobileDataProtection, .mobilePlatform("iPadOS", .managed),
        ]
        for metric in metrics {
            let expected = try XCTUnwrap(TrendStore.environmentValue(metric, in: newest), "\(metric)")
            XCTAssertEqual(try XCTUnwrap(kept[metric]?.last), expected, accuracy: 0.0001, "\(metric)")
        }
        XCTAssertEqual(kept[.mobileManaged]?.last, 23)
        let whole = DemoData.trends(for: prod, scope: .whole)
        XCTAssertEqual(kept[.managedDevices], whole[.managedDevices], "the Macs are unchanged")
        XCTAssertFalse(DemoData.platforms(for: prod, scope: Self.on).isEmpty)
    }

    func testTheOverviewChangesCardSeesNoBreakInTheMobileHistory() throws {
        let whole = try XCTUnwrap(
            DemoData.overviewChanges(for: prod, format: .standard, scope: .whole)?.mobile)
        let kept = try XCTUnwrap(
            DemoData.overviewChanges(for: prod, format: .standard, scope: Self.on)?.mobile)
        XCTAssertEqual(kept.rows.count, whole.rows.count)
    }

    func testSecurityCloudMatchesAgainstTheKeptInventory() throws {
        let whole = try XCTUnwrap(DemoData.securityCloudFigures(for: prod, scope: .whole)?.matched)
        let kept = try XCTUnwrap(DemoData.securityCloudFigures(for: prod, scope: Self.on)?.matched)
        // A row of a left-out device is not a row no device owns, so it leaves both sides of the
        // share with its device.
        XCTAssertEqual(whole.met - kept.met, 2)
        XCTAssertEqual(whole.of - kept.of, 2)
        XCTAssertEqual(
            DemoData.securityCloudFigures(for: prod, scope: Self.on)?.count,
            DemoData.securityCloudFigures(for: prod, scope: .whole)?.count)
    }

    func testTheAuditCardKeepsTheUnmanagedFindingAndCountsTheDevicesLeftOut() throws {
        let whole = DemoData.mobileAuditFindings(scope: .whole)
        let kept = DemoData.mobileAuditFindings(scope: Self.on)
        XCTAssertEqual(whole.map(\.name), DemoData.mobileAuditFindings.map(\.name))
        let wholeFinding = try XCTUnwrap(
            whole.first { $0.mobileFilter == MobileFinding.unmanaged.rawValue })
        let keptFinding = try XCTUnwrap(
            kept.first { $0.mobileFilter == MobileFinding.unmanaged.rawValue })
        XCTAssertEqual(
            keptFinding.affected, wholeFinding.affected,
            "the finding lists the unmanaged devices the scope leaves out, so its count is the same")
    }

    // MARK: The screens' source

    func testTheDemoScopeFollowsTheInMemorySetting() {
        let workspace = WorkspaceStore(demoMode: true)
        XCTAssertFalse(workspace.demoFleetScope.excludesUnmanaged)
        let key = workspace.fleetOverviewLoadKey
        workspace.configState.excludeUnmanaged = true
        XCTAssertTrue(workspace.demoFleetScope.excludesUnmanaged)
        XCTAssertNotEqual(workspace.fleetOverviewLoadKey, key, "a toggle reloads the demo screens")
        XCTAssertEqual(DemoData.scoped(workspace.demoFleetScope).mobileCount, 23)
    }

    func testTheDevicesScreenCountsTheSameTwentyThree() async {
        let store = FleetDeviceStore()
        let rules = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults, excludeUnmanaged: true)
        await store.load(
            workspace: "demo", rules: rules, demoMode: true, products: EnvironmentProducts.demo)
        let mobile = store.devices.filter { $0.source == .jamfProMobile }
        XCTAssertEqual(mobile.count, DemoData.mobileDeviceCount, "the list keeps every device")
        XCTAssertEqual(mobile.filter(store.fleetScope.keeps).count, 23)
    }

    // MARK: School

    func testTheSchoolHistoryEndsOnTheSummaryTheSwitchCounts() throws {
        let school = DemoData.schoolWorkspace
        let kept = try XCTUnwrap(DemoData.fleetSummaries(for: school, scope: Self.on).last)
        let expected = try XCTUnwrap(DemoData.schoolSummary(scope: Self.on))
        XCTAssertEqual(try encoded(kept), try encoded(expected))
        let whole = try XCTUnwrap(DemoData.fleetSummaries(for: school, scope: .whole).last)
        XCTAssertNil(whole.fleetScope)
        XCTAssertLessThan(kept.totalDevices, whole.totalDevices)
        let series = DemoData.trends(for: school, scope: Self.on)
        XCTAssertEqual(series[.managedDevices]?.last, Double(kept.totalDevices))
        XCTAssertEqual(
            DemoData.fleetSummaries(for: school, scope: Self.on).filter { $0.fleetScope != nil }
                .count,
            DemoData.fleetSummaries(for: school, scope: Self.on).count)
    }

    func testTheSidebarBadgeCountsTheMacsTheSummaryCounts() throws {
        let workspace = WorkspaceStore(demoMode: true)
        let school = DemoData.schoolWorkspace
        let whole = try XCTUnwrap(workspace.deviceCount(for: school))
        workspace.configState.excludeUnmanaged = true
        let kept = try XCTUnwrap(workspace.deviceCount(for: school))
        XCTAssertEqual(kept, DemoData.schoolSummary(scope: Self.on)?.totalDevices)
        XCTAssertLessThan(kept, whole)
        XCTAssertEqual(workspace.deviceCount(for: prod), DemoData.totalDevices)
    }

    // MARK: Where the demo reads are made

    /// The class guard: a source file that reads a demo figure the scope changes must pass the
    /// scope. The whole-fleet forms stay for the tests and these named sites.
    func testNoScreenReadsAScopedDemoFigureWithoutTheScope() throws {
        let allowed: [String: String] = [
            "Models/DemoData+Summaries.swift": "the demo's own builders",
            "Models/DemoData+PlatformOverview.swift": "the whole-fleet form",
            "Models/DemoData+FleetScope.swift": "the seam",
            "Models/DemoData+Mobile.swift": "the whole fleet's constants",
            "Models/DemoData+Devices.swift": "the Devices store keeps every device",
            "Models/PresentSnapshotBuilder.swift": "Present's Macs-only changes card (the Macs are all managed)",
            "Views/OverviewChangesCard.swift": "a preview over the whole fleet",
            "Models/ScoreCardFigures.swift": "a comment",
        ]
        let pattern = try NSRegularExpression(
            pattern: #"DemoData\.(trends|platforms|fleetSummaries|overviewChanges|platformOverview|mobileSummary|mobileDeviceCount|mobileFormFactorCounts|summaryDeviceMaps|mobileAuditFindings|securityCloudFigures)\b(?!\(\s*for:[^)]*scope:)"#)
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports")
        var offenders: [String] = []
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil)) where url.pathExtension == "swift" {
            let relative = String(url.path.dropFirst(sources.path.count + 1))
            guard allowed[relative] == nil else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            // A multi-line call carries `scope:` a few lines on; look ahead a short window.
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let start = text.index(text.startIndex, offsetBy: match.range.location)
                let window = text[start...].prefix(200)
                if !window.contains("scope:") { offenders.append(relative) }
            }
        }
        XCTAssertEqual(offenders, [], "a demo figure the scope changes was read without it")
    }
}
