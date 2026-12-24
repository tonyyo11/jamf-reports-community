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
        mobileCount: Int? = 3, shares: Bool = true
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: 90, compliancePct: nil,
            staleCount: 5, osCurrentPct: 70, crowdstrikePct: nil, patchPct: 80,
            source: "jamf-cli", mobileDeviceCount: mobileCount,
            protectMatched: shares ? share : nil, securityCloudMatched: shares ? share : nil,
            fleetScope: scope)
    }

    // MARK: a share kept from an earlier run

    /// A rebuild carries the earlier match shares only from a day that left out as many Macs:
    /// finalize can withhold the new match, and the share kept was counted over as many left-out
    /// Macs as the marker names. The marker lists counts, so this is not proof of the same Macs.
    func testARebuildKeepsAnEarlierMatchShareOnlyFromADayThatLeftOutAsManyDevices() {
        func scope(macs: Int, mobile: Int = 2) -> RecordedFleetScope {
            RecordedFleetScope(
                macsKey: Self.out, mobileKey: Self.out, macsLeftOut: macs, mobileLeftOut: mobile)
        }
        func rebuilt(_ morning: RecordedFleetScope, _ evening: RecordedFleetScope) -> DailySummary {
            day("2026-12-01", scope: evening, shares: false)
                .filling(from: day("2026-12-01", scope: morning))
        }
        let same = rebuilt(scope(macs: 4), scope(macs: 4))
        XCTAssertEqual([same.protectMatched, same.securityCloudMatched], [share, share])
        let otherMacs = rebuilt(scope(macs: 4), scope(macs: 5))
        XCTAssertNil(otherMacs.protectMatched)
        XCTAssertNil(otherMacs.securityCloudMatched)
        let otherMobile = rebuilt(scope(macs: 4, mobile: 2), scope(macs: 4, mobile: 3))
        XCTAssertEqual(otherMobile.protectMatched, share, "Protect matches Macs only")
        XCTAssertNil(otherMobile.securityCloudMatched, "the share counts the mobile devices too")
        let unreadable = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsLeftOut: 4, mobileLeftOut: 2,
            unreadableSources: ["compliance"])
        XCTAssertNil(rebuilt(scope(macs: 4), unreadable).protectMatched)
        XCTAssertEqual(
            day("2026-12-01", shares: false).filling(from: day("2026-12-01")).protectMatched,
            share,
            "two whole-fleet days leave out the same devices: none")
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

    func testTheTrendsNoteOfATwoPopulationShareKeepsBothPopulations() throws {
        let notes = FleetScopeNote.forMetric(
            .securityCloudMatched, label: "Security Cloud",
            summary: day("2026-12-01", scope: Self.bothOut), saved: nil)
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.macsLeftOut, 4)
        XCTAssertEqual(note.mobileLeftOut, 2, "narrowing to one population would drop the mobile count")
    }

    /// A joined two-population basis (`unmanaged-out+uncounted`) is not the plain key, so the
    /// suffix is built from the populations and not from comparing the basis to one key. The
    /// share's own base (`(2 of 3 Security Cloud devices ...)`) follows it, so the text is found,
    /// not matched at the end.
    func testTheAlertSuffixOnATwoPopulationShareCountsEachPopulationItScoped() throws {
        let rule = AlertRule(
            metric: "security_cloud_matched_pct", when: "below", threshold: 99, lookbackDays: nil)
        func message(_ scope: RecordedFleetScope, mobileCount: Int? = 3) throws -> String {
            let current = day("2026-12-02", scope: scope, mobileCount: mobileCount)
            return try XCTUnwrap(MetricAlertEvaluator.evaluate(
                rules: [rule], current: current, prior: nil).first).message
        }
        XCTAssertTrue(try message(Self.bothOut).contains("(6 unmanaged left out)"))
        XCTAssertTrue(
            try message(Self.macsOut).contains("(4 unmanaged left out)"),
            "the mobile list could not be scoped: only the Macs were left out")
        XCTAssertTrue(
            try message(Self.macsOut, mobileCount: nil).contains("(4 unmanaged left out)"))
        let uncountedMobile = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsLeftOut: 4)
        XCTAssertTrue(
            try message(uncountedMobile).contains("(unmanaged left out)"),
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
        let whole = day("2026-12-01")
        func reason(_ days: [DailySummary]) -> String? {
            TrendStore.definitionChangeReason(of: .securityCloudMatched, in: days)
        }
        XCTAssertEqual(
            reason([macsOnly, both]),
            "Unmanaged devices could not be counted on one of these days, so it is not compared "
                + "with the day beside it.",
            "the mobile list was not scoped on one day: the joined basis names it")
        XCTAssertEqual(
            reason([whole, both]),
            "Unmanaged devices are left out from this day. Before, every device counted, and "
                + "those days could not be counted again.")
        XCTAssertEqual(
            reason([both, day("2026-12-03")]),
            "Unmanaged devices count again from this day. Before, they were left out, and those "
                + "days could not be counted again.")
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

    /// The Mac count is the kept Macs: a day that left every one out measured none, so each reader
    /// that gates on it reads a gap and not 0 (a 0 would draw a line, and fire a `below` alert).
    private static let allOut = RecordedFleetScope(macsKey: out, macsLeftOut: 30)

    func testTheTrendSeriesReadsNoMacCountOnADayThatLeftEveryMacOut() {
        let empty = day("2026-12-01", scope: Self.allOut, devices: 0)
        XCTAssertNil(TrendStore.trendValue(.managedDevices, in: empty))
        XCTAssertEqual(TrendStore.trendValue(.managedDevices, in: day("2026-12-01")), 100)
    }

    func testThePeriodReportReadsNoMacCountOnADayThatLeftEveryMacOut() {
        let empty = day("2026-12-01", scope: Self.allOut, devices: 0)
        XCTAssertNil(PeriodReportModel.fleetValue("totalDevices", empty))
        XCTAssertEqual(PeriodReportModel.fleetValue("totalDevices", day("2026-12-01")), 100)
    }

    func testAnAlertReadsNoMacCountOnADayThatLeftEveryMacOut() {
        let empty = day("2026-12-01", scope: Self.allOut, devices: 0)
        XCTAssertNil(AlertMetric.totalDevices.value(in: empty))
        XCTAssertEqual(AlertMetric.totalDevices.value(in: day("2026-12-01")), 100)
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

    /// A day first written with the switch off has no marker and counted every Mac. A rewrite
    /// that reads no `security` counts carries those shares, so it says they are whole fleet.
    func testARewriteWithNoSecurityCountsOfAnUnmarkedDayStaysWholeFleet() throws {
        try fixture.install()
        XCTAssertNil(try fixture.writeSummary(config: "thresholds: {}\n").fleetScope, "set up")
        try fixture.write(
            "security", rows: [["section": "summary", "data": ["total_devices": 30]]])
        let rewritten = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(rewritten.fleetScope?.securityWholeFleet, true)
    }

    /// A rewrite that recounts the rows marks its own shares, not the unmarked day's.
    func testARewriteThatRecountsAnUnmarkedDayMarksItsOwnShares() throws {
        try fixture.install()
        XCTAssertNil(try fixture.writeSummary(config: "thresholds: {}\n").fleetScope, "set up")
        let rewritten = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(rewritten.fleetScope?.securityWholeFleet, false)
    }

    /// A summary section with a FileVault percentage and no counts is a whole-fleet share this
    /// run measured, so the day is not left under the earlier run's scoped marker.
    func testARewriteThatReadsOnlyAFileVaultPercentageIsMarkedWholeFleet() throws {
        try fixture.install()
        XCTAssertEqual(
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
                .fleetScope?.securityWholeFleet, false, "set up: a scoped day")
        try fixture.write("security", rows: [[
            "section": "summary",
            "data": ["total_devices": 30, "filevault_encrypted_pct": "90%"],
        ]])
        let rewritten = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(rewritten.fileVaultPct, 90, "set up: the percentage was read")
        XCTAssertEqual(rewritten.fleetScope?.securityWholeFleet, true)
    }

    /// A factor the later run cannot measure holds the day's score only where the two days
    /// count the same Macs: a score that was replaced is not reported as kept.
    func testAScoreReplacedByARecountIsNotReportedAsKept() throws {
        let factors = """
            security_policy:
              score_factors:
                - factor: filevault
                  weight: 15
                - factor: checked_in
                  weight: 10

            """
        try fixture.install()
        XCTAssertEqual(
            try fixture.writeSummary(config: factors).securityScoreBasis,
            "filevault=15,checked_in@2=10", "set up: both factors measured")
        try FileManager.default.removeItem(
            at: fixture.dataDir.appendingPathComponent("device-compliance"))
        let lines = LineLog()
        let rewritten = try fixture.writeSummary(
            config: factors + FleetScopeWorkspace.configText, onLine: { lines.add($0.text) })
        XCTAssertEqual(rewritten.securityScoreBasis, "filevault=15", "the score was replaced")
        XCTAssertFalse(lines.all.contains { $0.contains("earlier score") }, "\(lines.all)")
    }

    /// One row on a kept Mac (10), one on a Mac the scope leaves out (1), one on no Mac.
    private func writeRiskRows() throws {
        try fixture.write("security-risk", rows: [
            ["externalId": "00008101-FIXTURE0010", "hardwareSpec": ["osType": "macOS"]],
            ["externalId": "00008101-FIXTURE0001", "hardwareSpec": ["osType": "macOS"]],
            ["externalId": "NOT-IN-INVENTORY", "hardwareSpec": ["osType": "macOS"]],
        ])
    }

    /// Overwrites the kind's snapshot with text that is not JSON.
    private func damage(_ kind: String) throws {
        try Data("not json".utf8).write(
            to: try XCTUnwrap(
                FileManager.default.enumerator(
                    at: fixture.dataDir.appendingPathComponent(kind),
                    includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL }
                    .first { $0.pathExtension == "json" }))
    }

    private func finalize(
        _ day: Date, keys: UnmanagedKeys?, protect: Bool = false, onLine: LineLog? = nil
    ) throws -> DailySummary {
        let landed: [EnvironmentProducts.Product: Set<String>] = protect
            ? [.jamfPro: ["computers"], .securityCloud: ["security-risk"],
               .protect: ["protect-computers"]]
            : [.jamfPro: ["computers"], .securityCloud: ["security-risk"]]
        let environment = EnvironmentProfiles.resolve(
            config: try ConfigLoader.loadFromString(yaml), workspace: fixture.profile)
        let summaries = fixture.workspace.appendingPathComponent(
            "snapshots/summaries", isDirectory: true)
        XCTAssertEqual(
            ReportEngine.finalizeEnvironmentSummary(
                summariesDir: summaries, dataDir: fixture.dataDir, environment: environment,
                workspace: try WorkspaceID(validating: fixture.profile),
                landed: landed,
                day: day, scopeKeys: keys, onLine: { onLine?.add($0.text) }),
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

    /// A computers snapshot newer than the day that names Mac 10 unmanaged: a rebuild of the keys
    /// reads it and drops Mac 10's rows, the keys the day resolved still keep them.
    private func flipMac10Unmanaged() throws {
        var computers = try fixture.fixtureRows("computers")
        for index in computers.indices
        where (computers[index]["general"] as? [String: Any])?["name"] as? String == "Fleet-Mac-10" {
            var general = try XCTUnwrap(computers[index]["general"] as? [String: Any])
            var remote = try XCTUnwrap(general["remoteManagement"] as? [String: Any])
            remote["managed"] = false
            general["remoteManagement"] = remote
            computers[index]["general"] = general
        }
        try fixture.write(
            "computers", rows: computers, day: FleetScopeWorkspace.day.addingTimeInterval(86_400))
    }

    func testFinalizeCountsUnderTheKeysTheDayResolvedNotARebuildFromNewerFiles() throws {
        try fixture.install()
        try writeRiskRows()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        try flipMac10Unmanaged()
        let keys = try XCTUnwrap(landed.scopeKeys, "set up: the day built keys")
        XCTAssertEqual(
            try finalize(FleetScopeWorkspace.day, keys: keys).securityCloudMatched,
            .init(met: 1, of: 2), "the keys the day resolved keep Mac 10's row")
        let lines = LineLog()
        XCTAssertEqual(
            try finalize(FleetScopeWorkspace.day, keys: nil, onLine: lines).securityCloudMatched,
            .init(met: 1, of: 2),
            "the newer file leaves out another Mac than the day did, so the day's share stands")
        XCTAssertEqual(
            lines.leftOut, ["[info] Security Cloud match left out: the files now count a different "
                + "number of Macs than the day"],
            "withheld by the marker, not by the age of a file")
        guard case .read(_, _, let derived?) = DeviceInventoryService.readComputerRecordsSplit(
            profile: fixture.profile, scope: FleetScopeWorkspace.on)
        else { return XCTFail("set up: the newest computers file reads") }
        XCTAssertNotEqual(
            derived.unmanagedCount, keys.unmanagedCount,
            "set up: the flip changes the keys finalize derives")
    }

    /// The Security Cloud share also counts the mobile devices, which no keys describe: a kept
    /// day compares the newest mobile list with the marker's mobile counts and withholds the
    /// share when another device is left out; a run that holds the day's keys rebuilt the day.
    func testAKeptDayWithholdsTheSecurityCloudShareWhenTheMobileListLeavesOutOtherDevices() throws {
        try fixture.install()
        try writeRiskRows()
        let landed = LandedSources()
        let before = try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        XCTAssertEqual(before.fleetScope?.mobileLeftOut, 2, "set up: the day left two out")
        let first = try finalize(FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys))
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a share")
        var mobile = try fixture.fixtureRows("mobile-devices-list")
        let index = try XCTUnwrap(mobile.indices.first {
            (mobile[$0]["general"] as? [String: Any])?["managed"] as? Bool == true })
        var general = try XCTUnwrap(mobile[index]["general"] as? [String: Any])
        general["managed"] = false
        mobile[index]["general"] = general
        try fixture.write(
            "mobile-devices-list", rows: mobile,
            day: FleetScopeWorkspace.day.addingTimeInterval(86_400))
        let reason = "[info] Security Cloud match left out: the mobile list now leaves out "
            + "other devices than the day"
        let kept = LineLog()
        _ = try finalize(FleetScopeWorkspace.day, keys: nil, onLine: kept)
        XCTAssertEqual(kept.leftOut, [reason])
        let rebuilt = LineLog()
        _ = try finalize(
            FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys), onLine: rebuilt)
        XCTAssertEqual(rebuilt.leftOut, [])
    }

    func testTheProtectMatchCountsUnderTheKeysTheDayResolved() throws {
        try fixture.install()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
            ["uuid": "00008101-FIXTURE0001", "hostname": "left-out-mac"],
        ])
        try flipMac10Unmanaged()
        // The fixture is dated December 2026; the real clock would age its computers file out of
        // the 168-hour limit a week later and the share would read nil.
        func share(_ keys: UnmanagedKeys?) throws -> MobileSummary.Share? {
            ReportEngine.protectSummaryFigures(
                dataDir: fixture.dataDir, workspace: try WorkspaceID(validating: fixture.profile),
                landed: ["protect-computers"], now: FleetScopeWorkspace.day,
                scope: FleetScope(excludesUnmanaged: true), keys: keys, withheldReason: nil,
                onLine: { _ in })?.computers?.matched
        }
        XCTAssertEqual(try share(try XCTUnwrap(landed.scopeKeys)), .init(met: 1, of: 1))
        XCTAssertNil(try share(nil), "set up: a rebuild drops Mac 10 and its Protect row")
    }

    /// A run that kept the day, or whose rebuild did not land, holds no keys and derives them from
    /// the newest files. They stand for the day only when they leave out the Macs its marker
    /// says it left out; the builders withhold the match and say so when finalize gives a
    /// reason (`withheldReason`).
    func testABuilderWithholdsItsMatchWhenTheDerivedKeysDifferFromTheDays() throws {
        try fixture.install()
        try writeRiskRows()
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
            ["uuid": "00008101-FIXTURE0001", "hostname": "left-out-mac"],
        ])
        let workspace = try WorkspaceID(validating: fixture.profile)
        let on = FleetScope(excludesUnmanaged: true)
        let protectLines = LineLog(), securityCloudLines = LineLog()
        let why = "the files now count a different number of Macs than the day"
        func protect(withheld reason: String?) throws -> ProtectSummaryFigures.Computers {
            try XCTUnwrap(ReportEngine.protectSummaryFigures(
                dataDir: fixture.dataDir, workspace: workspace, landed: ["protect-computers"],
                now: FleetScopeWorkspace.day, scope: on, keys: nil, withheldReason: reason,
                onLine: { protectLines.add($0.text) })?.computers)
        }
        func securityCloud(withheld reason: String?) throws -> SecurityCloudSummaryFigures {
            try XCTUnwrap(ReportEngine.securityCloudSummaryFigures(
                dataDir: fixture.dataDir, workspace: workspace, landed: ["security-risk"],
                now: FleetScopeWorkspace.day, scope: on, keys: nil, withheldReason: reason,
                recordedMobile: nil, onLine: { securityCloudLines.add($0.text) }))
        }
        let counted = try protect(withheld: nil)
        XCTAssertEqual([counted.matchWithheld, counted.matched != nil], [false, true])
        let countedSecurity = try securityCloud(withheld: nil)
        XCTAssertEqual(
            [countedSecurity.matchWithheld, countedSecurity.matched != nil], [false, true])

        let withheld = try protect(withheld: why)
        XCTAssertEqual(withheld.matchWithheld, true)
        XCTAssertNil(withheld.matched)
        XCTAssertEqual(withheld.count, 2, "the count is this run's own")
        let withheldSecurity = try securityCloud(withheld: why)
        XCTAssertEqual(withheldSecurity.matchWithheld, true)
        XCTAssertNil(withheldSecurity.matched)
        XCTAssertEqual(withheldSecurity.count, 3)
        XCTAssertEqual(protectLines.all, ["[info] Jamf Protect match left out: \(why)"])
        XCTAssertEqual(
            securityCloudLines.all, ["[info] Security Cloud match left out: \(why)"])
    }

    /// The keys a later finalize derives from a newer `computers` file leave out another Mac than
    /// the day did, so the share the day already had stands beside this run's own count.
    func testAWithheldMatchLeavesTheDaysEarlierShareInTheSummary() throws {
        try fixture.install()
        try writeRiskRows()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        let first = try finalize(FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys))
        XCTAssertEqual(first.securityCloudMatched, .init(met: 1, of: 2), "set up: the day's share")
        XCTAssertEqual(first.securityCloudDeviceCount, 3)
        try flipMac10Unmanaged()
        try fixture.write("security-risk", rows: [
            ["externalId": "00008101-FIXTURE0010", "hardwareSpec": ["osType": "macOS"]],
        ])
        let later = try finalize(FleetScopeWorkspace.day, keys: nil)
        XCTAssertEqual(later.securityCloudMatched, first.securityCloudMatched)
        XCTAssertEqual(later.securityCloudDeviceCount, 1, "the count is this run's own")
        XCTAssertNil(first.matchesCarried, "a share this run measured is not marked")
        XCTAssertEqual(
            later.matchesCarried, CarriedMatches(securityCloud: true),
            "the kept share is named on the day, so a rule on today's figure skips it")
    }

    /// Keys derived from files that leave out as many Macs as the day are the day's own: the
    /// match counts, so a kept day still takes the newest Security Cloud rows.
    func testKeysDerivedFromFilesThatAgreeWithTheDayCountTheNewMatch() throws {
        try fixture.install()
        try writeRiskRows()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        _ = try finalize(FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys))
        try fixture.write("security-risk", rows: [
            ["externalId": "00008101-FIXTURE0010", "hardwareSpec": ["osType": "macOS"]],
        ])
        let later = try finalize(FleetScopeWorkspace.day, keys: nil)
        XCTAssertEqual(later.securityCloudMatched, .init(met: 1, of: 1))
        XCTAssertEqual(later.securityCloudDeviceCount, 1)
        XCTAssertNil(later.matchesCarried)
    }

    /// The summary builder treats a compliance file past `max_cache_age_hours` as absent and
    /// records it unreadable; keys derived later from the same file read it, so they do not
    /// describe the day and the match is withheld.
    func testAComplianceFileTheDayTreatedAsAbsentWithholdsTheLaterMatch() throws {
        try fixture.install()
        try writeRiskRows()
        try FileManager.default.removeItem(
            at: fixture.dataDir.appendingPathComponent("device-compliance"))
        try fixture.write(
            "device-compliance", rows: try fixture.fixtureRows("device-compliance"),
            day: FleetScopeWorkspace.day.addingTimeInterval(-3 * 86_400))
        let landed = LandedSources()
        let before = try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(
                config: FleetScopeWorkspace.configText + "jamf_cli:\n  max_cache_age_hours: 24\n")
        }
        XCTAssertEqual(before.fleetScope?.unreadableSources, ["compliance"], "set up")
        let first = try finalize(FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys))
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a share")
        try fixture.write("security-risk", rows: [
            ["externalId": "00008101-FIXTURE0010", "hardwareSpec": ["osType": "macOS"]],
        ])
        let later = try finalize(FleetScopeWorkspace.day, keys: nil)
        XCTAssertEqual(later.securityCloudMatched, first.securityCloudMatched)
        XCTAssertEqual(later.securityCloudDeviceCount, 1)
    }

    /// A `computers` file that is there and cannot be read is no inventory to match: the day keeps
    /// the share it had beside this run's own count, where the match used to blank it.
    func testAnUnreadableComputersFileLeavesTheDaysEarlierShares() throws {
        try fixture.install()
        try writeRiskRows()
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
            ["uuid": "00008101-FIXTURE0001", "hostname": "left-out-mac"],
        ])
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        let lines = LineLog()
        let first = try finalize(
            FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys), protect: true)
        XCTAssertNotNil(first.protectMatched, "set up: the day has a Protect share")
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a Security Cloud share")
        try damage("computers")
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
        ])
        let later = try finalize(FleetScopeWorkspace.day, keys: nil, protect: true, onLine: lines)
        XCTAssertEqual(later.protectMatched, first.protectMatched)
        XCTAssertEqual(later.protectComputerCount, 1, "the count is this run's own")
        XCTAssertEqual(later.securityCloudMatched, first.securityCloudMatched)
        XCTAssertNil(first.matchesCarried)
        XCTAssertEqual(later.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
        XCTAssertEqual(
            lines.all.filter { $0.contains("the computers file could not be read") }.count, 2)
    }

    /// The day is rebuilt (a run that landed a source) after `computers` went unreadable: the
    /// rebuild's marker names the file, `filling` keeps the morning's shares and the finalize
    /// that follows marks them as kept.
    func testARebuildAfterTheComputersFileWentUnreadableKeepsTheDaysShares() throws {
        try fixture.install()
        try writeRiskRows()
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
            ["uuid": "00008101-FIXTURE0001", "hostname": "left-out-mac"],
        ])
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        let first = try finalize(
            FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys), protect: true)
        XCTAssertNotNil(first.protectMatched, "set up: the day has a Protect share")
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a Security Cloud share")
        try damage("computers")
        let rebuiltRun = LandedSources()
        let rebuilt = try ReportEngine.$landedSources.withValue(rebuiltRun) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        XCTAssertEqual(rebuilt.fleetScope?.unreadableSources, ["computers"], "set up")
        XCTAssertEqual(rebuilt.protectMatched, first.protectMatched)
        XCTAssertEqual(rebuilt.securityCloudMatched, first.securityCloudMatched)
        XCTAssertEqual(
            rebuilt.matchesCarried, CarriedMatches(protect: true, securityCloud: true),
            "the rebuild keeps the shares from the earlier file, so the rebuild itself marks them")
        let later = try finalize(
            FleetScopeWorkspace.day, keys: rebuiltRun.scopeKeys, protect: true)
        XCTAssertEqual(later.protectMatched, first.protectMatched)
        XCTAssertEqual(later.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
    }

    /// Neither `computers` nor the compliance rows read: the run names no Macs, so it does not
    /// replace the day, which keeps its shares as it was.
    func testARebuildThatCannotReadEitherMacSourceKeepsTheDayAsItWas() throws {
        try fixture.install()
        try writeRiskRows()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        let first = try finalize(FleetScopeWorkspace.day, keys: try XCTUnwrap(landed.scopeKeys))
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a share")
        try damage("computers")
        try damage("device-compliance")
        let summaries = fixture.workspace.appendingPathComponent(
            "snapshots/summaries", isDirectory: true)
        let engine = ReportEngine(
            config: try ConfigLoader.loadFromString(FleetScopeWorkspace.configText),
            dataDir: fixture.dataDir)
        let outcome = engine.emitSummaryJSON(
            summariesDir: summaries,
            liveKinds: ["computers", "security", "mobile-devices-list"],
            day: FleetScopeWorkspace.day)
        XCTAssertEqual(outcome, .keptExisting)
        let file = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: FleetScopeWorkspace.day)).json")
        let kept = try SummaryJSONParser.decode(Data(contentsOf: file))
        XCTAssertEqual(kept.securityCloudMatched, first.securityCloudMatched)
    }

    /// A later run that cannot read `security` recounts no share: the day's scoped score and
    /// shares stand, with the marker that describes them.
    func testACutOffSecurityFileKeepsTheDaysScopedScoreAndShares() throws {
        try assertACutOffSecurityFileKeepsTheDay(securityDevices: true, wholeFleet: false)
    }

    /// The mirror: a day counted over every Mac, its `security` file holding no per-Mac rows to
    /// recount from, stays so and keeps its shares.
    func testACutOffSecurityFileKeepsAWholeFleetDaysScoreAndShares() throws {
        try assertACutOffSecurityFileKeepsTheDay(securityDevices: false, wholeFleet: true)
    }

    private func assertACutOffSecurityFileKeepsTheDay(
        securityDevices: Bool, wholeFleet: Bool
    ) throws {
        try fixture.install(securityDevices: securityDevices)
        // The later run's device total comes from here, as in a collected workspace.
        try fixture.write("inventory-summary", rows: [["os_version": "15.7", "count": 30]])
        let first = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertNotNil(first.sipPct, "set up: the day has shares")
        XCTAssertEqual(first.fleetScope?.securityWholeFleet, wholeFleet, "set up: its basis")
        try damage("security")
        BoundedFile.resetSizeRefusals()
        let summaries = fixture.workspace.appendingPathComponent(
            "snapshots/summaries", isDirectory: true)
        let engine = ReportEngine(
            config: try ConfigLoader.loadFromString(FleetScopeWorkspace.configText),
            dataDir: fixture.dataDir)
        let outcome = engine.emitSummaryJSON(
            summariesDir: summaries,
            liveKinds: ["computers", "device-compliance", "security", "mobile-devices-list"],
            day: FleetScopeWorkspace.day)
        XCTAssertEqual(outcome, .wrote, "set up: the later run rewrites the day")
        let file = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: FleetScopeWorkspace.day)).json")
        let later = try SummaryJSONParser.decode(Data(contentsOf: file))
        XCTAssertEqual(later.securityScore, first.securityScore)
        XCTAssertEqual(later.securityScoreBasis, first.securityScoreBasis)
        XCTAssertEqual(later.sipPct, first.sipPct)
        XCTAssertEqual(later.fileVaultPct, first.fileVaultPct)
        XCTAssertEqual(later.fleetScope?.securityWholeFleet, wholeFleet)
    }

    /// The same file damaged after the run that built the day: that run holds the keys, so it never
    /// derives them, and the match still has to see that there is no inventory to count.
    func testAnUnreadableComputersFileLeavesTheDaysSharesWhenTheRunHoldsTheKeys() throws {
        try fixture.install()
        try writeRiskRows()
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
            ["uuid": "00008101-FIXTURE0001", "hostname": "left-out-mac"],
        ])
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        let keys = try XCTUnwrap(landed.scopeKeys)
        let first = try finalize(FleetScopeWorkspace.day, keys: keys, protect: true)
        XCTAssertNotNil(first.protectMatched, "set up: the day has a Protect share")
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a Security Cloud share")
        try damage("computers")
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
        ])
        let lines = LineLog()
        let later = try finalize(
            FleetScopeWorkspace.day, keys: keys, protect: true, onLine: lines)
        XCTAssertEqual(later.protectMatched, first.protectMatched)
        XCTAssertEqual(later.protectComputerCount, 1, "the count is this run's own")
        XCTAssertEqual(later.securityCloudMatched, first.securityCloudMatched)
        XCTAssertEqual(later.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
        XCTAssertEqual(
            lines.all.filter { $0.contains("the computers file could not be read") }.count, 2,
            "one line for each match")
    }

    /// The mobile list damaged after the day was built: not "no mobile devices", so the day keeps
    /// the share that counted the iPhone, with one line saying why.
    func testAnUnreadableMobileListLeavesTheDaysSecurityCloudShare() throws {
        try fixture.install()
        try fixture.write("security-risk", rows: [
            ["externalId": "00008101-FIXTURE0010", "hardwareSpec": ["osType": "macOS"]],
            ["externalId": "FIXTUREMOBILE0000", "hardwareSpec": ["osType": "iOS"]],
        ])
        try fixture.writeSummary(config: "devices:\n  exclude_unmanaged: false\n")
        let first = try finalize(FleetScopeWorkspace.day, keys: nil)
        XCTAssertNotNil(first.securityCloudMatched, "set up: the day has a Security Cloud share")
        try damage("mobile-devices-list")
        let lines = LineLog()
        let later = try finalize(FleetScopeWorkspace.day, keys: nil, onLine: lines)
        XCTAssertEqual(later.securityCloudMatched, first.securityCloudMatched)
        let said = "[info] Security Cloud match left out: "
            + "the mobile device snapshot could not be read"
        XCTAssertEqual(lines.all.filter { $0 == said }.count, 1)
        XCTAssertNil(first.matchesCarried, "a share this run measured is not marked")
        XCTAssertEqual(
            later.matchesCarried, CarriedMatches(securityCloud: true),
            "the kept share is named on the day, so a rule on today's figure skips it")
    }

    /// With the switch on, the screen rebuilds the match itself: no figure over the Macs alone.
    func testTheScreensRebuiltMatchHoldsNothingForAnUnreadableMobileList() throws {
        try fixture.install()
        try fixture.write("security-risk", rows: [
            ["externalId": "FIXTUREMOBILE0000", "hardwareSpec": ["osType": "iOS"]],
        ])
        let scope = FleetScope(excludesUnmanaged: true)
        func rebuilt() -> SecurityCloudCorrelation? {
            SecurityCloudPartModel.correlationUnderScope(
                read: SecurityRiskRow.read(dataDir: fixture.dataDir), profile: fixture.profile,
                demoMode: false, scope: scope)
        }
        XCTAssertNotNil(rebuilt(), "set up: a readable mobile list is matched")
        try damage("mobile-devices-list")
        XCTAssertNil(rebuilt())
    }

    /// The marker describes keys that left out as many Macs, with as many unflagged, and read the
    /// same sources; no other keys, and no marker of a day that did not scope the Macs.
    func testAMarkerDescribesOnlyKeysThatLeaveOutTheSameMacs() throws {
        let computers = try fixture.fixtureRows("computers")
        let compliance = try fixture.fixtureRows("device-compliance")
        let keys = try XCTUnwrap(FleetScope(excludesUnmanaged: true)
            .unmanagedKeys(computers: computers, compliance: compliance))
        let unreadableCompliance = try XCTUnwrap(FleetScope(excludesUnmanaged: true)
            .unmanagedKeys(computers: computers, compliance: nil))
        func marker(
            leftOut: Int? = keys.unmanagedCount, unknown: Int? = keys.unknownCount,
            unreadable: [String]? = nil, scoped: Bool = true
        ) -> RecordedFleetScope {
            RecordedFleetScope(
                macsKey: scoped ? RecordedFleetScope.unmanagedOut : nil, macsLeftOut: leftOut,
                macsUnknown: unknown, unreadableSources: unreadable)
        }
        XCTAssertTrue(marker().describes(keys))
        XCTAssertTrue(marker(unknown: nil).describes(keys) == (keys.unknownCount == 0))
        XCTAssertFalse(marker(leftOut: keys.unmanagedCount + 1).describes(keys))
        XCTAssertFalse(marker(unknown: keys.unknownCount + 1).describes(keys))
        XCTAssertFalse(marker(unreadable: ["compliance"]).describes(keys))
        XCTAssertTrue(marker(
            leftOut: unreadableCompliance.unmanagedCount,
            unknown: unreadableCompliance.unknownCount,
            unreadable: ["compliance"]).describes(unreadableCompliance))
        XCTAssertFalse(marker().describes(unreadableCompliance), "a source the day read is missing")
        XCTAssertFalse(marker(scoped: false).describes(keys))
        XCTAssertFalse(RecordedFleetScope(
            macsKey: "x", macsLeftOut: keys.unmanagedCount, macsUnknown: keys.unknownCount)
            .describes(keys), "a key that is not the writer's describes no keys")
        XCTAssertFalse(marker(leftOut: nil).describes(keys))
    }

    func testAWithheldProtectMatchKeepsTheEarlierShareAndTakesTheNewCount() {
        let summary = DailySummary(
            date: "2026-11-07", totalDevices: 10, fileVaultPct: 90, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", protectComputerCount: 5, protectMatched: .init(met: 4, of: 5))
        let withheld = ProtectSummaryFigures(
            computers: .init(count: 7, matched: nil, matchWithheld: true))
        let kept = summary.withEnvironment(products: nil, protect: withheld)
        XCTAssertEqual(kept.protectComputerCount, 7)
        XCTAssertEqual(kept.protectMatched, .init(met: 4, of: 5))
        let measured = ProtectSummaryFigures(computers: .init(count: 7, matched: nil))
        XCTAssertNil(summary.withEnvironment(products: nil, protect: measured).protectMatched,
                     "a match this run made as nothing to match replaces the earlier one")
    }

    func testADayKeptAsItWasLeavesNoKeysForTheFinalizeToCountUnder() throws {
        try fixture.install()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        XCTAssertNotNil(landed.scopeKeys, "set up: the first run built keys")
        let summaries = fixture.workspace.appendingPathComponent(
            "snapshots/summaries", isDirectory: true)
        let engine = ReportEngine(
            config: try ConfigLoader.loadFromString(FleetScopeWorkspace.configText),
            dataDir: fixture.dataDir)
        let outcome = ReportEngine.$landedSources.withValue(landed) {
            engine.emitSummaryJSON(
                summariesDir: summaries, liveKinds: [], day: FleetScopeWorkspace.day)
        }
        XCTAssertEqual(outcome, .keptExisting)
        XCTAssertNil(landed.scopeKeys, "the day on disk was counted by an earlier run")
    }

    /// The rebuild's write can fail (a full or locked-down volume); the file then still holds the
    /// earlier run's counts, so the keys the rebuild built must not reach the finalize.
    func testARebuildThatCannotBeWrittenLeavesNoKeysForTheFinalizeToCountUnder() throws {
        try XCTSkipIf(getuid() == 0, "a read-only directory does not stop root")
        try fixture.install()
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        XCTAssertNotNil(landed.scopeKeys, "set up: the first run built keys")
        let summaries = fixture.workspace.appendingPathComponent(
            "snapshots/summaries", isDirectory: true)
        // Readable and traversable but not writable: the atomic write cannot make its temp file.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: summaries.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: summaries.path)
        }
        let engine = ReportEngine(
            config: try ConfigLoader.loadFromString(FleetScopeWorkspace.configText),
            dataDir: fixture.dataDir)
        let outcome = ReportEngine.$landedSources.withValue(landed) {
            engine.emitSummaryJSON(
                summariesDir: summaries,
                liveKinds: ["computers", "security", "mobile-devices-list"],
                day: FleetScopeWorkspace.day)
        }
        XCTAssertEqual(outcome, .writeFailed)
        XCTAssertNil(landed.scopeKeys, "the day on disk is still the earlier run's")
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

/// The log lines a finalize sends, collected from whichever thread writes them.
private final class LineLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ text: String) { lock.withLock { stored.append(text) } }
    var all: [String] { lock.withLock { stored } }
    /// The `match left out` lines: finalize writes other `[info]` lines of its own.
    var leftOut: [String] { all.filter { $0.contains("match left out") } }
}
