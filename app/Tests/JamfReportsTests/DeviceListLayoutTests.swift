import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The Devices list at the minimum page width in demo mode, for a Jamf Pro and a Jamf School
/// workspace, grouped and ungrouped, with Needs attention on. `JRC_PREVIEW_OUT=<folder>` saves
/// each render as a PNG.
@MainActor
final class DeviceListLayoutTests: XCTestCase {
    func testJamfProUngrouped() async throws {
        try await render(DeviceQuery(predicates: [.needsAttention]), school: false, "pro-flat")
    }

    func testJamfProGroupedByReason() async throws {
        try await render(
            DeviceListView.needsAttention(true, in: DeviceQuery()), school: false, "pro-reason")
    }

    func testJamfProGroupedByDepartment() async throws {
        try await render(DeviceQuery(predicates: [.needsAttention], group: .department),
                         school: false, "pro-department")
    }

    func testJamfSchoolUngrouped() async throws {
        try await render(DeviceQuery(predicates: [.needsAttention]), school: true, "school-flat")
    }

    func testJamfSchoolGroupedByLocation() async throws {
        try await render(DeviceQuery(predicates: [.needsAttention], group: .location),
                         school: true, "school-location")
    }

    /// A group over `collapseOver` starts collapsed (its header only), a smaller one open; the
    /// table draws one column per listed column.
    func testABigGroupStartsCollapsedAndEveryColumnIsDrawn() async throws {
        func devices(_ prefix: String, _ count: Int) -> [FleetDevice] {
            (0..<count).map {
                FleetDevice(key: "\(prefix)\($0)", source: .jamfProComputer, platform: .macOS,
                            name: "\(prefix)\($0)", sourceID: "\($0)",
                            collected: DemoData.referenceDate)
            }
        }
        let big = devices("big", DeviceTable.collapseOver + 5)
        let small = devices("small", 3)
        let result = DeviceQueryResult(
            rows: big + small,
            groups: [DeviceGroup(name: "Big", rows: big, of: big.count + small.count),
                     DeviceGroup(name: "Small", rows: small, of: big.count + small.count)],
            total: big.count + small.count)
        let columns: [DeviceColumn] = [.name, .platform, .serial, .os]
        let table = DeviceTable(
            result: result, columns: columns, field: .department, staleRule: StaleRule(days: 30),
            sort: .constant(DeviceSort(column: DeviceSort.name, ascending: true)))
        let controller = NSHostingController(rootView: table.environment(\.colorScheme, .dark))
        controller.sizingOptions = []
        let host = controller.view
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        defer { window.contentViewController = nil }
        let deadline = Date().addingTimeInterval(10)
        var view: NSTableView?
        while Date() < deadline {
            host.layoutSubtreeIfNeeded()
            view = Self.tableView(in: host)
            if let view, view.numberOfRows > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let drawn = try XCTUnwrap(view, "no table")
        XCTAssertEqual(drawn.numberOfRows, 1 + 1 + small.count,
                       "the big group shows its header only, the small one its rows")
        XCTAssertEqual(drawn.numberOfColumns, columns.count)
    }

    private func render(_ query: DeviceQuery, school: Bool, _ name: String) async throws {
        let width = PageScaffold<EmptyView>.minSupportedWidth
        let workspace = WorkspaceStore(demoMode: true)
        if school { workspace.setProfile(DemoData.schoolWorkspace) }
        let page = DeviceListView(query: query)
            .environment(workspace)
            .environment(\.colorScheme, .dark)
            .background(Theme.Colors.winBG)
        let controller = NSHostingController(rootView: AnyView(page))
        controller.sizingOptions = []
        let host = controller.view
        host.frame = NSRect(x: 0, y: 0, width: width, height: 1100)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        defer { window.contentViewController = nil }

        // The store loads and the query applies off the main actor: wait for rows on screen.
        let deadline = Date().addingTimeInterval(30)
        var table: NSTableView?
        while Date() < deadline {
            host.layoutSubtreeIfNeeded()
            table = Self.tableView(in: host)
            if let table, table.numberOfRows > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let rows = try XCTUnwrap(table, "\(name): no table").numberOfRows
        XCTAssertGreaterThan(rows, 0, "\(name): the table has no rows")
        if school {
            XCTAssertTrue(workspace.fleetDevices.devices.allSatisfy { $0.source == .jamfSchool })
        }
        let needed = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)).width
        if let folder = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("devices-\(name).png"))
        }
        XCTAssertLessThanOrEqual(needed, width + 1, "\(name): the page needs \(Int(needed)) pt")
    }

    private static func tableView(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let table = tableView(in: child) { return table } }
        return nil
    }
}
