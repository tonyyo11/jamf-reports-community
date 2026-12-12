import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// An old Computers link opens the Devices list on the same Macs the Computers screen listed:
/// each `DeviceFilter` case against `DevicesView.buildRows` on the demo fleet.
@MainActor
final class DeviceLegacyLinkTests: XCTestCase {
    private let rule = StaleRule(days: 30)
    private let now = DemoData.referenceDate

    /// The demo Macs plus one for each old filter the demo leaves empty: stale, a contact gap,
    /// no Jamf binary, and SIP, the firewall and Gatekeeper off.
    private func macs() throws -> [DeviceInventoryRecord] {
        let base = try XCTUnwrap(DemoData.deviceSnapshot.devices.first)
        let day: (Int) -> Date = { self.now.addingTimeInterval(-Double($0) * 86_400) }
        var next = 9_000
        func mac(
            _ name: String, _ change: (inout DeviceInventoryRecord) -> Void
        ) -> DeviceInventoryRecord {
            var record = base
            next += 1
            (record.id, record.jamfID, record.udid) = ("\(next)", "\(next)", "UDID-\(name)")
            (record.name, record.serial) = (name, "SER\(name.uppercased())")
            (record.carriesDates, record.patchFailures) = (true, [])
            (record.checkInDate, record.inventoryDate) = (day(1), day(1))
            record.contactDate = day(1)
            record.daysSinceContact = 1
            change(&record)
            return record
        }
        return DemoData.deviceSnapshot.devices + [
            mac("old") { r in
                (r.checkInDate, r.inventoryDate, r.contactDate) = (day(90), day(90), day(90))
                r.daysSinceContact = 90
            },
            mac("gap") { r in r.checkInDate = day(20); r.daysSinceContact = 20 },
            mac("nobinary") { r in
                (r.checkInDate, r.daysSinceContact, r.lastContact) = (nil, nil, "")
                (r.managedState, r.neverInventoried, r.inventoryDate) = ("Unmanaged", true, nil)
            },
            mac("sipoff") { $0.sip = "off" },
            mac("fwoff") { $0.firewall = "off" },
            mac("gkoff") { $0.gatekeeper = "off" },
        ]
    }

    private func oldRows(
        _ filter: DevicesView.DeviceFilter, _ records: [DeviceInventoryRecord],
        noPrestage: Set<String> = []
    ) -> Set<String> {
        let health = ManagementHealth(records: records, rule: rule, warningDays: 30, now: now)
        let rows = DevicesView.buildRows(
            devices: records, query: "", osFilter: nil, filter: filter, sortOrder: [],
            policy: .default, staleRule: rule, contactGapDays: 7, now: now,
            needsManagementAttention: { health.needsAttention($0) },
            inNoPrestage: {
                HardwareEncryption.serialKey($0.serial).map(noPrestage.contains) ?? false
            },
            searchableText: { $0.searchableText.lowercased() },
            risk: { record in
                let judged = FleetDeviceStore.judged(record)
                return RiskScoringService.risk(
                    for: judged, readings: SecurityControlPolicy.default.readings(of: judged),
                    policy: .default, staleRule: self.rule, now: self.now)
            })
        return Set(rows.map { FleetDeviceConverters.key(mac: $0.device) })
    }

    private var rules: DeviceRules {
        DeviceRules(staleRule: rule, contactGapDays: 7, securityPolicy: .default,
                    certWarningDays: 30, securityAgent: nil)
    }

    /// Every filter but No prestage, which needs the store's safety net (the next test).
    func testEachOldFilterListsTheSameMacs() throws {
        let source = FleetDeviceStore.Source(
            workspace: "demo", demoMode: true, school: false, protect: true)
        var facts = DemoData.fleetDeviceFacts(
            school: false, into: FleetDeviceStore.Facts(source: source, stamps: [:]))
        facts.macRecords = try macs()
        facts.judgedAt[.jamfProComputer] = now
        let devices = FleetDeviceStore.derive(facts, rules: rules)
        let records = facts.macRecords
        for filter in DevicesView.DeviceFilter.allCases where filter != .noPrestage {
            let expected = oldRows(filter, records)
            let query = DeviceQuery(legacy: filter, change: nil, stamps: nil)
            XCTAssertEqual(query.platforms, [.macOS], filter.rawValue)
            let listed = Set(query.apply(to: devices, resolved: .none).rows.map(\.key))
            XCTAssertEqual(listed, expected, filter.rawValue)
            XCTAssertFalse(expected.isEmpty, "\(filter.rawValue) matches no Mac, so proves nothing")
            if filter != .all {
                XCTAssertLessThan(expected.count, records.count, filter.rawValue)
            }
        }
    }

    func testANoPrestageLinkListsTheSameMacs() async throws {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules, demoMode: true, products: .demo)
        let keys = try XCTUnwrap(DemoData.safetyNet).noPrestageKeys
        let expected = oldRows(.noPrestage, store.macRecords, noPrestage: keys)
        XCTAssertFalse(expected.isEmpty)
        let stamps = EnrollmentSafetyNet.Stamps(devices: now, scope: now, computers: now)
        let query = DeviceQuery(legacy: .noPrestage, change: nil, stamps: stamps)
        XCTAssertEqual(query.predicates, [.noPrestage(stamps)], "the link's stamps are kept")
        let listed = query.apply(to: store.devices, resolved: await store.resolve(query))
        XCTAssertEqual(Set(listed.rows.map(\.key)), expected)
    }

    func testAChangeListWinsOverAFilter() {
        let filter = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                  baselineStamp: "20261012T080000")
        let query = DeviceQuery(legacy: .stale, change: filter, stamps: nil)
        XCTAssertEqual(query.predicates, [.change(filter)])
        XCTAssertEqual(query.platforms, [.macOS])
    }

    func testANavigationCarriesItsQueryOrItsOldValues() throws {
        let carried = DeviceQuery(predicates: [.reason(.jailbroken)])
        XCTAssertEqual(
            DeviceQuery.pending(from: carried.navigationUserInfo(), destination: .devices), carried)
        let old = DevicesView.DeviceFilter.stale.navigationUserInfo()
        XCTAssertEqual(DeviceQuery.pending(from: old, destination: .devices)?.predicates,
                       [.reason(.stale)])
        XCTAssertNil(DeviceQuery.pending(from: old, destination: .audit), "another tab")
        XCTAssertNil(DeviceQuery.pending(from: ["tab": "devices"], destination: .devices),
                     "a plain visit keeps the list as it was")
    }

    func testARefusedLinkIsToldAndAnUnreadOneFallsBackToItsOldValues() {
        var bad = DeviceQuery(predicates: [.change(ChangeFilter(
            kind: .joined, currentStamp: "../x", baselineStamp: "20261012T080000"))])
            .navigationUserInfo()
        XCTAssertNil(DeviceQuery.pending(from: bad, destination: .devices))
        XCTAssertTrue(DeviceQuery.refusedLink(bad, destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(bad, destination: .audit))
        bad[DeviceQuery.userInfoKey] = "{not json"
        bad[DevicesView.DeviceFilter.userInfoKey] = DevicesView.DeviceFilter.stale.rawValue
        XCTAssertTrue(DeviceQuery.refusedLink(bad, destination: .devices))
        XCTAssertEqual(DeviceQuery.pending(from: bad, destination: .devices)?.predicates,
                       [.reason(.stale)])
        XCTAssertFalse(DeviceQuery.refusedLink(
            DeviceQuery().navigationUserInfo(), destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(["tab": "devices"], destination: .devices))
    }

    /// The list takes a link's query once, on appear and while showing, and a workspace switch
    /// drops a link's filter, whose change list or stamps belong to the old workspace.
    func testTheListTakesALinkOnceAndDropsItOnAWorkspaceSwitch() async throws {
        let workspace = WorkspaceStore(demoMode: true)
        await workspace.loadFleetDevices()
        let patch = DeviceQuery(legacy: .patch, change: nil, stamps: nil)
        let priority = DeviceQuery(legacy: .priorityAction, change: nil, stamps: nil)
        let count = { (query: DeviceQuery) in
            query.apply(to: workspace.fleetDevices.devices, resolved: .none).total
        }
        XCTAssertNotEqual(count(patch), count(priority))
        let all = count(DeviceQuery())
        XCTAssertLessThan(count(patch), all, "the hand-off must change the list")
        XCTAssertLessThan(count(priority), all)
        workspace.pendingDeviceQuery = patch
        let controller = NSHostingController(rootView: AnyView(
            DeviceListView().environment(workspace)))
        controller.sizingOptions = []
        controller.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 900)
        let window = NSWindow(contentRect: controller.view.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        defer { window.contentViewController = nil }

        let view = controller.view
        let store = workspace.fleetDevices
        try await waitForRows(count(patch), in: view, store: store, "on appear")
        XCTAssertNil(workspace.pendingDeviceQuery, "taken once")
        workspace.pendingDeviceQuery = priority
        try await waitForRows(count(priority), in: view, store: store, "while showing")
        XCTAssertNil(workspace.pendingDeviceQuery)

        workspace.setProfile(DemoData.schoolWorkspace)
        await workspace.loadFleetDevices()
        try await waitForRows(DemoData.schoolSnapshot.devices.count, in: view, store: store,
                              "a School workspace lists all its devices, not the old link's Macs")
    }

    private func waitForRows(
        _ expected: Int, in view: NSView, store: FleetDeviceStore, _ name: String
    ) async throws {
        let deadline = Date().addingTimeInterval(30)
        var rows = -1
        while Date() < deadline {
            view.layoutSubtreeIfNeeded()
            rows = Self.tableView(in: view)?.numberOfRows ?? -1
            if rows == expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("\(name): \(rows) rows, expected \(expected); store \(store.state), "
                + "\(store.devices.count) devices")
    }

    private static func tableView(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let table = tableView(in: child) { return table } }
        return nil
    }

    func testTheStoreTakesALinkAndToldOfARefusedOne() {
        let workspace = WorkspaceStore(demoMode: true)
        let stale = [DevicesView.DeviceFilter.userInfoKey: DevicesView.DeviceFilter.stale.rawValue]
        workspace.takeDeviceLink(stale, destination: .devices)
        XCTAssertEqual(workspace.pendingDeviceQuery?.predicates, [.reason(.stale)])
        XCTAssertNil(workspace.toast)
        let bad: [AnyHashable: Any] = [DeviceQuery.userInfoKey: "{not json"]
        workspace.takeDeviceLink(bad, destination: .devices)
        XCTAssertNil(workspace.pendingDeviceQuery)
        XCTAssertEqual(workspace.toast?.style, .warning)
        workspace.pendingDeviceQuery = DeviceQuery()
        workspace.setProfile(DemoData.schoolWorkspace)
        XCTAssertNil(workspace.pendingDeviceQuery, "a switch drops the old workspace's link")
    }

    /// "No device needs attention" only when Needs attention alone narrows the list: a search
    /// or platform on top that matches nothing says so, and keeps Look up on the server.
    func testAnEmptyListSaysNothingToDoOnlyForNeedsAttentionAlone() {
        var query = DeviceQuery(predicates: [.needsAttention])
        XCTAssertTrue(DeviceListView.onlyNeedsAttention(query))
        query.search = "  "
        XCTAssertTrue(DeviceListView.onlyNeedsAttention(query), "blank search narrows nothing")
        query.search = "zzz"
        XCTAssertFalse(DeviceListView.onlyNeedsAttention(query))
        query.search = ""
        query.platforms = [.iOS]
        XCTAssertFalse(DeviceListView.onlyNeedsAttention(query))
        XCTAssertFalse(DeviceListView.onlyNeedsAttention(
            DeviceQuery(predicates: [.needsAttention, .reason(.stale)])))
        XCTAssertFalse(DeviceListView.onlyNeedsAttention(DeviceQuery()))
    }

    /// A link's figure is compared with the list only while the list is still the link's.
    func testTheDifferenceLineIsOnlyForTheLinksOwnList() {
        let link = DeviceQuery(legacy: .stale, change: nil, stamps: nil)
        XCTAssertTrue(DeviceListView.isAsLinked(link, link))
        var sorted = link
        sorted.sort = DeviceSort(column: DeviceSort.name, ascending: false)
        sorted.group = .department
        XCTAssertTrue(DeviceListView.isAsLinked(sorted, link), "sort and group change no count")
        var searched = link
        searched.search = "lab"
        XCTAssertFalse(DeviceListView.isAsLinked(searched, link))
        var narrowed = link
        narrowed.predicates.append(.needsAttention)
        XCTAssertFalse(DeviceListView.isAsLinked(narrowed, link))
        var widened = link
        widened.platforms = []
        XCTAssertFalse(DeviceListView.isAsLinked(widened, link))
        XCTAssertFalse(DeviceListView.isAsLinked(link, nil), "no link, no line")
    }

    func testShowAllDevicesClearsALinkButKeepsTheSort() {
        var query = DeviceQuery(legacy: .security, change: nil, stamps: nil)
        query.search = "lab"
        query.sort = DeviceSort(column: DeviceSort.name, ascending: false)
        XCTAssertTrue(DeviceListView.hasLinkFilters(query))
        let all = DeviceListView.showingAll(query)
        XCTAssertEqual(all, DeviceQuery(sort: query.sort))
        XCTAssertFalse(DeviceListView.hasLinkFilters(all))
        XCTAssertFalse(DeviceListView.hasLinkFilters(DeviceQuery(predicates: [.needsAttention])),
                       "Needs attention has its own toggle")
        XCTAssertTrue(DeviceListView.hasLinkFilters(DeviceQuery(platforms: DevicePlatform.mobile)),
                      "the Overview's mobile tile opens on a platform alone")
    }
}
