import AppKit
import SwiftUI

/// What is wrong with where the app is, under an Automation screen's header: another copy on this
/// Mac, or this one outside Applications. Both screens use it, since the tab shows one or the other.
/// A modifier and not a view of its own: the search needs a view that is there when there is
/// nothing to show.
struct AppCopyNotices: ViewModifier {
    typealias Found = (copies: [URL], teamID: String)

    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.pinnedOtherCopies) private var pinned
    @State private var searched: Found = ([], "")

    /// Nothing in demo mode, and no look: a banner found before it would still move a real app.
    static func search(
        demoMode: Bool,
        find: @MainActor () async -> Found = { await RenameUpgrade.findOtherCopies() }
    ) async -> Found {
        guard !demoMode else { return ([], "") }
        return await find()
    }

    func body(content: Content) -> some View {
        content.task(id: workspace.demoMode) {
            searched = await Self.search(demoMode: workspace.demoMode)
        }
        if !workspace.demoMode {
            if let warning = ManagedAutomation.bundleLocationWarning() {
                InlineBanner(icon: "exclamationmark.triangle", tone: .warn) {
                    Text(warning).font(.callout)
                }
            }
            let found = pinned ?? searched
            let running = RenameUpgrade.bundle(holding: Bundle.main.executableURL)
            ForEach(found.copies, id: \.self) { copy in
                OtherCopyBanner(
                    copy: copy, teamID: found.teamID,
                    startsRuns: RenameUpgrade.mayStartScheduledRuns(
                        copy, running: running, status: workspace.tickerStatus)
                ) {
                    searched.copies.removeAll { $0 == copy }
                }
            }
        }
    }
}

extension EnvironmentValues {
    /// Set by a preview, which has no second copy to find.
    @Entry var pinnedOtherCopies: AppCopyNotices.Found? = nil
}

/// Shown when a second copy of the app, signed as this one is, is on the Mac.
struct OtherCopyBanner: View {
    /// Why a Move to Trash did not finish, and what the banner still offers.
    struct Failure: Equatable {
        var message: String
        var offersFinder = true
    }

    let copy: URL
    let teamID: String
    /// This copy can still be the one the background item starts.
    var startsRuns = false
    let onRemoved: () -> Void
    var remove: @MainActor (URL, String) async throws -> RenameUpgrade.Removal = {
        try await RenameUpgrade.remove($0, teamID: $1)
    }
    /// Set by the click; a preview passes it in.
    @State var failure: Failure? = nil
    @State private var isMoving = false

    /// What the banner says, one entry a sentence: the second only while that copy can still
    /// start the scheduled runs.
    static func sentences(copy: URL, startsRuns: Bool) -> [String] {
        var lines = [L("""
            Another copy of this app is at \(copy.path). Both use one workspace and one background \
            item.
            """)]
        if startsRuns {
            lines.append(L("""
                Scheduled runs can still be started by that copy. Remove it with Move to Trash to \
                move them to this app.
                """))
        }
        return lines
    }

    /// Nil when the copy is gone, and then `onRemoved` has run.
    static func attempt(
        _ copy: URL, teamID: String,
        remove: @MainActor (URL, String) async throws -> RenameUpgrade.Removal,
        onRemoved: () -> Void
    ) async -> Failure? {
        do {
            switch try await remove(copy, teamID) {
            case .removed:
                onRemoved()
                return nil
            case .changed:
                return Failure(message: L(
                    "That copy changed since it was checked, so it was left where it is."))
            case .busy:
                // Removing it by hand now is what the lock prevents, so no Finder button.
                return Failure(message: L("""
                    Another run is still working, here or in another workspace. Look for it in \
                    that workspace's Run History, and try again when it finishes.
                    """), offersFinder: false)
            }
        } catch {
            return Failure(message: L("""
                Could not move it to the Trash: \(error.localizedDescription) If this account \
                cannot change the app, ask an administrator to remove it.
                """))
        }
    }

    var body: some View {
        let lines = Self.sentences(copy: copy, startsRuns: startsRuns)
        InlineBanner(
            icon: "square.on.square", tone: .warn,
            action: .init(
                label: L("Move to Trash"), isDisabled: isMoving,
                help: copy.path
            ) {
                failure = nil
                isMoving = true
                Task {
                    await moveToTrash()
                    isMoving = false
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure {
                    Text(failure.message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if failure.offersFinder {
                        PNPButton(title: L("Show in Finder"), icon: "folder", size: .sm) {
                            NSWorkspace.shared.activateFileViewerSelecting([copy])
                        }
                    }
                }
            }
            .announces(lines.joined(separator: " "))
        }
    }

    private func moveToTrash() async {
        let failed = await Self.attempt(
            copy, teamID: teamID, remove: remove, onRemoved: onRemoved)
        guard let failed else { return }
        failure = failed
        // Posted at each attempt: a second identical result changes nothing on screen.
        AccessibilityNotification.Announcement(failed.message).post()
    }
}

#if DEBUG
/// Not the demo's, so the notices show, with the demo's data and none of this Mac's.
@MainActor
private func noticesPreviewWorkspace() -> WorkspaceStore {
    let connections = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("jrc-preview-no-connections.json")
    let workspace = WorkspaceStore(
        demoMode: false, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] },
        discoverProfiles: { [] }, jamfCLIInstallation: { nil },
        connectionStore: ConnectionStore(url: connections))
    workspace.profiles = DemoData.cliProfiles
    workspace.profile = DemoData.org.profile
    workspace.schedules = DemoData.scheduledRuns
    workspace.handBuiltUnreadable = nil
    workspace.tickerStatus = .enabled
    return workspace
}

private let previewCopies: AppCopyNotices.Found = (
    [URL(fileURLWithPath: "/Applications/JamfReports.app")], "TEAMABCDEF")

#Preview("Automation schedules with another copy") {
    sortedPagePreview(SchedulesView(), sorts: [:], workspace: noticesPreviewWorkspace())
        .environment(\.pinnedOtherCopies, previewCopies)
}

#Preview("Automation policy with another copy") {
    pagePreview(AutomationView(), workspace: noticesPreviewWorkspace())
        .environment(\.pinnedOtherCopies, previewCopies)
}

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
                copy: URL(fileURLWithPath: path), teamID: "TEAMABCDEF",
                startsRuns: path == "/Applications/JamfReports.app", onRemoved: {})
        }
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 220)
    .preferredColorScheme(.dark)
}

#Preview("Another copy that stays") {
    OtherCopyBanner(
        copy: URL(fileURLWithPath: "/Applications/JamfReports.app"), teamID: "TEAMABCDEF",
        onRemoved: {},
        failure: .init(message: """
            Could not move it to the Trash: “JamfReports.app” couldn’t be moved because you \
            don’t have permission to access it. If this account cannot change the app, ask an \
            administrator to remove it.
            """)
    )
    .padding()
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .preferredColorScheme(.dark)
}
#endif
