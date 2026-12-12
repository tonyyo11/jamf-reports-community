import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// Fleet at the minimum page width in demo mode, for a Jamf Pro and a Jamf School workspace,
/// once the device store and its counts have landed. `JRC_PREVIEW_OUT=<folder>` saves each
/// render as a PNG. A Jamf Protect-only workspace has no Fleet.
@MainActor
final class FleetViewRenderTests: XCTestCase {
    func testJamfPro() async throws { try await render(school: false, "pro") }

    func testJamfSchool() async throws { try await render(school: true, "school") }

    func testAJamfProtectOnlyWorkspaceHasNoFleet() {
        XCTAssertFalse(TabVisibility().limited(to: SchoolWorkspaceTests.env(.protect))
            .isVisible(.fleet))
    }

    private func render(school: Bool, _ name: String) async throws {
        let width = PageScaffold<EmptyView>.minSupportedWidth
        let workspace = WorkspaceStore(demoMode: true)
        if school { workspace.setProfile(DemoData.schoolWorkspace) }
        let page = FleetView()
            .environment(workspace)
            .environment(\.colorScheme, .dark)
            .background(Theme.Colors.winBG)
        let controller = NSHostingController(rootView: AnyView(page))
        controller.sizingOptions = []
        let host = controller.view
        host.frame = NSRect(x: 0, y: 0, width: width, height: 3600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        defer { window.contentViewController = nil }

        // The summary and the store load off the main actor, then the counts: wait for both.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, workspace.fleetDevices.state != .loaded {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(workspace.fleetDevices.state, .loaded, "\(name): the store never loaded")
        for _ in 0..<25 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        if school {
            XCTAssertTrue(workspace.fleetDevices.devices.allSatisfy { $0.source == .jamfSchool })
        }
        let needed = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)).width
        if let folder = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("fleet-\(name).png"))
        }
        XCTAssertLessThanOrEqual(needed, width + 1, "\(name): the page needs \(Int(needed)) pt")
    }
}
