import XCTest
@testable import JamfReports

/// Mac presence is the whole fleet (design Decision 4, as in `EnvironmentComposition`): a fleet
/// whose Macs were all left out by `devices.exclude_unmanaged` still has Macs, so the model
/// input says they were left out instead of saying there are none. Model input stays English.
final class FleetInsightMacPresenceTests: XCTestCase {

    private static let allLeftOut = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 7)
    private static let everyMacLeftOut = "Macs counted (every Mac is unmanaged and was left out)"

    private func day(
        macs: Int, scope: RecordedFleetScope? = nil, mobile: MobileSummary? = nil,
        mobileCount: Int? = nil
    ) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: mobileCount, mobile: mobile, fleetScope: scope)
    }

    private func text(_ summary: DailySummary) -> String {
        FleetInsightInput.fleet(current: summary, previous: nil).promptContext()
    }

    func testEveryMacLeftOutIsSaidAndNotCalledNoMacs() {
        let context = text(day(macs: 0, scope: Self.allLeftOut, mobile: MobileSummary(
            managed: 8, unmanaged: 0)))
        XCTAssertTrue(context.contains("- \(Self.everyMacLeftOut): 0"), context)
        XCTAssertFalse(context.contains("no Macs in this fleet"), context)
        XCTAssertTrue(context.contains("- Managed mobile devices: 8"), context)
    }

    /// With no mobile summary the Mac fact still states the situation, and the mobile-only
    /// stand-in ("no Macs in this fleet") is not sent.
    func testTheMobileOnlyStandInIsNotSentForAFleetWhoseMacsWereAllLeftOut() {
        let input = FleetInsightInput.fleet(
            current: day(macs: 0, scope: Self.allLeftOut, mobileCount: 5), previous: nil)
        XCTAssertEqual(input.facts.map(\.label), [Self.everyMacLeftOut])
        XCTAssertFalse(input.promptContext().contains("no Macs in this fleet"))
    }

    // MARK: Unchanged

    func testAFleetWithKeptMacsGetsTheMacCountOnly() {
        let input = FleetInsightInput.fleet(
            current: day(macs: 12, scope: Self.allLeftOut, mobile: MobileSummary(
                managed: 8, unmanaged: 0)), previous: nil)
        XCTAssertEqual(input.facts.first?.label, "Macs")
        XCTAssertFalse(input.promptContext().contains(Self.everyMacLeftOut))
    }

    /// No marker, or a marker that recorded no left-out Macs: nothing shows a Mac, so the fleet
    /// still reads as one with no Macs.
    func testAFleetWithNoMacsStillSaysSo() {
        let noCount = RecordedFleetScope(macsKey: nil, securityWholeFleet: true)
        for scope in [nil, noCount, RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 0)] {
            let context = text(day(macs: 0, scope: scope, mobile: MobileSummary(
                managed: 8, unmanaged: 0)))
            XCTAssertTrue(context.contains("Managed mobile devices (no Macs in this fleet)"), context)
            XCTAssertFalse(context.contains(Self.everyMacLeftOut), context)
        }
        let standIn = FleetInsightInput.fleet(current: day(macs: 0, mobileCount: 5), previous: nil)
        XCTAssertEqual(standIn.facts.first?.label, "Mobile devices (no Macs in this fleet)")
    }
}
