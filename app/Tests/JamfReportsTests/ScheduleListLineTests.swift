import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The schedule list's cadence sentence is wider than its column at the minimum width. A table
/// cell cuts it to one line unless it is allowed to wrap, so the row's height tells which.
@MainActor
final class ScheduleListLineTests: XCTestCase {
    private func tables(under view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(under: $0) }
    }

    /// Hosts the page at its minimum width over one schedule per cadence, without outputs, so
    /// the schedule cell is the tallest one in each row.
    private func withList<T>(cadences: [String], _ read: (NSTableView) -> T) throws -> T {
        let store = WorkspaceStore(demoMode: true, tickerRegistrar: StubTickerRegistrar())
        XCTAssertGreaterThanOrEqual(DemoData.scheduledRuns.count, cadences.count)
        store.schedules = zip(DemoData.scheduledRuns, cadences).map { row, cadence in
            var schedule = row
            schedule.schedule = cadence
            schedule.artifacts = []
            return schedule
        }
        let host = NSHostingView(rootView: SchedulesView().environment(store))
        host.frame = NSRect(
            x: 0, y: 0, width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(tables(under: host).first, "no table")
        XCTAssertEqual(table.numberOfRows, cadences.count)
        return read(table)
    }

    func testACadenceWiderThanItsColumnWrapsInsteadOfBeingCut() throws {
        // "Day 28 of each month at 12:30" is wider than the column in a 12- and a 24-hour
        // region; "Daily at 06:00" fits in both.
        let monthly = try withList(cadences: ["28th · 12:30"]) { $0.rect(ofRow: 0).height }
        let daily = try withList(cadences: ["Daily · 06:00"]) { $0.rect(ofRow: 0).height }

        XCTAssertGreaterThan(monthly, daily + 8, "the monthly line is cut: \(monthly), \(daily)")
    }

    func testTheListShowsItsLastRowWholeWhenEveryLineWraps() throws {
        let (bottom, visible) = try withList(cadences: Array(repeating: "28th · 12:30", count: 6)) {
            ($0.rect(ofRow: $0.numberOfRows - 1).maxY, $0.visibleRect.maxY)
        }

        XCTAssertLessThanOrEqual(bottom, visible + 0.5, "the last row is cut off")
    }
}
