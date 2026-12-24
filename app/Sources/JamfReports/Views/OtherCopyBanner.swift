import AppKit
import SwiftUI

/// Shown when a second copy of the app, signed as this one is, is on the Mac.
struct OtherCopyBanner: View {
    let copy: URL
    let teamID: String
    let onRemoved: () -> Void
    /// Set by the click; a preview passes it in.
    @State var trashFailure: String? = nil
    @State private var isMoving = false
    /// Not while a run is under way: removing it by hand then is what the lock prevents.
    @State private var offersFinder = true

    var body: some View {
        InlineBanner(
            icon: "square.on.square", tone: .warn,
            action: .init(label: L("Move to Trash"), isDisabled: isMoving) {
                // Cleared first, so the same failure a second time is shown and spoken again.
                trashFailure = nil
                isMoving = true
                Task {
                    await moveToTrash()
                    isMoving = false
                }
            },
            announcement: trashFailure
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Another copy of this app is at \(copy.path). Both use one workspace and one background item.")
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let trashFailure {
                    Text(trashFailure)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    if offersFinder {
                        PNPButton(title: L("Show in Finder"), icon: "folder", size: .sm) {
                            NSWorkspace.shared.activateFileViewerSelecting([copy])
                        }
                    }
                }
            }
        }
    }

    private func moveToTrash() async {
        offersFinder = true
        do {
            switch try await RenameUpgrade.remove(copy, teamID: teamID) {
            case .removed:
                onRemoved()
            case .changed:
                trashFailure = L(
                    "That copy changed since it was checked, so it was left where it is.")
            case .busy:
                offersFinder = false
                trashFailure = L("""
                    Another run is still working, here or in another workspace. Look for it in \
                    that workspace's Run History, and try again when it finishes.
                    """)
            }
        } catch {
            trashFailure = L("""
                Could not move it to the Trash: \(error.localizedDescription) If this account \
                cannot change the app, ask an administrator to remove it.
                """)
        }
    }
}

#if DEBUG
#Preview("Another copy") {
    PageScaffold(spacing: 16) {
        ForEach(
            [
                "/Applications/JamfReports.app",
                "/Applications/Utilities/Fleet reporting tools/Older versions/JamfReports.app",
            ],
            id: \.self
        ) { path in
            OtherCopyBanner(
                copy: URL(fileURLWithPath: path), teamID: "TEAMABCDEF", onRemoved: {})
        }
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 220)
    .preferredColorScheme(.dark)
}

#Preview("Another copy that stays") {
    OtherCopyBanner(
        copy: URL(fileURLWithPath: "/Applications/JamfReports.app"), teamID: "TEAMABCDEF",
        onRemoved: {},
        trashFailure: """
            Could not move it to the Trash: “JamfReports.app” couldn’t be moved because you \
            don’t have permission to access it. If this account cannot change the app, ask an \
            administrator to remove it.
            """
    )
    .padding()
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .preferredColorScheme(.dark)
}
#endif
