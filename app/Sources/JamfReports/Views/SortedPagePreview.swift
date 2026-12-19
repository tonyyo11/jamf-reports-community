#if DEBUG
import SwiftUI

/// A screen over the demo workspace opened on stored table sorts, read from a defaults suite of
/// its own so a preview never writes the app's. `sorts` maps a `tableSort.<table>` key to its
/// `<column>:asc|desc` value.
@MainActor
func sortedPagePreview(_ page: some View, sorts: [String: String]) -> some View {
    let suite = "JRCPreview.sortedPage"
    let defaults = UserDefaults(suiteName: suite) ?? UserDefaults()
    defaults.removePersistentDomain(forName: suite)
    for (key, value) in sorts { defaults.set(value, forKey: key) }
    return pagePreview(page).defaultAppStorage(defaults)
}
#endif
