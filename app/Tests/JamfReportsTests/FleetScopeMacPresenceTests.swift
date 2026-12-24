import Foundation
import XCTest
@testable import JamfReports

/// Mac presence is a whole-fleet fact (unmanaged-exclusion design, Decision 6): a Mac the scope
/// left out is still a Mac, so a day whose kept count is zero still has Macs. Every screen that
/// asks "does this fleet have Macs" asks `EnvironmentComposition.hasMacs`.
@MainActor
final class FleetScopeMacPresenceTests: XCTestCase {

    private let allOut = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 4)

    /// A day on which the scope left every Mac out (kept count 0), beside mobile devices.
    private func allMacsLeftOut(_ date: String = "2026-12-17") throws -> DailySummary {
        try DailySummary(
            date: date, totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: 6, mobile: MobileSummary(managed: 6, unmanaged: 0))
            .recording(allOut)
    }

    private func noMacsAtAll(_ date: String = "2026-12-17") -> DailySummary {
        DailySummary(
            date: date, totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobileDeviceCount: 6, mobile: MobileSummary(managed: 6, unmanaged: 0))
    }

    // MARK: The one rule

    func testAKeptCountOrALeftOutCountMeansMacs() {
        XCTAssertTrue(EnvironmentComposition.hasMacs(kept: 3, leftOut: nil))
        XCTAssertTrue(EnvironmentComposition.hasMacs(kept: 0, leftOut: 4))
        XCTAssertFalse(EnvironmentComposition.hasMacs(kept: 0, leftOut: 0))
        XCTAssertFalse(EnvironmentComposition.hasMacs(kept: 0, leftOut: nil))
    }

    func testTheRuleReadsASummaryMarker() throws {
        XCTAssertTrue(EnvironmentComposition.hasMacs(try allMacsLeftOut()))
        XCTAssertFalse(EnvironmentComposition.hasMacs(noMacsAtAll()))
    }

    // MARK: The School workbook's Trends row

    func testTheTrendsRowShowsAMeasuredZeroForADayEveryMacWasLeftOut() throws {
        let leftOut = SchoolDashboard.trendCells(try allMacsLeftOut())
        XCTAssertEqual(leftOut[1], .count(0), "the Macs column is the kept count, measured")
        XCTAssertNil(SchoolDashboard.trendCells(noMacsAtAll())[1], "no Macs leaves it blank")
    }

    // MARK: The Trends heading

    func testTheMacHeadingStaysWhenTheNewestDayLeftEveryMacOut() throws {
        let platforms = TrendPlatforms.ordered([try allMacsLeftOut()])
        XCTAssertEqual(platforms.map(\.key), [TrendPlatforms.macKey])
        XCTAssertEqual(platforms.first?.devices, 0)
        XCTAssertEqual(TrendPlatforms.ordered([noMacsAtAll()]).map(\.key), [])
    }

    func testAZeroMacHeadingIsNoLensChoice() throws {
        let platforms = TrendPlatforms.ordered([try allMacsLeftOut()])
        XCTAssertEqual(TrendPlatforms.lensChoices(platforms), [])
    }

    // MARK: Outreach

    private func records(_ state: String, _ count: Int) -> [DeviceInventoryRecord] {
        (1...count).map {
            var record = DeviceInventoryRecord.empty(id: "\(state)\($0)", source: "test")
            record.name = "\(state)\($0)"
            record.managedState = state
            record.daysSinceContact = 5
            return record
        }
    }

    func testOutreachSaysEveryMacIsLeftOutNotThatThereIsNoInventory() {
        let snapshot = StaleDeviceService.snapshot(
            from: records("Unmanaged", 3), dataCollectedDate: Date(),
            scope: FleetScopeWorkspace.on)
        XCTAssertEqual(OutreachView.emptyKind(snapshot), .everyMacLeftOut([]))
    }

    func testOutreachWithNoInventoryStillOffersTheCollect() {
        let none = StaleDeviceService.snapshot(from: [], dataCollectedDate: nil, scope: .whole)
        XCTAssertEqual(OutreachView.emptyKind(none), .noInventory)
        let noneOn = StaleDeviceService.snapshot(
            from: [], dataCollectedDate: nil, scope: FleetScopeWorkspace.on)
        XCTAssertEqual(OutreachView.emptyKind(noneOn), .noInventory)
    }

    func testOutreachWithKeptMacsHasNoEmptyState() {
        let kept = StaleDeviceService.snapshot(
            from: records("Managed", 2), dataCollectedDate: Date(),
            scope: FleetScopeWorkspace.on)
        XCTAssertNil(OutreachView.emptyKind(kept))
    }
}
