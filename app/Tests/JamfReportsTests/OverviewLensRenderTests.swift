import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// Both Overviews with the platform control, in demo mode, dark, at the minimum width and at
/// 960 pt, with no platform chosen and with one. Opt-in, for a person's look:
/// `JRC_PREVIEW_OUT=<folder> swift test --filter OverviewLensRenderTests`.
@MainActor
final class OverviewLensRenderTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"] != nil,
            "render is opt-in: set JRC_PREVIEW_OUT")
    }

    func testJamfProOverview() throws { try render(school: false, "pro") }

    func testJamfSchoolOverview() throws { try render(school: true, "school") }

    private func render(school: Bool, _ name: String) throws {
        let out = URL(fileURLWithPath: try XCTUnwrap(
            ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(demoMode: true)
        if school { workspace.setProfile(DemoData.schoolWorkspace) }
        let choices = TrendPlatforms.lensChoices(DemoData.platforms(for: workspace.profile))
        workspace.revalidateLens(platforms: choices, for: workspace.profile)
        XCTAssertTrue(workspace.showsPlatformLens, "\(name): the demo offers fewer than two")
        let lenses: [DevicePlatform?] = school ? [nil, workspace.lensPlatforms.last]
            : [nil, .iPadOS, .macOS]
        for lens in lenses {
            workspace.platformLens = lens
            for width in [PageScaffold<EmptyView>.minSupportedWidth, 960] {
                let page = TabPage(tab: .constant(.overview), onboardingRun: 0)
                    .environment(workspace)
                    .environment(\.colorScheme, .dark)
                    .background(Theme.Colors.winBG)
                let controller = NSHostingController(rootView: AnyView(page))
                controller.sizingOptions = []
                let host = controller.view
                host.frame = NSRect(x: 0, y: 0, width: width, height: 2200)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                                      backing: .buffered, defer: false)
                window.contentViewController = controller
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(1))
                host.layoutSubtreeIfNeeded()
                let needed = controller.sizeThatFits(
                    in: NSSize(width: width, height: .greatestFiniteMagnitude)).width
                XCTAssertLessThanOrEqual(needed, width + 1, "\(name) \(Int(width)) pt")
                let file = "overview-lens-\(name)-\(lens?.rawValue ?? "all")-\(Int(width)).png"
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?
                        .write(to: out.appendingPathComponent(file))
                }
                window.contentViewController = nil
            }
        }
    }
}
