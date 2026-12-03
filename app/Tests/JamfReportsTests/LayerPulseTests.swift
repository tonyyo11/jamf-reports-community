import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The Trends pulses run as layer animations so SwiftUI does no work per frame (L49).
@MainActor
final class LayerPulseTests: XCTestCase {
    private let spec = LayerPulse.Spec(
        circle: false, cornerRadius: 8, color: .red, fromOpacity: 0.04, toOpacity: 0.12,
        duration: 1.4, autoreverses: true)

    private func shape(of view: LayerPulseView) -> CALayer? { view.layer?.sublayers?.first }

    private func inWindow(_ view: LayerPulseView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 20),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = NSRect(x: 0, y: 0, width: 80, height: 20)
        window.contentView?.addSubview(view)
        return window
    }

    func testPulsesInAWindowWithMotionAllowed() throws {
        let view = LayerPulseView()
        let window = inWindow(view)
        defer { window.close() }
        view.apply(spec, animated: true)
        let group = try XCTUnwrap(shape(of: view)?.animation(forKey: "pulse") as? CAAnimationGroup)
        XCTAssertEqual(group.repeatCount, .infinity)
        XCTAssertTrue(group.autoreverses)
        XCTAssertEqual(group.duration, 1.4)
        let fade = try XCTUnwrap(group.animations?.first as? CABasicAnimation)
        XCTAssertEqual(fade.keyPath, "opacity")
        XCTAssertEqual(fade.toValue as? Float, 0.12)
    }

    func testStaysStillUnderReduceMotion() {
        let view = LayerPulseView()
        let window = inWindow(view)
        defer { window.close() }
        view.apply(spec, animated: true)
        view.apply(spec, animated: false)
        XCTAssertNil(shape(of: view)?.animation(forKey: "pulse"))
        XCTAssertEqual(shape(of: view)?.opacity, 0.04)
    }

    func testRestartsAfterLeavingAndRejoiningAWindow() {
        let view = LayerPulseView()
        let window = inWindow(view)
        defer { window.close() }
        view.apply(spec, animated: true)
        view.removeFromSuperview()
        shape(of: view)?.removeAllAnimations()
        window.contentView?.addSubview(view)
        XCTAssertNotNil(shape(of: view)?.animation(forKey: "pulse"))
    }

    func testPassesClicksThrough() {
        let view = LayerPulseView(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
        XCTAssertNil(view.hitTest(NSPoint(x: 10, y: 10)))
    }
}
