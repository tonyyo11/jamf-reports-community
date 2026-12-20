import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import JamfReports

/// The device list's timings on synthetic fleets (spec Non-Functional Requirements). Opt-in:
/// `JRC_DEVICE_PERF=<profile>[,<profile>…]` with `JRC_TEST_WORKSPACES_ROOT` at the fleets' root.
/// Measure an optimised build: `swift test -c release -Xswiftc -enable-testing
/// -Xswiftc -DDEBUG --filter DeviceListPerformanceTests` (the DEBUG seams the tests need are
/// compiled in, the code is optimised). Prints one line per measure; asserts nothing about time.
@MainActor
final class DeviceListPerformanceTests: XCTestCase {
    func testStoreLoadApplyAndMemory() async throws {
        let profiles = (ProcessInfo.processInfo.environment["JRC_DEVICE_PERF"] ?? "")
            .split(separator: ",").map(String.init)
        try XCTSkipIf(profiles.isEmpty, "Set JRC_DEVICE_PERF to measure")
        let rules = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        for profile in profiles {
            let before = Self.footprint()
            let store = FleetDeviceStore()
            let start = ContinuousClock.now
            await store.load(workspace: profile, rules: rules, demoMode: false, products: products)
            let load = ContinuousClock.now - start
            let added = Double(Self.footprint().peak - before.now) / 1_048_576
            XCTAssertFalse(store.devices.isEmpty, "\(profile): \(store.unreadable)")
            print("[perf] \(profile): \(store.devices.count) devices, load \(load), "
                  + "peak added \(Int(added)) MB, unreadable \(store.unreadable)")
            let queries: [(String, DeviceQuery)] = [
                ("all", DeviceQuery()),
                ("needs attention by reason", DeviceQuery(predicates: [.needsAttention],
                                                          group: .reason)),
                ("by department", DeviceQuery(group: .department)),
                ("search", DeviceQuery(search: "7")),
            ]
            for (name, query) in queries {
                let inputs = await store.resolve(query)
                let clock = ContinuousClock.now
                let result = query.apply(to: store.devices, resolved: inputs)
                let took = ContinuousClock.now - clock
                let largest = result.groups?.map(\.rows.count).max()
                print("[perf] \(profile) apply \(name): \(took), \(result.total) rows"
                      + (largest.map { ", largest group \($0)" } ?? ""))
            }
        }
    }

    /// The loader's parallel conversion equals an in-order one on each fleet's newest computers
    /// snapshot. Opt-in through `JRC_DEVICE_EQUAL=<profile>[,<profile>…]`, a variable of its own
    /// so it never runs in the same process as the memory measure above.
    func testParallelConversionMatchesOnFleets() throws {
        let environment = ProcessInfo.processInfo.environment
        let profiles = (environment["JRC_DEVICE_EQUAL"] ?? "").split(separator: ",")
        try XCTSkipIf(profiles.isEmpty, "Set JRC_DEVICE_EQUAL to compare")
        let root = URL(fileURLWithPath: try XCTUnwrap(environment["JRC_TEST_WORKSPACES_ROOT"]))
        let now = Date()
        for profile in profiles {
            let folder = root.appendingPathComponent("\(profile)/jamf-cli-data/computers")
            let newest = try XCTUnwrap(try FileManager.default
                .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .max { $0.lastPathComponent < $1.lastPathComponent })
            let rows = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: newest)) as? [[String: Any]])
            let convert = { (row: [String: Any]) in
                DeviceInventoryService.recordFromComputer(
                    row, source: newest.lastPathComponent, staleThresholdDays: 30, now: now)
            }
            let equal = DeviceInventoryService.concurrentMap(rows, convert) == rows.map(convert)
            print("[perf] \(profile): parallel conversion of \(rows.count) rows equal: \(equal)")
            XCTAssertTrue(equal, String(profile))
        }
    }

    /// First rows on screen once the store has loaded: `apply`, then the table hosted until its
    /// `NSTableView` has built a row view. Then one group of 20,000 rows, expanded as a click
    /// would, until its rows exist. Opt-in through `JRC_DEVICE_ROWS=<profile>[,<profile>…]`.
    func testFirstRowsOnScreen() async throws {
        let profiles = (ProcessInfo.processInfo.environment["JRC_DEVICE_ROWS"] ?? "")
            .split(separator: ",").map(String.init)
        try XCTSkipIf(profiles.isEmpty, "Set JRC_DEVICE_ROWS to measure")
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        for profile in profiles {
            let store = FleetDeviceStore()
            await store.load(
                workspace: profile, rules: DeviceRules(
                    staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                    certWarningDays: 30, diskLevels: .defaults, securityAgent: nil),
                demoMode: false, products: products)
            let devices = store.devices
            for (name, query) in [("all", DeviceQuery()),
                                  ("by department", DeviceQuery(group: .department))] {
                let clock = ContinuousClock.now
                let result = query.apply(to: devices, resolved: await store.resolve(query))
                let applied = ContinuousClock.now - clock
                let table = try Self.host(result: result, devices: devices, query: query)
                let rows = ContinuousClock.now - clock
                print("[perf] \(profile) first rows \(name): \(rows) (apply \(applied)), "
                      + "\(table.numberOfRows) table rows")
            }
            let big = Array(devices.prefix(20_000))
            let group = DeviceQueryResult(
                rows: big, groups: [DeviceGroup(name: "One group", rows: big)],
                total: big.count)
            let table = try Self.host(
                result: group, devices: devices, query: DeviceQuery(group: .department))
            let clock = ContinuousClock.now
            (table as? NSOutlineView)?.expandItem(nil, expandChildren: true)
            try Self.spin(until: "the group's rows") { table.numberOfRows > 1 }
            print("[perf] \(profile) expand a \(big.count)-row group: "
                  + "\(ContinuousClock.now - clock), \(table.numberOfRows) table rows")
        }
    }

    /// Hosts the table in a window and waits until it has built its first row view.
    private static func host(
        result: DeviceQueryResult, devices: [FleetDevice], query: DeviceQuery
    ) throws -> NSTableView {
        let table = DeviceTable(
            result: result, columns: DeviceColumns.shown(devices: devices, query: query),
            field: query.group, staleRule: StaleRule(days: 30), sort: .constant(query.sort))
        let host = NSHostingView(rootView: table.frame(width: 1200, height: 700))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 700)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        var found: NSTableView?
        try spin(until: "a row view") {
            host.layoutSubtreeIfNeeded()
            found = found ?? tableView(in: host)
            guard let found, found.numberOfRows > 0 else { return false }
            return found.view(atColumn: 0, row: 0, makeIfNecessary: false) != nil
        }
        return try XCTUnwrap(found)
    }

    private static func spin(until what: String, _ done: () -> Bool) throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while !done() {
            guard ContinuousClock.now < deadline else {
                throw NSError(domain: "DeviceListPerformanceTests", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Timed out waiting for \(what)"])
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    private static func tableView(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let table = tableView(in: child) { return table } }
        return nil
    }

    /// The process's footprint now and its peak so far, as Activity Monitor counts memory.
    private static func footprint() -> (now: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak))
    }
}
