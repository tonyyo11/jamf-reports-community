import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The warn dot breathes on a layer: a SwiftUI repeating animation redraws the whole window
/// on every frame, so an idle app kept a processor busy while jamf-cli was missing.
@MainActor
final class CLIStatusChipTests: XCTestCase {
    private func pulseViews(under view: NSView) -> [LayerPulseView] {
        (view as? LayerPulseView).map { [$0] } ?? view.subviews.flatMap { pulseViews(under: $0) }
    }

    private func pulses(jamfCLIPath: String?, demoMode: Bool = false) -> [LayerPulseView] {
        let store = WorkspaceStore(demoMode: demoMode, tickerRegistrar: StubTickerRegistrar())
        store.jamfCLIPath = jamfCLIPath
        let host = NSHostingView(rootView: CLIStatusChip().environment(store))
        host.frame = NSRect(x: 0, y: 0, width: 240, height: 40)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        return pulseViews(under: host)
    }

    /// `LayerPulseTests` covers the animation; a window never shown would drop it here.
    func testTheWarningDotIsALayerPulse() {
        XCTAssertEqual(pulses(jamfCLIPath: nil).count, 1,
                       "no layer pulse under the missing jamf-cli chip")
    }

    func testTheDotIsStillWhenNothingIsWrong() {
        XCTAssertEqual(pulses(jamfCLIPath: "/usr/local/bin/jamf-cli").count, 0)
        XCTAssertEqual(pulses(jamfCLIPath: nil, demoMode: true).count, 0)
    }
}
