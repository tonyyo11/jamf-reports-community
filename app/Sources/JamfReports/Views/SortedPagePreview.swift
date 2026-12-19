#if DEBUG
import SwiftUI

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
    _ page: some View, sorts: [String: String], height: CGFloat = 900
) -> some View {
    let suite = "JRCPreview.sortedPage." + sorts.keys.sorted().joined(separator: ",")
    let defaults = previewDefaults(suite: suite, sorts: sorts)
    return page
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: height)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
        .defaultAppStorage(defaults)
}
#endif
