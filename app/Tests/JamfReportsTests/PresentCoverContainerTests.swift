import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// `ContentView`'s root under Present's cover (spec §4): every branch is covered, and the
/// launch work attached to the shell's container runs once while the cover comes and goes.
@MainActor
final class PresentCoverContainerTests: XCTestCase {
    @Observable
    final class Probe {
        var covered = false
        var showsShell = true
        var launchRuns = 0
        var shellShown = 0
        var setupShown = 0
    }

    /// Mirrors `ContentView.root`: the launch task goes on through `attach`.
    struct Host: View {
        let probe: Probe

        var body: some View {
            PresentRoot(
                covered: probe.covered, showsShell: probe.showsShell,
                beforeShell: { Text("setup").onAppear { probe.setupShown += 1 } },
                shell: { Text("shell").onAppear { probe.shellShown += 1 } },
                attach: { $0.task { probe.launchRuns += 1 } })
        }
    }

    private func host(_ probe: Probe) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: Host(probe: probe))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        pump(host)
        return (window, host)
    }

    private func pump(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
    }

    func testCoveringAndUncoveringTwiceRunsTheLaunchTaskOnce() {
        let probe = Probe()
        let (window, host) = host(probe)
        XCTAssertEqual(probe.launchRuns, 1, "the launch task runs on first appearance")
        for covered in [true, false, true, false] {
            probe.covered = covered
            pump(host)
        }
        XCTAssertEqual(probe.launchRuns, 1)
        XCTAssertEqual(probe.shellShown, 3, "the shell came back twice, under one container")
        window.contentView = nil
    }

    func testEveryBranchStaysCovered() {
        let probe = Probe()
        probe.covered = true
        probe.showsShell = false
        let (window, host) = host(probe)
        XCTAssertEqual(probe.setupShown, 0, "the setup screen is covered")
        probe.showsShell = true
        pump(host)
        XCTAssertEqual(probe.shellShown, 0, "the shell is covered")
        probe.showsShell = false
        pump(host)
        XCTAssertEqual(probe.setupShown + probe.shellShown, 0)
        window.contentView = nil
    }
}
