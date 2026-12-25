import AppKit
import SwiftUI
@testable import JamfReports

/// A hosted view's accessibility tree, as VoiceOver meets it.
@MainActor
enum AccessibilityTree {

    struct Node: CustomStringConvertible {
        var role = ""
        var subrole = ""
        var label = ""
        var value = ""
        var title = ""
        var placeholder = ""
        var enabled = true
        var element: NSObject?

        /// As VoiceOver presses it.
        @MainActor func press() {
            _ = (element as AnyObject).accessibilityPerformPress?()
        }

        var texts: [String] { [label, value, title].filter { !$0.isEmpty } }
        var description: String {
            "\(role)/\(subrole) label=\(label) value=\(value) title=\(title) \(placeholder)"
        }
    }

    /// The nodes of `view` once `ready` holds, or after five seconds of waiting for it.
    static func nodes(
        of view: some View, until ready: ([Node]) -> Bool
    ) async throws -> [Node] {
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
        var found: [Node] = []
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            found = read(host)
            if ready(found) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return found
    }

    /// The labels, values and titles of `view`, once `expected` shows.
    static func text(of view: some View, showing expected: String) async throws -> [String] {
        try await nodes(of: view) { $0.contains { $0.texts.contains { $0.contains(expected) } } }
            .flatMap(\.texts)
    }

    private static func read(_ node: NSObject) -> [Node] {
        func value(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue()
        }
        func string(_ name: String) -> String {
            let found = value(name)
            return found as? String ?? (found as? NSNumber)?.stringValue ?? ""
        }
        let own = Node(
            role: string("accessibilityRole"), subrole: string("accessibilitySubrole"),
            label: string("accessibilityLabel"), value: string("accessibilityValue"),
            title: string("accessibilityTitle"),
            placeholder: string("accessibilityPlaceholderValue"),
            enabled: (node as AnyObject).isAccessibilityEnabled?() ?? true, element: node)
        let children = (value("accessibilityChildren") as? [Any]) ?? []
        return [own] + children.compactMap { $0 as? NSObject }.flatMap(read)
    }
}
