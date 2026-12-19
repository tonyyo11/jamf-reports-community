import Foundation
import XCTest
@testable import JamfReports

/// A population the fresh run measured as empty is measured (unmanaged-exclusion design,
/// Decision 6): every Mac, or every mobile device, was left out. The summary writer, the
/// same-day rebuild and the workspace merge must never hand that population the older day's
/// figures back beside a count of zero.
final class UnmanagedEmptyPopulationTests: XCTestCase {

    private static let out = RecordedFleetScope.unmanagedOut
    private let share = MobileSummary.Share(met: 3, of: 4)

    private func mobile() -> MobileSummary {
        var summary = MobileSummary(managed: 8, unmanaged: 0)
        summary.supervised = share
        summary.osCurrent = share
        summary.stale = 2
        summary.staleDays = 30
        return summary
    }

    /// A day that carries a value for every figure either population has, under `scope`.
    private func older(
        _ scope: RecordedFleetScope?,
        osMajor: [String: Int] = ["macOS 26": 20, "iOS 26": 8],
        osVersion: [String: Int] = ["macOS 26.1": 20, "iOS 26.1": 8]
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: 26, fileVaultPct: 90, compliancePct: 80,
            staleCount: 5, osCurrentPct: 70, crowdstrikePct: 60, patchPct: 50,
            source: "jamf-cli", sipPct: 91, firewallPct: 92, gatekeeperPct: 93,
            securityScore: 77, actionItemsP2: 4, mobileDeviceCount: 8,
            securityAgentCoverage: ["Agent": 50],
            mobile: mobile(), protectMatched: share, securityCloudDeviceCount: 4,
            securityCloudMatched: share,
            osMajorCounts: osMajor, modelFamilyCounts: ["MacBook Pro": 20],
            mobileFormFactorCounts: ["iPhone": 8],
            lastSeenBuckets: LastSeenBuckets(
                computers: .init(underOneDay: 20), mobile: .init(underOneDay: 8),
                mobilePlatforms: ["iOS": .init(underOneDay: 8)]),
            macsIdentityCertExpiringCount: 1, macsMultipleAdminsCount: 2, macsLowDiskCount: 3,
            changes: FleetChangeSummary(
                computers: ComputerChanges(currentCount: 26, priorCount: 25, joined: 1),
                benchmarks: BenchmarkChanges(newlyFailing: 2),
                patch: PatchChanges(startedFailing: 3)),
            staleRule: RecordedStaleRule(StaleRule(days: 30)),
            staleAges: StaleAgeCounts([(age: .days(40), flag: false)]),
            osVersionCounts: osVersion, fleetScope: scope)
    }

    private let keptBoth = RecordedFleetScope(
        macsKey: UnmanagedEmptyPopulationTests.out, mobileKey: UnmanagedEmptyPopulationTests.out,
        macsBase: "security", macsLeftOut: 4, mobileLeftOut: 2)

    /// This run's summary: no figure at all, as a population with no kept device reports.
    private func fresh(
        kept: Int, mobileCount: Int?, _ scope: RecordedFleetScope?
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: kept, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: mobileCount, fleetScope: scope)
    }

    // MARK: 40: filling

    func testEveryMobileDeviceLeftOutGetsNoMobileFigureFromTheOlderDay() {
        let scope = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 4,
            mobileLeftOut: 8)
        let filled = fresh(kept: 26, mobileCount: 0, scope).filling(from: older(keptBoth))
        XCTAssertEqual(filled.mobileDeviceCount, 0)
        XCTAssertNil(filled.mobile, "the morning's mobile figures are not this run's")
        XCTAssertNil(filled.mobileFormFactorCounts)
        XCTAssertNil(filled.lastSeenBuckets?.mobile)
        XCTAssertNil(filled.lastSeenBuckets?.mobilePlatforms)
        XCTAssertNil(filled.osMajorCounts?["iOS 26"])
        XCTAssertNil(filled.osVersionCounts?["iOS 26.1"])
        XCTAssertEqual(filled.fileVaultPct, 90, "the Macs were not measured empty: they still fill")
        XCTAssertEqual(filled.staleCount, 5)
        XCTAssertEqual(filled.lastSeenBuckets?.computers?.underOneDay, 20)
        XCTAssertEqual(filled.osMajorCounts?["macOS 26"], 20)
    }

    func testEveryMacLeftOutGetsNoMacFigureFromTheOlderDay() {
        let scope = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 26,
            mobileLeftOut: 2)
        let filled = fresh(kept: 0, mobileCount: 8, scope).filling(from: older(keptBoth))
        for (name, value) in [
            ("fileVault", filled.fileVaultPct), ("sip", filled.sipPct),
            ("firewall", filled.firewallPct), ("gatekeeper", filled.gatekeeperPct),
            ("osCurrent", filled.osCurrentPct), ("securityScore", filled.securityScore),
        ] {
            XCTAssertNil(value, "\(name) counts Macs and none is kept")
        }
        XCTAssertNil(filled.staleCount)
        XCTAssertNil(filled.staleRule)
        XCTAssertNil(filled.staleAges)
        XCTAssertNil(filled.staleSource)
        XCTAssertNil(filled.protectMatched)
        XCTAssertNil(filled.securityCloudMatched)
        XCTAssertNil(filled.modelFamilyCounts)
        XCTAssertNil(filled.lastSeenBuckets?.computers)
        XCTAssertNil(filled.osMajorCounts?["macOS 26"])
        XCTAssertNil(filled.osVersionCounts?["macOS 26.1"])
        XCTAssertNotNil(filled.mobile, "the mobile devices were not measured empty")
        XCTAssertEqual(filled.lastSeenBuckets?.mobile?.underOneDay, 8)
        XCTAssertEqual(filled.compliancePct, 80, "a whole-fleet figure still fills")
        XCTAssertEqual(filled.crowdstrikePct, 60)
        XCTAssertEqual(filled.patchPct, 50)
        XCTAssertEqual(filled.securityAgentCoverage, ["Agent": 50])
    }

    func testAPopulationWithNothingLeftOutIsNotMeasuredEmpty() {
        // Kept zero and nothing left out: no device was read, so the older figures stand.
        let nothingRead = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security")
        let filled = fresh(kept: 0, mobileCount: 0, nothingRead).filling(from: older(keptBoth))
        XCTAssertEqual(filled.fileVaultPct, 90)
        XCTAssertNotNil(filled.mobile)
    }

    func testAPopulationTheRunCouldNotScopeIsNotMeasuredEmpty() {
        let macsOnly = RecordedFleetScope(
            macsKey: Self.out, mobileKey: nil, macsBase: "security", macsLeftOut: 4)
        let filled = fresh(kept: 26, mobileCount: nil, macsOnly)
            .filling(from: older(RecordedFleetScope(macsKey: Self.out, mobileKey: nil)))
        XCTAssertEqual(filled.fileVaultPct, 90)
    }

    func testTheSwitchOffMeasuresNoPopulationEmpty() {
        let filled = fresh(kept: 0, mobileCount: 0, nil).filling(from: older(nil))
        XCTAssertEqual(filled.fileVaultPct, 90, "no marker: every figure fills as before")
        XCTAssertNotNil(filled.mobile)
    }

    func testTheSecurityCloudMatchedShareNeedsBothPopulationsToHaveMeasured() {
        // It counts Macs and mobile devices alike, so either population measured empty drops it.
        let mobileOut = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 4,
            mobileLeftOut: 8)
        let filled = fresh(kept: 26, mobileCount: 0, mobileOut).filling(from: older(keptBoth))
        XCTAssertNil(filled.securityCloudMatched)
        XCTAssertEqual(filled.protectMatched, share, "Protect counts Macs only")
    }

    // MARK: 40: the writer, over the fleet-scope fixture

    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(
            profile: "emptypop" + String(UUID().uuidString.lowercased().prefix(6)), test: self)
    }

    func testTheWriterRewritesADayWhoseMobileDevicesAreNowAllLeftOutWithNoMobileFigures() throws {
        try fixture.install()
        let morning = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertNotNil(morning.mobile, "set up: the morning kept eight mobile devices")
        try fixture.install(allMobileOut: true)
        let later = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(later.fleetScope?.mobileLeftOut, 10)
        XCTAssertEqual(later.mobileDeviceCount, 0)
        XCTAssertNil(later.mobile, "stored beside a count of 0, the morning's figures are wrong")
        XCTAssertNil(later.mobileFormFactorCounts)
        XCTAssertNil(later.lastSeenBuckets?.mobile)
        XCTAssertNotNil(later.fileVaultPct, "the Macs are still counted")
    }

    func testTheWriterRewritesADayWhoseMacsAreNowAllLeftOutWithNoMacFigures() throws {
        try fixture.install()
        let morning = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertNotNil(morning.fileVaultPct)
        XCTAssertNotNil(morning.staleCount)
        try fixture.install(allMacsOut: true)
        let later = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertEqual(later.totalDevices, 0)
        XCTAssertEqual(later.fleetScope?.macsLeftOut, 30)
        XCTAssertNil(later.fileVaultPct)
        XCTAssertNil(later.sipPct)
        XCTAssertNil(later.staleCount)
        XCTAssertNil(later.staleAges)
        XCTAssertNil(later.osCurrentPct)
        XCTAssertNil(later.modelFamilyCounts)
        XCTAssertNil(later.lastSeenBuckets?.computers)
        XCTAssertNotNil(later.mobile, "the mobile devices are still counted")
    }

    // MARK: 40 and 23: the parts a measured-empty or re-scoped day takes nothing of

    private var macsOut: RecordedFleetScope {
        RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 26,
            mobileLeftOut: 2)
    }

    func testAMacChangePartIsNotCarriedAcrossAChangeOfScope() {
        // Finding 23: the older day counted every Mac; this run (switch on) counted the kept ones.
        let filled = fresh(kept: 26, mobileCount: 8, keptBoth)
            .filling(from: older(nil))
        XCTAssertNil(filled.changes?.computers, "its counts are over another set of Macs")
        XCTAssertEqual(filled.changes?.benchmarks?.newlyFailing, 2, "compliance rules are not Macs")
        XCTAssertEqual(filled.changes?.patch?.startedFailing, 3)
    }

    func testAMacChangePartIsNotCarriedByAMacsMeasuredEmptyDay() {
        let filled = fresh(kept: 0, mobileCount: 8, macsOut).filling(from: older(keptBoth))
        XCTAssertNil(filled.changes?.computers)
        XCTAssertEqual(filled.changes?.benchmarks?.newlyFailing, 2)
        XCTAssertEqual(filled.changes?.patch?.startedFailing, 3)
    }

    func testTheWholeFleetCountsStillFillWhenEveryMacIsLeftOut() {
        let filled = fresh(kept: 0, mobileCount: 8, macsOut).filling(from: older(keptBoth))
        XCTAssertEqual(filled.macsLowDiskCount, 3)
        XCTAssertEqual(filled.macsIdentityCertExpiringCount, 1)
        XCTAssertEqual(filled.macsMultipleAdminsCount, 2)
        XCTAssertEqual(filled.actionItemsP2, 4)
    }

    func testAnEmptyPlatformMapIsNilNotAnEmptyObject() {
        // Every Mac left out and no mobile devices: the older day holds Mac keys only, none of
        // which is taken. The file must not gain `"osMajorCounts": {}`.
        let macsOnly = older(
            keptBoth, osMajor: ["macOS 26": 20], osVersion: ["macOS 26.1": 20])
        let filled = fresh(kept: 0, mobileCount: nil, macsOut).filling(from: macsOnly)
        XCTAssertNil(filled.osMajorCounts)
        XCTAssertNil(filled.osVersionCounts)
    }

    func testBothPopulationsMeasuredEmptyTakeNoPlatformMapAndNoLastSeenBucket() {
        let both = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 26,
            mobileLeftOut: 8)
        let filled = fresh(kept: 0, mobileCount: 0, both).filling(from: older(keptBoth))
        XCTAssertNil(filled.osMajorCounts)
        XCTAssertNil(filled.osVersionCounts)
        XCTAssertNil(filled.lastSeenBuckets)
        XCTAssertNil(filled.mobile)
        XCTAssertNil(filled.securityCloudMatched)
    }

    func testAChangeOfKeyAndAMeasuredEmptyPopulationTakeNothingOfIt() {
        // The older day counted every Mac (no marker); this one is scoped and all left out.
        let wholeMacs = RecordedFleetScope(macsKey: nil, mobileKey: Self.out, mobileLeftOut: 2)
        let filled = fresh(kept: 0, mobileCount: 8, macsOut).filling(from: older(wholeMacs))
        XCTAssertNil(filled.fileVaultPct)
        XCTAssertNil(filled.staleCount)
        XCTAssertNil(filled.osMajorCounts?["macOS 26"])
        XCTAssertNil(filled.securityScore)
        XCTAssertNotNil(filled.mobile, "the mobile devices were counted the same way on both days")
    }

    func testAPopulationWithDevicesKeptStillFillsWhenTheScopesAgree() {
        let filled = fresh(kept: 26, mobileCount: 8, keptBoth).filling(from: older(keptBoth))
        XCTAssertEqual(filled.fileVaultPct, 90)
        XCTAssertEqual(filled.staleCount, 5)
        XCTAssertEqual(filled.osMajorCounts?["macOS 26"], 20)
        XCTAssertNotNil(filled.mobile)
    }

    // MARK: 3: the whole-fleet figures of a day with no kept Mac

    private static let agentsYAML = FleetScopeWorkspace.configText + """
        security_agents:
          - name: Falcon
            column: Falcon State
            connected_value: connected
        """

    private func patchRow() -> [String: Any] {
        ["title": "Safari", "id": "1", "on_latest": 8, "on_other": 2, "total": 10,
         "latest": "26.1", "compliance_pct": "80.0"]
    }

    func testAFleetWhoseMacsAreAllLeftOutAndHasNoMobileKeepsItsWholeFleetFigures() throws {
        try fixture.install(allMacsOut: true)
        try FileManager.default.removeItem(
            at: fixture.dataDir.appendingPathComponent("mobile-devices-list"))
        try fixture.write("patch-status", rows: [patchRow()])
        try fixture.write("ea-results", rows: (1...3).map {
            GoldenFleetWorkspace.eaRow(
                device: "Fleet-Mac-0\($0)", ea: "Falcon State", value: "connected")
        })
        let day = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(day.totalDevices, 0)
        XCTAssertEqual(day.fleetScope?.macsLeftOut, 30, "set up: every Mac is left out")
        XCTAssertEqual(day.patchPct, 80, "Decision 4: patch coverage is a whole-fleet figure")
        XCTAssertEqual(day.securityAgentCoverage?["Falcon"], 10, "3 of the 30 Macs reporting")
        XCTAssertNil(day.fileVaultPct, "the Mac figures still wait for a kept Mac")
        XCTAssertNil(day.staleCount)
    }

    func testAFleetWhoseMacsAreAllLeftOutAndHasMobileKeepsItsWholeFleetFigures() throws {
        try fixture.install(allMacsOut: true)
        try fixture.write("patch-status", rows: [patchRow()])
        let day = try fixture.writeSummary(config: Self.agentsYAML)
        XCTAssertEqual(day.totalDevices, 0)
        XCTAssertNotNil(day.mobile)
        XCTAssertEqual(day.patchPct, 80)
    }

    // MARK: 24 and 25: the rewrite gate

    /// A day with no Macs kept and every one left out, with the mobile figures it kept.
    private func allMacsOutDay() -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: 8, mobile: mobile(),
            fleetScope: RecordedFleetScope(
                macsKey: Self.out, mobileKey: Self.out, macsLeftOut: 30, mobileLeftOut: 2))
    }

    func testASwitchOffMobileOnlyRunDoesNotReplaceADayThatMeasuredEveryMacLeftOut() {
        let offRun = DailySummary(
            date: "2026-12-02", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", collectionSources: ["mobile-devices-list": "live"],
            mobileDeviceCount: 10, mobile: mobile(), fleetScope: nil)
        XCTAssertFalse(
            ReportEngine.freshSummaryIsBetter(existing: allMacsOutDay(), fresh: offRun),
            "the day counted its Macs (all left out); a run that read none is no replacement")
    }

    func testARunThatLeftEveryMobileDeviceOutReplacesAWholeFleetMobileCount() {
        // The morning counted the mobile devices whole fleet (or could not scope them); this
        // run scoped them and every one is left out, so it has a key and a count of 0 but no
        // figure. No source is live, so only the scope gate can rewrite the day.
        let morning = DailySummary(
            date: "2026-12-02", totalDevices: 26, fileVaultPct: 90, compliancePct: nil,
            staleCount: 5, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: 10, mobile: mobile(),
            fleetScope: RecordedFleetScope(
                macsKey: Self.out, mobileKey: nil, macsBase: "security", macsLeftOut: 4))
        let rerun = fresh(
            kept: 26, mobileCount: 0,
            RecordedFleetScope(
                macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 4,
                mobileLeftOut: 10))
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(existing: morning, fresh: rerun))
    }

    func testALaterRunThatKeepsMobileDevicesRewritesADayWhoseMobileWasMeasuredEmpty() {
        let allOut = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 4,
            mobileLeftOut: 10)
        let morning = fresh(kept: 26, mobileCount: 0, allOut)
        let later = DailySummary(
            date: "2026-12-02", totalDevices: 26, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: 8, mobile: mobile(), fleetScope: keptBoth)
        XCTAssertTrue(ReportEngine.freshSummaryIsBetter(existing: morning, fresh: later))
    }

    func testAnUnchangedAllMobileLeftOutRerunStillKeepsTheDay() {
        let scope = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 4,
            mobileLeftOut: 10)
        let morning = fresh(kept: 26, mobileCount: 0, scope)
        XCTAssertFalse(ReportEngine.freshSummaryIsBetter(
            existing: morning, fresh: fresh(kept: 26, mobileCount: 0, scope)))
    }

    // MARK: 40: the workspace merge

    func testAMergedDayTakesNoMobileFigureForAPopulationTheTargetMeasuredEmpty() throws {
        // `WorkspaceMergeExecutor` fills the target day from the source day through `filling`.
        let scope = RecordedFleetScope(
            macsKey: Self.out, mobileKey: Self.out, macsBase: "security", macsLeftOut: 4,
            mobileLeftOut: 8)
        let merged = fresh(kept: 26, mobileCount: 0, scope).filling(from: older(keptBoth))
        XCTAssertNil(merged.mobile)
        XCTAssertNil(merged.mobileFormFactorCounts)
        // The executor writes `filled` through this encoder and a later run decodes it.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let reread = try SummaryJSONParser.decode(try encoder.encode(merged))
        XCTAssertNil(reread.mobile)
        XCTAssertNil(reread.mobileFormFactorCounts)
        XCTAssertEqual(reread.fleetScope?.mobileKey, Self.out)
    }
}
