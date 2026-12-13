import Foundation
import XCTest
@testable import JamfReports

/// A Jamf School, Protect-only or mobile-only workspace has no `computers` snapshot, so it gets
/// no Management card, no Management match in Devices and no workbook tab.
final class ManagementProductGateTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    /// A data folder holding one snapshot kind and nothing else.
    private func dataDir(holding kind: String) throws -> URL {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dir = root.appendingPathComponent("data", isDirectory: true)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: kind, dataDir: dir, at: GoldenFleetClock.anchorNoon(),
            rows: [["name": "x", "hostname": "x", "serialNumber": "S1"]])
        return dir
    }

    private func assertNothingManagement(kind: String) throws {
        let dir = try dataDir(holding: kind)
        // No Mac was read from it: the inventory is empty and the reader had nothing to warn of.
        let inventory = DeviceInventorySnapshot.empty
        XCTAssertNil(
            ManagementCard.load(
                dataDir: dir, inventory: inventory, warningDays: 90, diskLevels: .defaults), kind)
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(""), dataDir: dir, workbook: Workbook())
        XCTAssertThrowsError(try dash.writeManagementHealth(), kind)
        XCTAssertNil(dash.workbook.sheet(named: "Management Health"), kind)
    }

    func testAJamfSchoolWorkspaceHasNoManagementSurface() throws {
        try assertNothingManagement(kind: "school-devices")
    }

    func testAProtectOnlyWorkspaceHasNoManagementSurface() throws {
        try assertNothingManagement(kind: "protect-computers")
    }

    func testAMobileOnlyWorkspaceHasNoManagementSurface() throws {
        try assertNothingManagement(kind: "mobile-devices-list")
    }

    /// The device store gives a Jamf School, Protect-only or mobile-only workspace no
    /// management reason, so every Management query lists nothing; a Jamf Pro Mac with a gap
    /// does match, so the empty answers are the gate's. Protect devices join Macs and are never
    /// listed alone, so a Protect-only workspace lists none.
    func testTheDeviceStoreGivesThoseWorkspacesNoManagementMatch() {
        func derived(school: Bool, protect: Bool, mobile: MobileFleetService.Snapshot,
                     macs: [DeviceInventoryRecord] = []) -> [FleetDevice] {
            let source = FleetDeviceStore.Source(
                workspace: "gate", demoMode: false, school: school, protect: protect)
            var facts = FleetDeviceStore.Facts(source: source, stamps: [:])
            if school {
                facts = DemoData.fleetDeviceFacts(school: true, into: facts)
            } else {
                FleetDeviceStore.jamfProFacts(
                    into: &facts, inventory: .empty, patchCollected: false, mobile: mobile,
                    sites: [:], protect: .empty)
                facts.macRecords = macs
            }
            let rules = DeviceRules(
                staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)
            return FleetDeviceStore.derive(facts, rules: rules)
        }
        let workspaces = [
            ("school", derived(school: true, protect: false, mobile: .empty)),
            ("protect-only", derived(school: false, protect: true, mobile: .empty)),
            ("mobile-only", derived(school: false, protect: false,
                                    mobile: DemoData.makeDemoSnapshot())),
        ]
        XCTAssertFalse(workspaces[0].1.isEmpty, "the School demo lists devices")
        XCTAssertTrue(workspaces[1].1.isEmpty, "Protect-only lists no device of its own")
        XCTAssertFalse(workspaces[2].1.isEmpty, "the mobile demo lists devices")

        var mac = DeviceInventoryRecord.empty(id: "m1", source: "test")
        mac.managedState = "Managed"
        mac.daysSinceContact = 1
        var gap = ManagementFacts(item: [:])
        gap.userApprovedMDM = false
        mac.management = gap
        let pro = derived(school: false, protect: false, mobile: .empty, macs: [mac])
        let gapQuery = DeviceQuery(predicates: [.reason(.management(.notUserApproved))])
        XCTAssertEqual(gapQuery.apply(to: pro, resolved: .none).rows.count, 1,
                       "a Jamf Pro Mac with a gap matches")
        for (name, devices) in workspaces {
            XCTAssertTrue(devices.allSatisfy(\.managementFindings.isEmpty), name)
            for finding in ManagementHealth.Finding.allCases {
                let query = DeviceQuery(predicates: [.reason(.management(finding))])
                XCTAssertTrue(query.apply(to: devices, resolved: .none).rows.isEmpty,
                              "\(name) \(finding)")
            }
        }
    }

    func testManagementFilterFindsNothingAmongMacsWithoutFacts() {
        var record = DeviceInventoryRecord.empty(id: "a", source: "test")
        record.managedState = "Managed"
        let health = ManagementHealth(
            records: [record], rule: StaleRule(days: 30), now: Date(), sections: .empty,
            diskLevels: .defaults)
        XCTAssertFalse(health.judgedAnything)
        XCTAssertFalse(health.needsAttention(record))
    }

    func testLoadReadsTheEnrollmentSnapshotFromAnExplicitDataFolder() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dir = root.appendingPathComponent("data", isDirectory: true)
        let now = Date()
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: 10, to: now) ?? now
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        let text = String(
            format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-enrollment-instances", dataDir: dir, at: GoldenFleetClock.anchorNoon(),
            rows: [["name": "Placeholder", "tokenExpirationDate": text]])
        let card = ManagementCard.load(
            dataDir: dir, inventory: .empty, warningDays: 90, diskLevels: .defaults, now: now)
        XCTAssertEqual(card?.tokens.count, 1)
        XCTAssertEqual(card?.tokens.first?.tone, .warning)
        XCTAssertNil(ManagementCard.load(
            dataDir: dir, inventory: .empty, warningDays: 90, diskLevels: .defaults,
            now: now)?.inventoryNote)
        // An unresolved folder reads as could not be read, never as not collected.
        XCTAssertEqual(
            ManagementCard.load(
                dataDir: nil, inventory: .empty, warningDays: 90, diskLevels: .defaults
            )?.tokenNote,
            "Automated Device Enrollment token: could not be read")
    }

    /// The safety net reads only where the environment has Jamf Pro, whatever is on disk.
    func testTheSafetyNetLoadsOnlyForJamfPro() throws {
        let dir = try dataDir(holding: ReportEngine.adeDevicesKind)
        let inventory = DeviceInventorySnapshot.empty
        XCTAssertNil(ManagementCard.load(
            dataDir: dir, inventory: inventory, warningDays: 90, diskLevels: .defaults,
            hasJamfPro: false))
        XCTAssertNotNil(ManagementCard.load(
            dataDir: dir, inventory: inventory, warningDays: 90, diskLevels: .defaults,
            hasJamfPro: true)?.safetyNet)
    }
}
