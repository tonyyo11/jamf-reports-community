#if DEBUG
import SwiftUI

/// A suite name for `sorts`: its keys and values, so two previews of one table sorted two ways
/// never share a suite (the second would clear the first's keys).
func previewSuite(_ base: String, _ sorts: [String: String]) -> String {
    base + "." + sorts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        .joined(separator: ",")
}

/// A defaults suite of its own holding `sorts` (a `tableSort.<table>` key to its
/// `<column>:asc|desc` value), so a preview never writes the app's. Name the suite for the
/// preview: two previews sharing one would clear each other's keys.
func previewDefaults(suite: String, sorts: [String: String]) -> UserDefaults {
    guard let defaults = UserDefaults(suiteName: suite) else {
        preconditionFailure("No defaults suite named \(suite) for a preview")
    }
    defaults.removePersistentDomain(forName: suite)
    for (key, value) in sorts { defaults.set(value, forKey: key) }
    return defaults
}

/// A screen over the demo workspace opened on stored table sorts; `sorts: [:]` opens every table
/// unsorted, whatever the Mac running the preview has stored. `height` shows a page whose tables
/// sit below the first screen.
@MainActor
func sortedPagePreview(
    _ page: some View, sorts: [String: String], height: CGFloat = 900,
    workspace: WorkspaceStore = WorkspaceStore(demoMode: true)
) -> some View {
    let suite = previewSuite("JRCPreview.sortedPage", sorts)
    let defaults = previewDefaults(suite: suite, sorts: sorts)
    return page
        .environment(workspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: height)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
        .defaultAppStorage(defaults)
}

/// The demo Jamf School workspace, which a School screen reads: its demo products come from the
/// profile, and the School district has no Jamf Protect.
@MainActor
func schoolPreviewWorkspace() -> WorkspaceStore {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.setProfile("meridianedu")
    return workspace
}

/// A workspace whose hand-built schedule list could not be read. The Schedules screen shows only
/// with no managed policy, so nothing lists: the screens say the schedules are not listed instead
/// of counting none.
@MainActor
func unreadableScheduleListPreviewWorkspace() -> WorkspaceStore {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.schedules = []
    workspace.handBuiltUnreadable = ScheduleStore.ReadFailure(failure: nil).errorDescription
    return workspace
}
#endif
