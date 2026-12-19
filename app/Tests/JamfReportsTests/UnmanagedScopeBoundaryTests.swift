import Foundation
import XCTest
@testable import JamfReports

/// A change of the devices a figure counts is a boundary for that figure, wherever the figure is
/// drawn or compared (unmanaged-exclusion design, Decision 7): the workbook's chart series, a
/// share that counts two populations, and the test for whether the workspace has Macs at all.
final class UnmanagedScopeBoundaryTests: XCTestCase {

    private static let out = RecordedFleetScope.unmanagedOut
    private let share = MobileSummary.Share(met: 3, of: 4)

    /// Both populations scoped; the Macs alone (the mobile list could not be scoped).
    private static let bothOut = RecordedFleetScope(
        macsKey: out, mobileKey: out, macsLeftOut: 4, mobileLeftOut: 2)
    private static let macsOut = RecordedFleetScope(macsKey: out, macsLeftOut: 4)

    private func day(
        _ date: String, scope: RecordedFleetScope? = nil, devices: Int = 100,
        mobileCount: Int? = 3
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 90, compliancePct: nil,
            staleCount: 5, osCurrentPct: 70, crowdstrikePct: nil, patchPct: 80,
            source: "jamf-cli", mobileDeviceCount: mobileCount, protectMatched: share,
            securityCloudMatched: share, fleetScope: scope)
    }

    // MARK: 26: a share that counts Macs and mobile devices

    func testASecurityCloudShareIsNotComparedAcrossAFlipOfEitherPopulation() {
        let macsOnly = day("2026-12-01", scope: Self.macsOut)
        let both = day("2026-12-02", scope: Self.bothOut)
        let reach = TrendSeries.Metric.securityCloudMatched.scopeReach
        XCTAssertFalse(
            DailySummary.scopeComparable(reach, macsOnly, both),
            "the mobile rows it matches were counted whole, then over the kept devices")
        XCTAssertEqual(
            TrendStore.definitionChangeDates(of: .securityCloudMatched, in: [macsOnly, both]),
            [both.parsedDate])
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.securityCloudMatchedPct, both, macsOnly))
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.securityCloudMatchedPct, macsOnly, both))
    }

    func testASecurityCloudShareStillComparesTwoDaysCountedTheSameWay() {
        let first = day("2026-12-01", scope: Self.bothOut)
        let second = day("2026-12-02", scope: Self.bothOut)
        XCTAssertTrue(MetricAlertEvaluator.sameBasis(.securityCloudMatchedPct, second, first))
        XCTAssertTrue(TrendStore.definitionChangeDates(
            of: .securityCloudMatched, in: [first, second]).isEmpty)
        let macOnlyFirst = day("2026-12-01", scope: Self.macsOut, mobileCount: nil)
        let macOnlySecond = day("2026-12-02", scope: Self.macsOut, mobileCount: nil)
        XCTAssertTrue(
            MetricAlertEvaluator.sameBasis(.securityCloudMatchedPct, macOnlySecond, macOnlyFirst),
            "a fleet with no mobile devices has only the Mac population to compare")
    }

    func testAMacFlipStillBreaksASecurityCloudShareAndAMobileOnlyFlipLeavesProtectAlone() {
        let whole = day("2026-12-01")
        let both = day("2026-12-02", scope: Self.bothOut)
        XCTAssertFalse(MetricAlertEvaluator.sameBasis(.securityCloudMatchedPct, both, whole))
        let macsOnly = day("2026-12-01", scope: Self.macsOut)
        XCTAssertTrue(
            MetricAlertEvaluator.sameBasis(.protectMatchedPct, both, macsOnly),
            "Protect matches Macs only: a change of the mobile devices is not its change")
        XCTAssertTrue(TrendStore.definitionChangeDates(
            of: .protectMatched, in: [macsOnly, both]).isEmpty)
    }

    func testTheReasonForASecurityCloudStepNamesTheCountingChange() {
        let macsOnly = day("2026-12-01", scope: Self.macsOut)
        let both = day("2026-12-02", scope: Self.bothOut)
        XCTAssertNotNil(
            TrendStore.definitionChangeReason(of: .securityCloudMatched, in: [macsOnly, both]))
    }

    // MARK: Mac presence is the whole fleet

    @MainActor
    func testAHistoryOfDaysThatLeftEveryMacOutStillOffersTheMacMetrics() {
        let allOut = RecordedFleetScope(macsKey: Self.out, macsLeftOut: 30)
        let store = TrendStore(summaries: [
            day("2026-12-01", scope: allOut, devices: 0),
            day("2026-12-02", scope: allOut, devices: 0),
        ])
        XCTAssertTrue(store.offers(.managedDevices), "the Macs exist: every one is left out")
        XCTAssertTrue(store.offers(.stale))
    }

    @MainActor
    func testAMobileOnlyHistoryStillOffersNoMacMetric() {
        let store = TrendStore(summaries: [day("2026-12-01", devices: 0)])
        XCTAssertFalse(store.offers(.managedDevices))
        XCTAssertFalse(store.offers(.fileVault))
    }

    // MARK: 4: the workbook's chart series

    private func chartFiles(of days: [DailySummary], charts: Bool = true) throws -> [String: Data] {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-boundary-\(UUID().uuidString)", isDirectory: true)
        let summaries = root.appendingPathComponent("summaries", isDirectory: true)
        let pngs = root.appendingPathComponent("pngs", isDirectory: true)
        for folder in [summaries, pngs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for summary in days {
            try JSONEncoder().encode(summary)
                .write(to: summaries.appendingPathComponent("summary_\(summary.date).json"))
        }
        let config = try ConfigLoader.loadFromString(
            "charts:\n  device_state_trend:\n    enabled: true\n")
        ReportEngine(config: config, dataDir: root).renderChartSheet(
            workbook: Workbook(), summariesDir: summaries, pngOutputDir: pngs, profile: "p")
        var files: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: pngs.path) {
            for kind in ["fleet-trend", "security-trend", "stale-trend"] where name.contains(kind) {
                files[kind] = try Data(contentsOf: pngs.appendingPathComponent(name))
            }
        }
        return files
    }

    func testTheChartSheetMarksAFlipOfTheSwitchOnEveryMacSeries() throws {
        let values = ["2026-12-01", "2026-12-02", "2026-12-03"]
        let flipped = try chartFiles(of: values.enumerated().map { index, date in
            day(date, scope: index == 0 ? nil : Self.bothOut)
        })
        let steady = try chartFiles(of: values.map { day($0, scope: Self.bothOut) })
        for kind in ["fleet-trend", "security-trend", "stale-trend"] {
            XCTAssertNotNil(flipped[kind], "\(kind) was drawn")
            XCTAssertNotEqual(
                flipped[kind], steady[kind],
                "\(kind): the line steps where the switch flipped, so it must be marked")
        }
    }
}

/// A day the writer recorded with unmanaged devices left out, sent through environment finalize:
/// the matched share follows the day's own marker, not the setting at the time of the later run.
final class UnmanagedFinalizeScopedDayTests: XCTestCase {

    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: "finalize-scoped-day", test: self)
    }

    private var yaml: String {
        "profiles:\n  jamf_pro: finalize-scoped-day\n  security_cloud: finalize-scoped-day-sc\n"
    }

    /// One row on a kept Mac (10), one on a Mac the scope leaves out (1), one on no Mac.
    private func writeRiskRows() throws {
        try fixture.write("security-risk", rows: [
            ["externalId": "00008101-FIXTURE0010", "hardwareSpec": ["osType": "macOS"]],
            ["externalId": "00008101-FIXTURE0001", "hardwareSpec": ["osType": "macOS"]],
            ["externalId": "NOT-IN-INVENTORY", "hardwareSpec": ["osType": "macOS"]],
        ])
    }

    private func finalize(_ day: Date, keys: UnmanagedKeys?) throws -> DailySummary {
        let environment = EnvironmentProfiles.resolve(
            config: try ConfigLoader.loadFromString(yaml), workspace: fixture.profile)
        let summaries = fixture.workspace.appendingPathComponent(
            "snapshots/summaries", isDirectory: true)
        XCTAssertEqual(
            ReportEngine.finalizeEnvironmentSummary(
                summariesDir: summaries, dataDir: fixture.dataDir, environment: environment,
                workspace: try WorkspaceID(validating: fixture.profile),
                landed: [.jamfPro: ["computers"], .securityCloud: ["security-risk"]],
                day: day, scopeKeys: keys, onLine: { _ in }),
            .wrote)
        let file = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    func testAScopedDayKeepsItsMarkerAndDoesNotCountARowOnAMacItLeftOut() throws {
        try fixture.install()
        try writeRiskRows()
        let landed = LandedSources()
        let before = try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        XCTAssertEqual(before.fleetScope?.macsLeftOut, 4, "set up: the day is scoped")
        let after = try finalize(FleetScopeWorkspace.day, keys: landed.scopeKeys)
        XCTAssertEqual(after.fleetScope, before.fleetScope)
        XCTAssertEqual(after.totalDevices, before.totalDevices)
        XCTAssertEqual(
            after.securityCloudMatched, .init(met: 1, of: 2),
            "the row on the left-out Mac is that Mac's, so it is not counted at all")
    }

    func testADayRecordedWholeFleetStaysWholeUnderTheSwitch() throws {
        try fixture.install()
        try writeRiskRows()
        let whole = FleetScopeWorkspace.day.addingTimeInterval(-86_400)
        let before = try fixture.writeSummary(config: "", day: whole)
        XCTAssertNil(before.fleetScope, "set up: this day left nothing out")
        let after = try finalize(whole, keys: nil)
        XCTAssertNil(after.fleetScope)
        XCTAssertEqual(after.securityCloudMatched, .init(met: 2, of: 3))
    }
}
