import XCTest
import SwiftUI
@testable import JamfReports

/// Xcode's RenderPreview crashed XCPreviewAgent on the Overview's "Since last collect" section
/// (`overviewSectionPreview(.changes)`). The same view is hosted here the way
/// `LocalizationLayoutTests` hosts a tab, with the helpers the card and issues-block previews
/// call: a crash or a blank frame in the view itself fails the suite, and a preview-only crash
/// does not.
@MainActor
final class OverviewSectionPreviewTests: XCTestCase {
    private var savedLayout: String?

    override func setUp() async throws {
        savedLayout = UserDefaults.standard.string(forKey: WorkspaceStore.overviewLayoutKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedLayout, forKey: WorkspaceStore.overviewLayoutKey)
    }

    /// Distinct colours in the hosted frame; a blank or background-only frame has one or two.
    private func renderedColourCount(_ view: some View) throws -> Int {
        let controller = NSHostingController(rootView: AnyView(view))
        controller.sizingOptions = []
        let host = controller.view
        host.frame = NSRect(x: 0, y: 0, width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentViewController = nil
        var colours = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                colours.insert(UInt32(c.redComponent * 255) << 16
                    | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return colours.count
    }

    func testSinceLastCollectSectionRenders() throws {
        XCTAssertGreaterThan(try renderedColourCount(overviewSectionPreview(.changes)), 8)
    }

    func testChangesCardPreviewsRender() throws {
        for onSummaryDay in [true, false] {
            XCTAssertGreaterThan(
                try renderedColourCount(changesCardPreview(readOnSummaryDay: onSummaryDay)), 8)
        }
    }

    func testIssuesBlockPreviewsRender() throws {
        for (newToday, crossed) in [(true, true), (false, true), (false, false)] {
            XCTAssertGreaterThan(
                try renderedColourCount(issuesBlockPreview(newToday: newToday, crossed: crossed)), 8,
                "new today \(newToday), crossed \(crossed)")
        }
    }
}
