import SwiftUI

/// View > Present. A view, because only a view can open a window; no keyboard shortcut.
struct PresentMenuButton: View {
    let controller: PresentController
    let workspace: WorkspaceStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Present") {
            controller.open(workspace: workspace)
            openWindow(id: "present")
        }
        // The test `ContentView.root` uses to leave onboarding.
        .disabled(workspace.profiles.isEmpty && !workspace.demoMode)
    }
}
