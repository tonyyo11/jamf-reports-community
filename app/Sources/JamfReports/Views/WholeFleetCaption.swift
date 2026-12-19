import SwiftUI

/// Sets `note` to the caption of a screen whose figures count every device whatever
/// `devices.exclude_unmanaged` says (design Decision 4). The saved setting is read through the
/// one stale-checked read, again whenever a collect, a toolbar Refresh or a config save moves
/// the load key and whenever Refresh (Cmd-R) is pressed; a workspace change clears the caption
/// first, so another workspace's is never shown.
struct WholeFleetCaption: ViewModifier {
    @Environment(WorkspaceStore.self) private var workspace
    @Binding var note: FleetScopeNote?
    /// Cmd-R posts only `.refreshActiveTab`, which moves no load key.
    @State private var refreshes = 0

    private var dataSource: String { Self.dataSource(demoMode: workspace.demoMode, profile: workspace.profile) }

    /// What the caption's saved setting was read for: a change clears the caption first.
    static func dataSource(demoMode: Bool, profile: String) -> String { "\(demoMode)|\(profile)" }

    /// The task's identity: it reads the setting again when the workspace changes, a collect or
    /// config save moves the store's load key, or Refresh (Cmd-R) is pressed.
    static func readKey(dataSource: String, loadKey: String, refreshes: Int) -> String {
        "\(dataSource)|\(loadKey)|\(refreshes)"
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: dataSource) { note = nil }
            .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
                refreshes += 1
            }
            .task(id: Self.readKey(
                dataSource: dataSource, loadKey: workspace.overviewHealthLoadKey,
                refreshes: refreshes)) {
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
