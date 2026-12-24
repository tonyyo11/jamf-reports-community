import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// What a hosted view says, read back through accessibility.
@MainActor
extension XCTestCase {
    /// The hosted view's accessibility labels, values and titles, once `expected` shows.
    func screenText(_ view: some View, showing expected: String) async throws -> [String] {
        func setEnhanced(_ on: Bool) {
            // Through the selector: the method is deprecated, and nothing else builds the tree.
            NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: NSNumber(value: on), with: "AXEnhancedUserInterface")
        }
        setEnhanced(true)
        defer { setEnhanced(false) }
        let width = PageScaffold<EmptyView>.minSupportedWidth
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 3000)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        var found: [String] = []
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            found = Self.accessibilityText(host)
            if found.contains(where: { $0.contains(expected) }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return found
    }

    private static func accessibilityText(_ node: NSObject) -> [String] {
        func read(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue()
        }
        let own = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"]
            .compactMap { read($0) as? String }
        let children = (read("accessibilityChildren") as? [Any]) ?? []
        return own + children.compactMap { $0 as? NSObject }.flatMap(accessibilityText)
    }
}
