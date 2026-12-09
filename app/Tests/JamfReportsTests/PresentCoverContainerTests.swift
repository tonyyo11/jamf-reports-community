import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The container keeps its identity while the cover comes and goes, so the launch task
/// `ContentView` attaches to it runs once (spec §4).
@MainActor
final class PresentCoverContainerTests: XCTestCase {
    @Observable
    final class Probe {
        var covered = false
        var taskRuns = 0
    }

    struct Host: View {
        let probe: Probe

        var body: some View {
            PresentCoverContainer(covered: probe.covered) { Text("shell") }
                .task { probe.taskRuns += 1 }
        }
    }

    private func pump(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
    }

    func testCoveringAndUncoveringTwiceRunsTheLaunchTaskOnce() {
        let probe = Probe()
        let host = NSHostingView(rootView: Host(probe: probe))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        pump(host)
        XCTAssertEqual(probe.taskRuns, 1, "the probe runs on first appearance")
        for covered in [true, false, true, false] {
            probe.covered = covered
            pump(host)
        }
        XCTAssertEqual(probe.taskRuns, 1)
    }
}
