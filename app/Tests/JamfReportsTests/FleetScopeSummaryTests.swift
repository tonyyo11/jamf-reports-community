import Foundation
import XCTest
@testable import JamfReports

/// The summary writer over the fleet-scope fixture (30 Macs: 4 unmanaged, 2 with no managed
/// state, one pair sharing a serial, a security row with no serial; 10 mobile devices, 2
/// unmanaged) with `devices.exclude_unmanaged` on. The default-off twin is
/// `FleetScopeDefaultOffTests`.
final class FleetScopeSummaryTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!
    private var summariesDir: URL!

    private static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ScopeOn-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        try install(["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func install(_ kinds: [String]) throws {
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
        for kind in kinds {
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let file = target.appendingPathComponent("\(kind)_\(stamp).json")
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.copyItem(
                at: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json"), to: file)
        }
    }

    /// Replaces one installed snapshot with `object`.
    private func replace(_ kind: String, with object: Any) throws {
        let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
        let file = dataDir.appendingPathComponent(kind, isDirectory: true)
            .appendingPathComponent("\(kind)_\(stamp).json")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
    }

    private func fixture(_ kind: String) throws -> Any {
        try JSONSerialization.jsonObject(
            with: Data(contentsOf: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json")))
    }

    private let on = "devices:\n  exclude_unmanaged: true\n"

    private func summary(config yaml: String? = nil) throws -> DailySummary {
        let config = try yaml.map { try ConfigLoader.loadFromString($0) } ?? ReportConfig()
        try? FileManager.default.removeItem(at: summariesDir)
        let engine = ReportEngine(config: config, dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summariesDir,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day),
            .wrote)
        let file = summariesDir.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    // MARK: Agreement

    func testTheKeptFiguresAreTheFixtureWithoutItsFourUnmanagedMacsAndTwoMobileDevices() throws {
        let whole = try summary()
        let kept = try summary(config: on)
        XCTAssertEqual(whole.totalDevices, 30)
        XCTAssertEqual(kept.totalDevices, 26)
        let scope = try XCTUnwrap(kept.fleetScope)
        XCTAssertEqual(scope.key, RecordedFleetScope.unmanagedOut)
        XCTAssertEqual(scope.macsKey, RecordedFleetScope.unmanagedOut)
        XCTAssertEqual(scope.mobileKey, RecordedFleetScope.unmanagedOut)
        XCTAssertEqual(scope.macsLeftOut, 4)
        XCTAssertEqual(scope.macsUnknown, 2, "Mac 5 has no flag and Mac 6's text does not parse")
        XCTAssertEqual(scope.mobileLeftOut, 2)
        XCTAssertFalse(scope.securityWholeFleet)
        XCTAssertEqual(scope.macsBase, "security", "30 is Managed 26 plus Unmanaged 4")
        XCTAssertEqual(whole.mobileDeviceCount, 10)
        XCTAssertEqual(kept.mobileDeviceCount, 8)
        XCTAssertEqual(kept.mobile?.devices, 8)
        XCTAssertEqual(kept.mobile?.unmanaged, 0, "the unmanaged bucket holds only what was kept")
    }

    func testTheSecuritySharesAreRecountedOverTheKeptMacs() throws {
        // Hand count from the fixture: the four unmanaged Macs read FileVault, SIP and Gatekeeper
        // off and Firewall off, so no left-out Mac reads a control on and each on-count stays.
        // Over 26 kept Macs, less Mac 10 (never inventoried, so never on) and the kept Macs whose
        // row reads off: FileVault 25 on, one off (Mac 12) -> min(25, 26 - 1 - 1) = 24;
        // SIP 26 on, none off -> min(26, 25) = 25; Gatekeeper the same 25; Firewall 13 on,
        // 13 kept rows off -> min(13, 26 - 1 - 13) = 12.
        let kept = try summary(config: on)
        XCTAssertEqual(kept.fileVaultPct, 92.3)
        XCTAssertEqual(kept.sipPct, 96.2)
        XCTAssertEqual(kept.gatekeeperPct, 96.2)
        XCTAssertEqual(kept.firewallPct, 46.2)
        let whole = try summary()
        XCTAssertEqual(whole.fileVaultPct, 80)
        XCTAssertEqual(whole.firewallPct, 40)
    }

    func testActionItemsAndTheCompliancePercentStayWholeFleet() throws {
        let whole = try summary()
        let kept = try summary(config: on)
        XCTAssertEqual(kept.actionItemsP0, whole.actionItemsP0, "a product count: class A")
        XCTAssertEqual(kept.actionItemsP1, whole.actionItemsP1)
        XCTAssertEqual(kept.compliancePct, whole.compliancePct, "the proxy counts every device row")
        XCTAssertEqual(kept.complianceIsProxy, whole.complianceIsProxy)
    }

    func testTheStaleCountAndAgesAreOverTheKeptRows() throws {
        let whole = try summary()
        let kept = try summary(config: on)
        let wholeAges = try XCTUnwrap(whole.staleAges)
        let keptAges = try XCTUnwrap(kept.staleAges)
        // Mac 3 has no contact date, so the ages hold 29 of the 30; the unmanaged Macs 1 and 2
        // (100 days) and Mac 4 (3 days) leave.
        XCTAssertEqual(wholeAges.total, 29)
        XCTAssertEqual(keptAges.total, 26)
        XCTAssertLessThan(try XCTUnwrap(kept.staleCount), try XCTUnwrap(whole.staleCount),
                          "two unmanaged Macs are 100 days stale")
    }

    func testTheMapsCountOnlyTheKeptMacsAndMobileDevices() throws {
        let kept = try summary(config: on)
        XCTAssertNil(kept.osMajorCounts?["macOS 12"], "the four unmanaged Macs run macOS 12")
        XCTAssertEqual(kept.modelFamilyCounts?["MacBook Air"], 26)
        let mobileTotal = (kept.osMajorCounts ?? [:]).filter { !$0.key.hasPrefix("macOS") }
            .values.reduce(0, +)
        XCTAssertEqual(mobileTotal, 8)
    }

    // MARK: The aggregate base

    func testWhenTheSecurityTotalIsManagedOnlyNothingIsSubtractedAndTheAgentDenominatorIsWhole()
        throws {
        // The aggregate equals Managed Computers (26): the four are already out of it.
        var security = try XCTUnwrap(fixture("security") as? [[String: Any]])
        var summaryRow = security[0]
        var data = try XCTUnwrap(summaryRow["data"] as? [String: Any])
        data["total_devices"] = 26
        summaryRow["data"] = data
        security[0] = summaryRow
        try replace("security", with: security)
        let kept = try summary(config: on)
        XCTAssertEqual(kept.totalDevices, 26, "subtracting 4 would remove them twice")
        let scope = try XCTUnwrap(kept.fleetScope)
        XCTAssertEqual(scope.macsBase, "security:managed-only")
        XCTAssertEqual(scope.macsLeftOut, 4, "the left-out count is still shown")
    }

    func testAManagedOnlyAggregateGivesTheSameActionItemsWithTheSwitchOnAndOff() throws {
        // The on-counts cover 26 Macs; a denominator of 26 + 4 would read each left-out Mac as
        // a failure of every control.
        var security = try XCTUnwrap(fixture("security") as? [[String: Any]])
        var summaryRow = security[0]
        var data = try XCTUnwrap(summaryRow["data"] as? [String: Any])
        data["total_devices"] = 26
        summaryRow["data"] = data
        security[0] = summaryRow
        try replace("security", with: security)
        let whole = try summary()
        let kept = try summary(config: on)
        XCTAssertEqual(kept.fleetScope?.macsBase, "security:managed-only")
        XCTAssertNotNil(whole.actionItemsP0)
        XCTAssertEqual(kept.actionItemsP0, whole.actionItemsP0)
        XCTAssertEqual(kept.actionItemsP1, whole.actionItemsP1)
    }

    func testNoOverviewMeansTheBaseIsUnknownAndTheMacsAreNotCounted() throws {
        try FileManager.default.removeItem(
            at: dataDir.appendingPathComponent("overview", isDirectory: true))
        let kept = try summary(config: on)
        XCTAssertEqual(kept.totalDevices, 30, "the aggregate stands: whole fleet")
        let scope = try XCTUnwrap(kept.fleetScope)
        XCTAssertNil(scope.macsKey, "subtracting 4 could remove them twice")
        XCTAssertNil(scope.macsLeftOut)
    }

    func testMoreRowsLeftOutThanTheAggregateHoldsIsNotCountedNotZero() throws {
        var security = try XCTUnwrap(fixture("security") as? [[String: Any]])
        var summaryRow = security[0]
        var data = try XCTUnwrap(summaryRow["data"] as? [String: Any])
        data["total_devices"] = 3
        summaryRow["data"] = data
        security[0] = summaryRow
        try replace("security", with: security)
        let kept = try summary(config: on)
        XCTAssertEqual(kept.totalDevices, 3, "the aggregate stands: whole fleet")
        let scope = try XCTUnwrap(kept.fleetScope)
        XCTAssertNil(scope.macsKey, "uncounted is its own basis")
        XCTAssertNil(scope.macsLeftOut)
        XCTAssertTrue(scope.securityWholeFleet)
        XCTAssertEqual(scope.mobileKey, RecordedFleetScope.unmanagedOut)
    }

    func testEveryMacLeftOutIsAMeasuredDayWithNoMacFigure() throws {
        var computers = try XCTUnwrap(fixture("computers") as? [[String: Any]])
        // Macs 7 and 8 share a serial, so neither can be placed; give Mac 8 its own.
        var hardware = computers[7]["hardware"] as? [String: Any] ?? [:]
        hardware["serialNumber"] = "FXTR0208FS"
        computers[7]["hardware"] = hardware
        for index in computers.indices {
            var general = computers[index]["general"] as? [String: Any] ?? [:]
            var management = general["remoteManagement"] as? [String: Any] ?? [:]
            management["managed"] = false
            general["remoteManagement"] = management
            computers[index]["general"] = general
        }
        try replace("computers", with: computers)
        var compliance = try XCTUnwrap(fixture("device-compliance") as? [[String: Any]])
        for index in compliance.indices { compliance[index]["managed"] = false }
        compliance[7]["serial"] = "FXTR0208FS"
        try replace("device-compliance", with: compliance)
        try FileManager.default.removeItem(
            at: dataDir.appendingPathComponent("mobile-devices-list"))
        let kept = try summary(config: on)
        XCTAssertEqual(kept.totalDevices, 0)
        XCTAssertNil(kept.fileVaultPct, "no Mac is kept: no share, never 0%")
        XCTAssertNil(kept.staleCount)
        let scope = try XCTUnwrap(kept.fleetScope)
        XCTAssertEqual(scope.macsKey, RecordedFleetScope.unmanagedOut)
        XCTAssertEqual(scope.macsLeftOut, 30)
    }

    // MARK: Unreadable sources

    func testNoReadableMacSourceIsAnUncountedDayAndStaysWholeFleet() throws {
        try FileManager.default.removeItem(at: dataDir.appendingPathComponent("computers"))
        try FileManager.default.removeItem(at: dataDir.appendingPathComponent("device-compliance"))
        let kept = try summary(config: on)
        XCTAssertEqual(kept.totalDevices, 30, "no keys: the aggregate stands")
        let scope = try XCTUnwrap(kept.fleetScope)
        XCTAssertNil(scope.macsKey)
        XCTAssertNil(scope.macsLeftOut)
        XCTAssertTrue(scope.securityWholeFleet, "the shares really are whole fleet")
        XCTAssertEqual(kept.sipPct, try summary().sipPct)
    }

    func testSwitchOffWritesNoMarker() throws {
        XCTAssertNil(try summary().fleetScope)
        XCTAssertNil(try summary(config: "devices:\n  exclude_unmanaged: false\n").fleetScope)
    }
}
