import SwiftUI

/// The menu commands' keyboard shortcuts, in one place, so a test can check that none
/// collides and that each does what its menu item says.
enum AppShortcut: CaseIterable {
    case cycleSidebar, previousTab, nextTab, refresh, find, demoMode

    var shortcut: KeyboardShortcut {
        switch self {
        case .cycleSidebar: KeyboardShortcut("0", modifiers: .command)
        case .previousTab: KeyboardShortcut("[", modifiers: .command)
        case .nextTab: KeyboardShortcut("]", modifiers: .command)
        case .refresh: KeyboardShortcut("r", modifiers: .command)
        case .find: KeyboardShortcut("f", modifiers: .command)
        case .demoMode: KeyboardShortcut("d", modifiers: .command)
        }
    }

    /// What the menu item posts; nil for a command that acts on the store directly.
    var notification: Notification.Name? {
        switch self {
        case .cycleSidebar: .cycleSidebar
        case .previousTab: .navigateToPreviousTab
        case .nextTab: .navigateToNextTab
        case .refresh: .refreshActiveTab
        case .find: .focusSearch
        case .demoMode: nil
        }
    }

    func post() {
        if let notification { NotificationCenter.default.post(name: notification, object: nil) }
    }

    /// ⌘1 to ⌘9 switch to the workspace at that place in the workspace menu.
    static let profileSwitchers: [KeyboardShortcut] = (1 ... 9).map {
        KeyboardShortcut(KeyEquivalent(Character("\($0)")), modifiers: .command)
    }
}
