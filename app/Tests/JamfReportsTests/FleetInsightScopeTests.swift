import XCTest
@testable import JamfReports

/// The Overview insight gives no prior for a figure counted over other devices on the two days.
final class FleetInsightScopeTests: XCTestCase {

    private static let mobileOut = RecordedFleetScope(
        macsKey: nil, mobileKey: RecordedFleetScope.unmanagedOut, mobileLeftOut: 8)

    /// A fleet with no Macs and no mobile figures, only a mobile device count.
    private func mobileOnly(
        _ date: String, devices: Int, scope: RecordedFleetScope? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 0, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "test",
            mobileDeviceCount: devices, fleetScope: scope)
    }

    private func fact(_ input: FleetInsightInput) throws -> FleetInsightInput.Fact {
        try XCTUnwrap(input.facts.first { $0.label == "Mobile devices (no Macs in this fleet)" })
    }

    func testTheMobileOnlyFactHasNoPriorAcrossAFlipOfTheSwitch() throws {
        let input = FleetInsightInput.fleet(
            current: mobileOnly("2026-12-02", devices: 4, scope: Self.mobileOut),
            previous: mobileOnly("2026-12-01", devices: 12))
        let mobile = try fact(input)
        XCTAssertEqual(mobile.value, .count(4))
        XCTAssertNil(mobile.prior, "12 counted every device, 4 counts the kept ones")
    }

    func testAMobileOnlyFleetWithEveryDeviceLeftOutIsNotSentAsZero() throws {
        let input = FleetInsightInput.fleet(
            current: mobileOnly("2026-12-02", devices: 0, scope: Self.mobileOut), previous: nil)
        XCTAssertEqual(
            try fact(input).value, .text("every mobile device is unmanaged and was left out"))
    }

    func testTheEnginesOwnDayWithEveryMobileDeviceLeftOutIsNotSentAsZero() throws {
        let fleet = try FleetScopeWorkspace(profile: "insight-all-out", test: self)
        let rows = try fleet.fixtureRows("mobile-devices-list").map { row in
            var row = row
            var general = row["general"] as? [String: Any] ?? [:]
            general["managed"] = false
            row["general"] = general
            return row
        }
        try fleet.write("mobile-devices-list", rows: rows)
        let day = try fleet.writeSummary(config: FleetScopeWorkspace.configText)
        XCTAssertTrue(day.mobileMeasuredEmpty, "set up: every device left out")
        XCTAssertEqual(
            try fact(FleetInsightInput.fleet(current: day, previous: nil)).value,
            .text("every mobile device is unmanaged and was left out"))
    }

    func testADayWithEveryMobileDeviceLeftOutIsNoPriorForTheMobileOnlyFact() throws {
        let input = FleetInsightInput.fleet(
            current: mobileOnly("2026-12-02", devices: 4, scope: Self.mobileOut),
            previous: mobileOnly("2026-12-01", devices: 0, scope: Self.mobileOut))
        XCTAssertNil(try fact(input).prior)
    }

    func testTheMobileOnlyFactKeepsItsPriorWhereBothDaysCountedAlike() throws {
        for scope in [nil, Self.mobileOut] {
            let input = FleetInsightInput.fleet(
                current: mobileOnly("2026-12-02", devices: 4, scope: scope),
                previous: mobileOnly("2026-12-01", devices: 12, scope: scope))
            XCTAssertEqual(try fact(input).prior, .count(12))
        }
    }
}
