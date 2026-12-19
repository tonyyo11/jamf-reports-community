import XCTest
@testable import JamfReports

/// A rollup weighs each figure by the Macs it was measured over (`devices.exclude_unmanaged`,
/// design Decision 4): a whole-fleet figure by every Mac, a scoped one by the kept Macs, and a
/// `security` share of a day that recorded `securityWholeFleet` by the Macs its aggregate held.
final class FleetRollupWeightTests: XCTestCase {

    private static let keptOut = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 90)
    /// The aggregate was Managed Computers already: the 10 Macs it holds are the kept ones.
    private static let managedOnly = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security:managed-only",
        securityWholeFleet: true, macsLeftOut: 90)
    private static let wholeSecurity = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security",
        securityWholeFleet: true, macsLeftOut: 90)

    private func day(
        _ date: String, devices: Int, patch: Double? = nil, fileVault: Double? = nil,
        osCurrent: Double? = nil, score: Double? = nil, compliance: Double? = nil,
        bands: [String: MSCPBandCounts]? = nil, scope: RecordedFleetScope? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: fileVault, compliancePct: compliance,
            staleCount: nil, osCurrentPct: osCurrent, crowdstrikePct: nil, patchPct: patch,
            source: "jamf-cli", securityScore: score, mscpBands: bands, fleetScope: scope)
    }

    private func metric(_ rollup: FleetRollup, _ key: String) throws -> FleetRollup.Metric {
        try XCTUnwrap(rollup.metrics.first { $0.key == key })
    }

    private func model(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) throws -> FleetWorkbookModel {
        try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: members, lookbackDays: 1, timestamp: "t"))
    }

    // MARK: Finding 32: a whole-fleet figure weighs every Mac

    /// 100 Macs with 90 left out: 10 are kept, and a patch figure measured over 100 weighs 100.
    func testAPatchFigureWeighsTheKeptAndTheLeftOutMacs() throws {
        let scoped = day("2026-12-02", devices: 10, patch: 100, scope: Self.keptOut)
        let other = day("2026-12-02", devices: 100, patch: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [scoped, other], previous: [])
        XCTAssertEqual(try XCTUnwrap(metric(rollup, "patch").value), 50, accuracy: 0.0001)
    }

    func testAPatchChangeIsZeroWhenTheFleetDidNotMoveButTheSwitchDid() throws {
        let before = [day("2026-12-01", devices: 100, patch: 100),
                      day("2026-12-01", devices: 100, patch: 0)]
        let after = [day("2026-12-02", devices: 10, patch: 100, scope: Self.keptOut),
                     day("2026-12-02", devices: 100, patch: 0)]
        let patch = try metric(
            FleetRollup.compute(groupName: "g", current: after, previous: before), "patch")
        XCTAssertEqual(try XCTUnwrap(patch.previous), 50, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(patch.delta), 0, accuracy: 0.0001,
                       "both days weigh a workspace by its whole fleet")
    }

    func testTheCountsAndTheScopedFiguresStayOnTheKeptMacs() throws {
        let scoped = day("2026-12-02", devices: 10, osCurrent: 100, scope: Self.keptOut)
        let other = day("2026-12-02", devices: 10, osCurrent: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [scoped, other], previous: [])
        XCTAssertEqual(try XCTUnwrap(metric(rollup, "osCurrent").value), 50, accuracy: 0.0001)
        XCTAssertEqual(try metric(rollup, "devices").value, 20)
    }

    func testAWorkbookTrendPointWeighsPatchAndOSCurrentByTheirOwnPopulation() throws {
        let built = try model([
            ("a", [day("2026-12-02", devices: 10, patch: 100, osCurrent: 100, scope: Self.keptOut)]),
            ("b", [day("2026-12-02", devices: 100, patch: 0, osCurrent: 0)]),
        ])
        let point = try XCTUnwrap(built.trend.first)
        XCTAssertEqual(try XCTUnwrap(point.patchPct), 50, accuracy: 0.0001, "whole fleet: 100 + 100")
        XCTAssertEqual(try XCTUnwrap(point.osCurrentPct), 100.0 * 10 / 110, accuracy: 0.0001,
                       "kept Macs: 10 + 100")
    }

    func testABandComplianceFigureWeighsEveryMac() throws {
        let bands = ["cis": MSCPBandCounts(pass: 1, low: 0, medLow: 0, medium: 0, high: 0, noData: 0)]
        let built = try model([
            ("a", [day("2026-12-02", devices: 10, compliance: 100, bands: bands, scope: Self.keptOut)]),
            ("b", [day("2026-12-02", devices: 100, compliance: 0, bands: bands)]),
        ])
        let group = try XCTUnwrap(built.bandGroups.first)
        XCTAssertEqual(try XCTUnwrap(group.compliancePct), 50, accuracy: 0.0001)
    }

    /// A managed-only aggregate is what the switch-off day weighed, so a patch figure over it
    /// weighs the kept Macs on both sides of the flip.
    func testAManagedOnlyAggregateWeighsAWholeFleetFigureByTheMacsItHeld() throws {
        let managedOnly = day("2026-12-02", devices: 10, patch: 100, compliance: 100,
                              scope: Self.managedOnly)
        let other = day("2026-12-02", devices: 10, patch: 0, compliance: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [managedOnly, other], previous: [])
        XCTAssertEqual(try XCTUnwrap(metric(rollup, "patch").value), 50, accuracy: 0.0001)
        let before = day("2026-12-01", devices: 10, patch: 100)
        let flipped = FleetRollup.compute(
            groupName: "g", current: [managedOnly, other], previous: [before, other])
        XCTAssertEqual(try XCTUnwrap(metric(flipped, "patch").delta), 0, accuracy: 0.0001)
        let bands = ["cis": MSCPBandCounts(pass: 1, low: 0, medLow: 0, medium: 0, high: 0, noData: 0)]
        let withBands = day("2026-12-02", devices: 10, compliance: 100, bands: bands,
                            scope: Self.managedOnly)
        let otherBands = day("2026-12-02", devices: 10, compliance: 0, bands: bands)
        let group = try XCTUnwrap(model([("a", [withBands]), ("b", [otherBands])]).bandGroups.first)
        XCTAssertEqual(try XCTUnwrap(group.compliancePct), 50, accuracy: 0.0001)
    }

    /// Macs the writer could not scope record no left-out count: the day's total is the whole
    /// aggregate for every reach.
    func testAMarkerWithNoLeftOutCountWeighsTheDayTotal() throws {
        let unscoped = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)
        let summary = day("2026-12-02", devices: 40, scope: unscoped)
        for reach in [ScopeReach.macs, .mobile, .security, .macsAndMobile, .none] {
            XCTAssertEqual(summary.rollupWeight(reach), 40, "\(reach)")
        }
    }

    // MARK: Finding 33: the left-out count is added only where the aggregate held those Macs

    func testAManagedOnlyAggregateIsNotWeighedPlusTheMacsItNeverHeld() throws {
        let managedOnly = day("2026-12-02", devices: 10, fileVault: 100, scope: Self.managedOnly)
        let other = day("2026-12-02", devices: 10, fileVault: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [managedOnly, other], previous: [])
        XCTAssertEqual(try XCTUnwrap(metric(rollup, "fileVault").value), 50, accuracy: 0.0001,
                       "an aggregate of 10 weighs 10, not 100")
        let point = try XCTUnwrap(model([
            ("a", [managedOnly]), ("b", [other])]).trend.first)
        XCTAssertEqual(try XCTUnwrap(point.fileVaultPct), 50, accuracy: 0.0001)
    }

    func testAWholeFleetAggregateStillWeighsTheMacsLeftOutOfTheKeptCount() throws {
        let whole = day("2026-12-02", devices: 10, fileVault: 100, scope: Self.wholeSecurity)
        let other = day("2026-12-02", devices: 100, fileVault: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [whole, other], previous: [])
        XCTAssertEqual(try XCTUnwrap(metric(rollup, "fileVault").value), 50, accuracy: 0.0001,
                       "the aggregate held all 100 Macs")
    }

    /// `rollupWeight` reads the managed-only form the writer records, so the two must agree.
    func testTheWriterRecordsTheSuffixTheWeightReads() throws {
        let dir = TestFixtures.dir("fleet-scope")
        func rows(_ kind: String) throws -> [[String: Any]] {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(kind)/\(kind).json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }
        let on = FleetScope(excludesUnmanaged: true)
        let keys = on.unmanagedKeys(
            computers: try rows("computers"), compliance: try rows("device-compliance"))
        func recorded(aggregate: Int) throws -> RecordedFleetScope {
            try XCTUnwrap(SummaryScopeRun(
                scope: on, keys: keys, aggregate: aggregate, base: "security",
                overview: try rows("overview")).recorded)
        }
        // The overview's Managed Computers is 26: an aggregate of 26 is that already.
        let managedOnly = try XCTUnwrap(try recorded(aggregate: 26).macsBase)
        XCTAssertTrue(managedOnly.hasSuffix(DailySummary.managedOnlyBaseSuffix), managedOnly)
        let whole = try XCTUnwrap(try recorded(aggregate: 30).macsBase)
        XCTAssertFalse(whole.hasSuffix(DailySummary.managedOnlyBaseSuffix), whole)
    }

    // MARK: The score

    /// The workbook's score row has no prior, and no change, across a day on which the switch
    /// changed which Macs the score counts.
    func testTheScorePriorIsWithheldAcrossAFlipOfTheSwitchAndKeptWithoutOne() throws {
        let recounted = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 90)
        func score(_ days: [DailySummary]) throws -> FleetRollup.Metric {
            try XCTUnwrap(model([("a", days)]).universal.first { $0.key == "securityScore" })
        }
        let flipped = try score([day("2026-12-01", devices: 100, score: 60),
                                 day("2026-12-02", devices: 10, score: 80, scope: recounted)])
        XCTAssertEqual(try XCTUnwrap(flipped.value), 80, accuracy: 0.0001)
        XCTAssertNil(flipped.previous)
        XCTAssertNil(flipped.delta)
        let steady = try score([day("2026-12-01", devices: 10, score: 60, scope: recounted),
                                day("2026-12-02", devices: 10, score: 80, scope: recounted)])
        XCTAssertEqual(try XCTUnwrap(steady.previous), 60, accuracy: 0.0001)
    }

    /// A recounted day's score reads the kept Macs for its security factors and every Mac for
    /// the patch, agent and mSCP factors: no one population, so it weighs the kept Macs.
    func testARecountedScoreWeighsTheKeptMacs() throws {
        let recounted = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 90)
        let scoped = day("2026-12-02", devices: 10, score: 100, scope: recounted)
        let other = day("2026-12-02", devices: 100, score: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [scoped, other], previous: [])
        XCTAssertEqual(try XCTUnwrap(metric(rollup, "securityScore").value), 100.0 * 10 / 110,
                       accuracy: 0.0001)
        let point = try XCTUnwrap(model([("a", [scoped]), ("b", [other])]).trend.first)
        XCTAssertEqual(try XCTUnwrap(point.securityScore), 100.0 * 10 / 110, accuracy: 0.0001)
    }

    /// A day whose shares could not be recounted read every score input over its whole aggregate,
    /// so the Fleet Trend weighs its score as the rollup row does.
    func testAWholeFleetScoreIsWeighedAlikeInTheRollupAndTheTrend() throws {
        let whole = day("2026-12-02", devices: 10, score: 100, scope: Self.wholeSecurity)
        let other = day("2026-12-02", devices: 100, score: 0)
        let rollup = FleetRollup.compute(groupName: "g", current: [whole, other], previous: [])
        let row = try XCTUnwrap(metric(rollup, "securityScore").value)
        XCTAssertEqual(row, 50, accuracy: 0.0001)
        let point = try XCTUnwrap(model([("a", [whole]), ("b", [other])]).trend.first)
        XCTAssertEqual(try XCTUnwrap(point.securityScore), row, accuracy: 0.0001)
    }

    // MARK: Nothing changes with the switch off

    func testWithNoMarkerEveryFigureWeighsTheDayTotal() throws {
        let one = day("2026-12-02", devices: 30, patch: 90, fileVault: 90, osCurrent: 90, score: 90)
        let two = day("2026-12-02", devices: 10, patch: 50, fileVault: 50, osCurrent: 50, score: 50)
        let rollup = FleetRollup.compute(groupName: "g", current: [one, two], previous: [])
        for key in ["patch", "fileVault", "osCurrent", "securityScore"] {
            XCTAssertEqual(try XCTUnwrap(metric(rollup, key).value), 80, accuracy: 0.0001, key)
        }
    }
}
