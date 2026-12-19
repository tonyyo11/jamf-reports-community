import SwiftUI

/// The caption under the header of a screen whose figures count every device whatever
/// `devices.exclude_unmanaged` says (design Decision 4): Extension Attributes, Compliance
/// Benchmarks, Patch and DDM Blueprints. It reads the saved setting itself, so the screen's own
/// load stays as it was; it draws nothing with the switch off, and says the Macs could not be
/// counted when config.yaml could not be read.
struct WholeFleetFootnote: View {
    @Environment(WorkspaceStore.self) private var workspace
    /// The figures the screen names as counting every device, in the user's language.
    let figures: [String]
    @State private var note: FleetScopeNote?

    /// Changes with the profile, a demo flip and the live setting in demo; a save or a collect
    /// reloads the saved file's read (`overviewReloadCount`).
    private var key: String {
        let live = workspace.demoMode
            ? "\(workspace.demoFleetScope.excludesUnmanaged)" : "\(workspace.overviewReloadCount)"
        return "\(workspace.demoMode)|\(workspace.profile)|\(live)"
    }

    var body: some View {
        ScopeFootnote(note: note)
            .task(id: key) {
                let (profile, demo) = (workspace.profile, workspace.demoMode)
                guard let scope = await ScreenLoad.scope(
                    of: workspace,
                    stillCurrent: { workspace.profile == profile && workspace.demoMode == demo })
                else { return }
                note = FleetScopeNote.wholeFleetScreen(figures, scope: scope)
            }
    }
}

#if DEBUG
#Preview("Whole-fleet caption, switch on") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return WholeFleetFootnote(figures: ["Patch Compliance"])
        .environment(workspace)
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Whole-fleet caption, switch off") {
    WholeFleetFootnote(figures: ["Patch Compliance"])
        .environment(WorkspaceStore(demoMode: true))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 40)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
