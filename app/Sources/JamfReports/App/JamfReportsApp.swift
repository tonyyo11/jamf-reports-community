import AppKit
import SwiftUI

// Entry point is runJamfReports() (App/HeadlessRun.swift), which dispatches to either
// the SwiftUI UI path or the --scheduled-run / --check CLI paths. The @main
// attribute on this App struct conflicts with JamfReportsMain/main.swift's top-level code.
struct JamfReportsApp: App {
    /// Narrowest supported window width (points). 960 satisfies WCAG 1.4.10
    /// Reflow at 200% Dynamic Type and lets the app run on a 13" MacBook.
    /// Update `ResponsiveLayoutTests` if this constant changes.
    static let minSupportedWidth: CGFloat = 960
    @State private var workspace = WorkspaceStore()
    @State private var presentController = PresentController()

    init() {
        FontRegistry.registerBundledFonts()
        AppTips.configure()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(workspace)
                .environment(presentController)
                .frame(minWidth: Self.minSupportedWidth, minHeight: 760)
                .preferredColorScheme(.dark)
                .task {
                    // `swift run` dev binaries don't auto-activate, so TextField
                    // never becomes first responder and keystrokes drop. Promote
                    // to `.regular` and key the first window. No-op for
                    // Launch-Services-launched .app bundles.
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate()
                    NSApp.windows.first?.makeKeyAndOrderFront(nil)
                }
        }
        // Liquid Glass shell (2a): use the standard titled window so the system
        // toolbar renders as Liquid Glass on macOS 26 (under .hiddenTitleBar it
        // was muted). The toolbar already exists — the per-view `.searchable`
        // field lives there; the shell now also puts the title, sidebar toggle,
        // and CLIStatusChip into it. Deployment target stays .macOS(.v14); on
        // 14/15 this is just a normal titled window + toolbar.
        .windowResizability(.contentSize)
        .commands {
            // ⌘0 cycles the sidebar — a HIG-shaped affordance the prototype calls out.
            CommandGroup(after: .sidebar) {
                Divider()
                Button("Cycle Sidebar") { AppShortcut.cycleSidebar.post() }
                    .keyboardShortcut(AppShortcut.cycleSidebar.shortcut)
                    .disabled(presentController.windowsCovered)
            }

            CommandGroup(after: .sidebar) {
                PresentMenuButton(controller: presentController, workspace: workspace)
            }

            // Cmd-[ / Cmd-] navigate to the previous/next visible sidebar tab.
            // Destination is computed in ContentView (which owns `tab` and reads
            // `@AppStorage("hiddenTabs")`); these buttons just fire notifications.
            CommandGroup(after: .sidebar) {
                Button("Previous Tab") { AppShortcut.previousTab.post() }
                    .keyboardShortcut(AppShortcut.previousTab.shortcut)
                    .disabled(presentController.windowsCovered)

                Button("Next Tab") { AppShortcut.nextTab.post() }
                    .keyboardShortcut(AppShortcut.nextTab.shortcut)
                    .disabled(presentController.windowsCovered)
            }

            // Cmd-1..9 switch to the corresponding workspace by index.
            // Order matches the workspace chip menu (`workspaceMenuProfiles`). Out-of-range
            // indices are no-ops. Guard skips a redundant switch to the active profile.
            CommandGroup(after: .sidebar) {
                ForEach(1...9, id: \.self) { n in
                    // Named, and listed only where a workspace exists: nine numbered items said
                    // nothing about which workspace each opens.
                    if let p = profileAt(index: n - 1, in: workspace.workspaceMenuProfiles) {
                        Button(L("Switch to \(p.name)")) {
                            if p.name != workspace.profile { workspace.setProfile(p.name) }
                        }
                        .keyboardShortcut(AppShortcut.profileSwitchers[n - 1])
                        .disabled(presentController.windowsCovered)
                    }
                }
            }

            CommandGroup(after: .newItem) {
                Button("Refresh") { AppShortcut.refresh.post() }
                    .keyboardShortcut(AppShortcut.refresh.shortcut)
                    .disabled(presentController.windowsCovered)

                Button("Find...") { AppShortcut.find.post() }
                    .keyboardShortcut(AppShortcut.find.shortcut)
                    .disabled(presentController.windowsCovered)
            }

            // The stock panel prints the bare short version; a beta must say so, and the build
            // number goes in the parentheses the panel adds around `.version`.
            CommandGroup(replacing: .appInfo) {
                Button(L("About \(AppVersionState.appName)")) {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationVersion: AppVersionState.displayVersion(
                            version: AppVersionState.currentVersion,
                            isBeta: AppVersionState.isBeta, build: nil),
                        .version: AppVersionState.buildNumber ?? "",
                    ])
                }
            }

            CommandGroup(after: .appInfo) {
                Button(workspace.demoMode ? "Disable Demo Mode" : "Enable Demo Mode") {
                    workspace.setDemoMode(!workspace.demoMode)
                }
                .keyboardShortcut(AppShortcut.demoMode.shortcut)
                .disabled(presentController.windowsCovered)

                Divider()

                CheckForUpdatesView()
                AcknowledgementsMenuButton()
            }

            CommandGroup(replacing: .help) {
                HelpMenuButton()
            }
        }

        Window("Acknowledgements", id: "acknowledgements") {
            AcknowledgementsView()
        }
        .windowResizability(.contentSize)

        // Present (spec §3): never restored, not in the Window menu; with no session it closes.
        Window("Present", id: "present") {
            PresentView()
                .environment(presentController)
                .frame(minWidth: Self.minSupportedWidth, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }
}

extension Notification.Name {
    static let cycleSidebar = Notification.Name("JamfReports.cycleSidebar")
    static let navigateToTab = Notification.Name("JamfReports.navigateToTab")
    static let navigateToPreviousTab = Notification.Name("JamfReports.navigateToPreviousTab")
    static let navigateToNextTab = Notification.Name("JamfReports.navigateToNextTab")
    static let refreshActiveTab = Notification.Name("JamfReports.refreshActiveTab")
    static let focusSearch = Notification.Name("JamfReports.focusSearch")
    static let popToRootNavigation = Notification.Name("JamfReports.popToRootNavigation")
    /// Posted by `SystemActions` when a reveal/open is refused (path outside the
    /// allow-list, or a non-web link). `userInfo["message"]` carries the toast
    /// text. Observed once in `ContentView` so the rejection is never silent.
    static let systemActionDenied = Notification.Name("JamfReports.systemActionDenied")
}
