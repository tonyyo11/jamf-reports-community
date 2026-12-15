import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The Jamf Protect page at the minimum page width. Its computer rows are fixed columns about
/// 830 pt wide in all; on beta 2872 they pushed the whole page wider than a 960 pt window.
@MainActor
final class ProtectPageWidthTests: XCTestCase {

    func testProtectPageFitsTheMinimumPageWidth() throws {
        let width = PageScaffold<EmptyView>.minSupportedWidth
        let workspace = WorkspaceStore(demoMode: true)
        let page = TabPage(tab: .constant(.protectDashboard), onboardingRun: 0)
            .environment(workspace)
            .environment(\.colorScheme, .dark)
            .background(Theme.Colors.winBG)
        let controller = NSHostingController(rootView: AnyView(page))
        controller.sizingOptions = []
        let host = controller.view
        host.frame = NSRect(x: 0, y: 0, width: width, height: 2400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let needed = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)).width
        if let folder = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("protect-640.png"))
        }
        window.contentViewController = nil
        XCTAssertLessThanOrEqual(needed, width + 1, "Protect page needs \(Int(needed)) pt")
    }
}
