import SwiftUI
import XCTest
@testable import JamfReports

@MainActor
final class SidebarModeTests: XCTestCase {

    func testExpandedShowsCompactWhenNarrow() {
        XCTAssertEqual(SidebarMode.effective(stored: .expanded, isNarrow: true), .compact)
    }

    func testWideWindowShowsStoredMode() {
        for mode in SidebarMode.allCases {
            XCTAssertEqual(SidebarMode.effective(stored: mode, isNarrow: false), mode)
        }
    }

    func testCompactAndHiddenAreNeverChangedByWidth() {
        for mode in [SidebarMode.compact, .hidden] {
            XCTAssertEqual(SidebarMode.effective(stored: mode, isNarrow: true), mode)
        }
    }

    /// A narrow window offers compact and hidden only, from any stored mode.
    func testCyclingWhileNarrowNeverShowsExpanded() {
        for start in SidebarMode.allCases {
            var stored = start
            var shown: [SidebarMode] = []
            for _ in 0..<4 {
                stored = SidebarMode.cycled(stored: stored, isNarrow: true)
                shown.append(SidebarMode.effective(stored: stored, isNarrow: true))
            }
            XCTAssertFalse(shown.contains(.expanded), "from \(start): \(shown)")
            XCTAssertEqual(Set(shown), [.compact, .hidden], "from \(start)")
        }
    }

    /// The first press while auto-compacted hides the sidebar, the mode on screen moving on.
    func testFirstPressWhileAutoCompactedHides() {
        XCTAssertEqual(SidebarMode.cycled(stored: .expanded, isNarrow: true), .hidden)
    }

    func testCyclingWhileWideCyclesAllThree() {
        var stored = SidebarMode.expanded
        var shown: [SidebarMode] = []
        for _ in 0..<3 {
            stored = SidebarMode.cycled(stored: stored, isNarrow: false)
            shown.append(stored)
        }
        XCTAssertEqual(shown, [.compact, .hidden, .expanded])
    }

    /// At or below the minimum window the rule could never apply.
    func testThresholdIsAboveMinimumWindowWidth() {
        XCTAssertGreaterThan(Theme.Metrics.sidebarAutoCompactBelow,
                             JamfReportsApp.minSupportedWidth)
    }

    /// Below the threshold the expanded sidebar is never offered, so the page there is at least
    /// the window minus the compact sidebar, which must hold the minimum page width.
    func testCompactSidebarLeavesTheMinimumPageWidth() {
        XCTAssertGreaterThanOrEqual(
            JamfReportsApp.minSupportedWidth - Theme.Metrics.sidebarWidthCompact,
            PageScaffold<EmptyView>.minSupportedWidth)
    }
}

final class SidebarMonogramTests: XCTestCase {
    func testMonogramDropsATrailingSeparator() {
        XCTAssertEqual(Sidebar.monogram("nfr-pro"), "NFR")
        XCTAssertEqual(Sidebar.monogram("prod-dr"), "PROD")
        XCTAssertEqual(Sidebar.monogram("a_b.c"), "A_B")
        XCTAssertEqual(Sidebar.monogram("x"), "X")
    }
}
