import SwiftUI

/// Sets `note` to the caption of a screen whose figures count every device whatever
/// `devices.exclude_unmanaged` says (design Decision 4). The saved setting is read through the
/// one stale-checked read, again whenever a collect, a toolbar Refresh or a config save moves
/// the load key and whenever Refresh (Cmd-R) is pressed; a workspace change clears the caption
/// first, so another workspace's is never shown.
private struct WholeFleetCaption: ViewModifier {
    @Environment(WorkspaceStore.self) private var workspace
    @Binding var note: FleetScopeNote?
    /// Cmd-R posts only `.refreshActiveTab`, which moves no load key.
    @State private var refreshes = 0

    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    func body(content: Content) -> some View {
        content
            .onChange(of: dataSource) { note = nil }
            .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
                refreshes += 1
            }
            .task(id: "\(dataSource)|\(workspace.overviewHealthLoadKey)|\(refreshes)") {
                let source = dataSource
                guard let scope = await ScreenLoad.scope(
                    of: workspace, stillCurrent: { source == dataSource }) else { return }
                note = FleetScopeNote.wholeFleetScreen(scope: scope)
            }
    }
}

extension View {
    func wholeFleetCaption(note: Binding<FleetScopeNote?>) -> some View {
        modifier(WholeFleetCaption(note: note))
    }
}
