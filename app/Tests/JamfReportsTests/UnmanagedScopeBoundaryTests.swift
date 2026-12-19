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

    /// A joined two-population basis (`unmanaged-out+uncounted`) is not the plain key, so the
    /// suffix is built from the populations and not from comparing the basis to one key.
    func testTheAlertSuffixOnATwoPopulationShareCountsEachPopulationItScoped() throws {
        let rule = AlertRule(
            metric: "security_cloud_matched_pct", when: "below", threshold: 99, lookbackDays: nil)
        func message(_ scope: RecordedFleetScope, mobileCount: Int? = 3) throws -> String {
            let current = day("2026-12-02", scope: scope, mobileCount: mobileCount)
            return try XCTUnwrap(MetricAlertEvaluator.evaluate(
                rules: [rule], current: current, prior: nil).first).message
        }
        XCTAssertTrue(try message(Self.bothOut).hasSuffix("(6 unmanaged left out)"))
        XCTAssertTrue(
            try message(Self.macsOut).hasSuffix("(4 unmanaged left out)"),
            "the mobile list could not be scoped: only the Macs were left out")
        XCTAssertTrue(try message(Self.macsOut, mobileCount: nil).hasSuffix("(4 unmanaged left out)"))
        let uncountedMobile = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsLeftOut: 4)
        XCTAssertTrue(
            try message(uncountedMobile).hasSuffix("(unmanaged left out)"),
            "a population left out but not counted gives no sum")
        XCTAssertFalse(try message(RecordedFleetScope(key: nil)).contains("unmanaged"))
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

    private func chartDay(
        _ date: String, scope: RecordedFleetScope? = nil, staleDays: Int = 30,
        patchBasis: String = DailySummary.deviceWeightedPatchBasis
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 100, fileVaultPct: 90, compliancePct: nil,
            staleCount: 5, osCurrentPct: 70, crowdstrikePct: nil, patchPct: 80,
            source: "jamf-cli", patchPctBasis: patchBasis,
            staleRule: RecordedStaleRule(StaleRule(days: staleDays)), fleetScope: scope)
    }

    /// The three Mac lines the sheet draws beside Patch, as `renderChartSheet` builds them.
    private func macLines(_ days: [DailySummary]) -> [ChartSeries] {
        [ReportEngine.chartSeries(
            "Total Computers", .managedDevices, points: [], in: days, scopeOnly: true),
         ReportEngine.chartSeries("FileVault %", .fileVault, points: [], in: days, scopeOnly: true),
         ReportEngine.chartSeries("Stale Devices", .stale, points: [], in: days, scopeOnly: true)]
    }

    func testTheChartSheetMarksAFlipOfTheSwitchOnEveryMacLine() {
        let days = [chartDay("2026-12-01"), chartDay("2026-12-02", scope: Self.bothOut),
                    chartDay("2026-12-03", scope: Self.bothOut)]
        for line in macLines(days) {
            XCTAssertEqual(line.definitionChanges, [days[1].parsedDate], line.label)
            XCTAssertNotNil(line.definitionChangeReason, line.label)
        }
    }

    func testTheChartSheetMarksNothingOnDaysCountedTheSameWay() {
        let days = [chartDay("2026-12-01", scope: Self.bothOut),
                    chartDay("2026-12-02", scope: Self.bothOut)]
        for line in macLines(days) {
            XCTAssertTrue(line.definitionChanges.isEmpty, line.label)
            XCTAssertNil(line.definitionChangeReason, line.label)
        }
    }

    /// Decision 9: with the switch off the sheet is as before, so a stale rule that changed
    /// between two days (a basis `TrendStore` marks on its own screen) is not drawn here.
    func testTheChartSheetIsAsBeforeWithTheSwitchOffAcrossAStaleRuleChange() {
        let days = [chartDay("2026-12-01"), chartDay("2026-12-02", staleDays: 45)]
        for line in macLines(days) {
            XCTAssertTrue(line.definitionChanges.isEmpty, line.label)
            XCTAssertNil(line.definitionChangeReason, line.label)
        }
    }

    func testPatchKeepsItsOwnBasisMarkWhateverTheSwitchSays() {
        let days = [chartDay("2026-12-01", patchBasis: "per-title"), chartDay("2026-12-02")]
        let patch = ReportEngine.chartSeries("Patch %", .patch, points: [], in: days)
        XCTAssertEqual(patch.definitionChanges, [days[1].parsedDate])
    }

    func testTheSheetBuildsEveryLineThroughTheOneBuilder() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Engine/ReportEngine.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "func renderChartSheet"))
        let end = try XCTUnwrap(source.range(of: "static func chartSeries"))
        let body = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(body.contains("ChartSeries("), "a line built by hand skips the scope marks")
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
