import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// A link's query reaches the Devices list once, and the list states what a link left it.
@MainActor
final class DeviceListLinkTests: XCTestCase {
    /// The list takes a link's query once, on appear and while showing, and a workspace switch
    /// drops a link's filter, whose change list or stamps belong to the old workspace.
    func testTheListTakesALinkOnceAndDropsItOnAWorkspaceSwitch() async throws {
        let workspace = WorkspaceStore(demoMode: true)
        await workspace.loadFleetDevices()
        let patch = DeviceQuery(predicates: [.reading(.patchFailures, .some)])
        let priority = DeviceQuery(predicates: [.reading(.fileVault, .off)])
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
        let stale = DeviceQuery(predicates: [.reason(.stale)])
        workspace.takeDeviceLink(stale.navigationUserInfo(), destination: .devices)
        XCTAssertEqual(workspace.pendingDeviceQuery, stale)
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

    /// The scope's predicate rides on the list's query, never on the user's: it is neither a
    /// filter that stops "nothing to do" nor one that ends the link's own list.
    func testTheFleetScopeIsNotAFilterTheUserChose() {
        let scope = FleetScope(excludesUnmanaged: true)
        let attention = DeviceQuery(predicates: [.needsAttention])
        XCTAssertTrue(DeviceListView.onlyNeedsAttention(scope.queryScope(attention)))
        let link = DeviceQuery(platforms: [.macOS], predicates: [.reason(.stale)])
        XCTAssertTrue(DeviceListView.isAsLinked(scope.queryScope(link), link))
        XCTAssertTrue(DeviceListView.isAsLinked(link, scope.queryScope(link)))
        XCTAssertFalse(DeviceListView.isAsLinked(
            scope.queryScope(DeviceQuery(platforms: [.macOS], predicates: [.reason(.noJamfBinary)])),
            link))
        XCTAssertEqual(DeviceListView.withoutScope(scope.queryScope(link)), link)
        XCTAssertEqual(scope.queryScope(scope.queryScope(link)), scope.queryScope(link),
                       "a link a scoped count opened is not scoped twice")
    }

    /// A link's figure is compared with the list only while the list is still the link's.
    func testTheDifferenceLineIsOnlyForTheLinksOwnList() {
        let link = DeviceQuery(platforms: [.macOS], predicates: [.reason(.stale)])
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
        var query = DeviceQuery(predicates: [.anyOf([.reading(.fileVault, .off), .reading(.sip, .off)])])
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
