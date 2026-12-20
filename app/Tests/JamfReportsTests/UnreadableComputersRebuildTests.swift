import XCTest
@testable import JamfReports

/// A rebuild of the day with the switch on whose `computers` file cannot be read: finalize leaves
/// the match out (`matchWithheld`) because no Mac can be placed, and the day's earlier share is
/// the only one it has, so `filling` must not drop it for a marker that names `computers`
/// unreadable. A rebuild that read `computers` and left out other Macs still drops it.
final class UnreadableComputersRebuildTests: XCTestCase {
    private let protect = MobileSummary.Share(met: 4, of: 5)
    private let cloud = MobileSummary.Share(met: 9, of: 12)

    private func marker(
        macsLeftOut: Int, mobileLeftOut: Int? = 2, unreadable: [String]? = nil
    ) -> RecordedFleetScope {
        RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
            macsLeftOut: macsLeftOut, mobileLeftOut: mobileLeftOut, unreadableSources: unreadable)
    }

    private func day(
        _ scope: RecordedFleetScope?, protect: MobileSummary.Share? = nil,
        securityCloud: MobileSummary.Share? = nil
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-18", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: 6, protectMatched: protect,
            securityCloudMatched: securityCloud, fleetScope: scope)
    }

    private var morning: DailySummary {
        day(marker(macsLeftOut: 1), protect: protect, securityCloud: cloud)
    }

    func testARebuildThatCannotReadComputersKeepsTheDaysEarlierSharesAndFinalizeMarksThem() {
        let rebuilt = day(marker(macsLeftOut: 0, unreadable: ["computers"]))
        let filled = rebuilt.filling(from: morning)
        XCTAssertEqual(filled.protectMatched, protect)
        XCTAssertEqual(filled.securityCloudMatched, cloud)

        let finalized = filled.withEnvironment(
            products: nil,
            protect: ProtectSummaryFigures(
                computers: .init(count: 7, matched: nil, matchWithheld: true)),
            securityCloud: SecurityCloudSummaryFigures(
                count: 7, matched: nil, riskCounts: nil, matchWithheld: true))
        XCTAssertEqual(finalized.protectMatched, protect)
        XCTAssertEqual(finalized.securityCloudMatched, cloud)
        XCTAssertEqual(finalized.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
    }

    func testARebuildThatReadComputersAndLeftOutOtherMacsStillDropsTheEarlierShares() {
        let filled = day(marker(macsLeftOut: 0)).filling(from: morning)
        XCTAssertNil(filled.protectMatched, "other Macs than the marker beside it names")
        XCTAssertNil(filled.securityCloudMatched)
    }

    func testAnUnreadableComputersFileDoesNotCarryASecurityCloudShareAcrossOtherMobileDevices() {
        let rebuilt = day(marker(macsLeftOut: 0, mobileLeftOut: 5, unreadable: ["computers"]))
        let filled = rebuilt.filling(from: morning)
        XCTAssertEqual(filled.protectMatched, protect, "the Mac side is the unreadable one")
        XCTAssertNil(filled.securityCloudMatched, "its mobile side counts other devices")
    }

    func testAnUnreadableComplianceSourceIsStillABasisChange() {
        let same = day(marker(macsLeftOut: 1)).filling(from: morning)
        XCTAssertEqual(same.protectMatched, protect, "control: the same marker carries it")
        let filled = day(marker(macsLeftOut: 1, unreadable: ["compliance"])).filling(from: morning)
        XCTAssertNil(filled.protectMatched, "only the unreadable set differs")
        XCTAssertNil(filled.securityCloudMatched)
    }

    func testADayWithNoMarkerCarriesNothingToARebuildThatCannotReadComputers() {
        let unmarked = day(nil, protect: protect, securityCloud: cloud)
        let filled = day(marker(macsLeftOut: 0, unreadable: ["computers"])).filling(from: unmarked)
        XCTAssertNil(filled.protectMatched, "the morning's basis is not known")
        XCTAssertNil(filled.securityCloudMatched)
    }
}
