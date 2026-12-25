import AppKit
import SwiftUI

/// What is wrong with where the app is, under an Automation screen's header: another copy on this
/// Mac, or this one outside Applications. Both screens use it, since the tab shows one or the other.
/// A modifier and not a view of its own: the search needs a view that is there when there is
/// nothing to show.
struct AppCopyNotices: ViewModifier {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.pinnedOtherCopies) private var pinned

    /// The copies found, and the one in the Trash whose background item is still to be moved.
    static func listed(_ copies: [URL], waiting: URL?) -> [URL] {
        guard let waiting, !copies.contains(waiting) else { return copies }
        return copies + [waiting]
    }

    func body(content: Content) -> some View {
        content.task(id: workspace.demoMode) { await workspace.refreshOtherCopies() }
        if !workspace.demoMode {
            if let warning = ManagedAutomation.bundleLocationWarning() {
                InlineBanner(icon: "exclamationmark.triangle", tone: .warn) {
                    Text(warning).font(.callout)
                }
            }
            let found = pinned ?? workspace.otherCopies
            let waiting = workspace.copyAwaitingTickerMove
            let running = RenameUpgrade.bundle(holding: Bundle.main.executableURL)
            ForEach(Self.listed(found.copies, waiting: waiting), id: \.self) { copy in
                OtherCopyBanner(
                    copy: copy, teamID: found.teamID,
                    canRemove: RenameUpgrade.canTrash(copy),
                    startsRuns: RenameUpgrade.mayStartScheduledRuns(
                        copy, running: running, status: workspace.tickerStatus),
                    isGone: copy == waiting && !found.copies.contains(copy),
                    onRemoved: { workspace.otherCopyTrashed(copy, registered: true) },
                    onNotRegistered: { workspace.otherCopyTrashed(copy, registered: false) })
            }
        }
    }
}

extension EnvironmentValues {
    /// Set by a preview, which has no second copy to find.
    @Entry var pinnedOtherCopies: RenameUpgrade.Found? = nil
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
    /// This account can move the copy to the Trash.
    var canRemove = true
    /// This copy can still be the one the background item starts.
    var startsRuns = false
    /// The copy is in the Trash and the background item is still to be moved.
    var isGone = false
    let onRemoved: () -> Void
    var onNotRegistered: () -> Void = {}
    var remove: @MainActor (URL, String) async throws -> RenameUpgrade.Removal = {
        try await RenameUpgrade.remove($0, teamID: $1)
    }
    var retry: @MainActor () async -> RenameUpgrade.Removal = {
        await RenameUpgrade.moveAfterTrash()
    }
    /// Set by the click; a preview passes them in.
    @State var failure: Failure? = nil
    @State var retryNote: String? = nil
    @State private var isMoving = false

    /// Another account can name the folders a copy sits in.
    static func shown(_ copy: URL) -> String {
        SharedWorkspace.strippingControlCharacters(copy.path)
    }

    /// What the banner says, one entry a sentence: the second only while that copy can still
    /// start the scheduled runs.
    static func sentences(copy: URL, startsRuns: Bool, canRemove: Bool = true) -> [String] {
        var lines = [L("""
            Another copy of this app is at \(shown(copy)). Both use one workspace and one background \
            item.
            """)]
        if startsRuns {
            lines.append(L("""
                Opening this app moves the scheduled runs here, but that copy can take them \
                back. Remove it to end that.
                """))
        }
        if !canRemove {
            lines.append(L("""
                This account cannot remove it. An administrator has to remove it, for example \
                with your management tool.
                """))
        }
        return lines
    }

    /// Said when the copy is in the Trash and the background item has not moved.
    static var notMoved: String {
        L("""
            The other copy is in the Trash, but the background item could not be moved to this \
            app, so scheduled runs may not start. Check that it is on in Login Items and choose \
            Retry, or quit this app and open it from Applications.
            """)
    }

    /// A Retry that moved nothing says so: the standing line alone looks as if nothing ran.
    static func retryNote(wasGone: Bool, failed: Failure) -> String? {
        wasGone && failed.message == notMoved
            ? L("Retry did not move the background item.") : nil
    }

    /// A copy already in the Trash is not removed again: only the background item is made.
    static func action(
        isGone: Bool,
        remove: @escaping @MainActor (URL, String) async throws -> RenameUpgrade.Removal,
        retry: @escaping @MainActor () async -> RenameUpgrade.Removal
    ) -> @MainActor (URL, String) async throws -> RenameUpgrade.Removal {
        if isGone { return { _, _ in await retry() } }
        return remove
    }

    /// Nil when the copy is gone and the background item is this app's, and then `onRemoved`
    /// has run.
    static func attempt(
        _ copy: URL, teamID: String,
        remove: @MainActor (URL, String) async throws -> RenameUpgrade.Removal,
        onRemoved: () -> Void, onNotRegistered: () -> Void = {}
    ) async -> Failure? {
        do {
            switch try await remove(copy, teamID) {
            case .removed:
                onRemoved()
                return nil
            case .changed:
                return Failure(message: L(
                    "That copy changed since it was checked, so it was left where it is."))
            case .unverified:
                return Failure(message: L("""
                    The signature of that copy could not be checked in time, so it was left \
                    where it is.
                    """))
            case .busy:
                // Removing it by hand now is what the lock prevents, so no Finder button.
                return Failure(message: L("""
                    Another run is still working, here or in another workspace. Look for it in \
                    that workspace's Run History, and try again when it finishes.
                    """), offersFinder: false)
            case .removedNotRegistered:
                onNotRegistered()
                return Failure(message: notMoved, offersFinder: false)
            }
        } catch {
            // The reason names the item, so it carries whatever the name holds.
            let reason = SharedWorkspace.strippingControlCharacters(error.localizedDescription)
            return Failure(message: L("""
                Could not move it to the Trash: \(reason) An app installed \
                by a package needs an administrator to remove it, for example with your \
                management tool.
                """))
        }
    }

    var body: some View {
        let lines = isGone
            ? [Self.notMoved]
            : Self.sentences(copy: copy, startsRuns: startsRuns, canRemove: canRemove)
        InlineBanner(
            icon: "square.on.square", tone: .warn,
            // Retry moves no file, so it stays where this account could not move one.
            action: canRemove || isGone ? button : nil
        ) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Not twice: the not-moved line is already above once the copy is gone.
                if let failure, !lines.contains(failure.message) {
                    Text(failure.message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if failure.offersFinder {
                        PNPButton(title: L("Show in Finder"), icon: "folder", size: .sm) {
                            NSWorkspace.shared.activateFileViewerSelecting([copy])
                        }
                    }
                }
                if let retryNote {
                    Text(retryNote)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .announces(lines.joined(separator: " "))
        }
    }

    private var button: InlineBannerAction {
        InlineBannerAction(
            label: isGone ? L("Retry") : L("Move to Trash"), isDisabled: isMoving, help: Self.shown(copy)
        ) {
            failure = nil
            retryNote = nil
            isMoving = true
            let wasGone = isGone
            Task {
                await moveToTrash(wasGone: wasGone)
                isMoving = false
            }
        }
    }

    private func moveToTrash(wasGone: Bool) async {
        let failed = await Self.attempt(
            copy, teamID: teamID, remove: Self.action(isGone: isGone, remove: remove, retry: retry),
            onRemoved: onRemoved, onNotRegistered: onNotRegistered)
        guard let failed else { return }
        failure = failed
        retryNote = Self.retryNote(wasGone: wasGone, failed: failed)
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

private let previewCopies: RenameUpgrade.Found = (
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

#Preview("Another copy this account cannot remove") {
    OtherCopyBanner(
        copy: URL(fileURLWithPath: "/Applications/JamfReports.app"), teamID: "TEAMABCDEF",
        canRemove: false, startsRuns: true, onRemoved: {})
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}

#Preview("Copy gone, background item not moved") {
    OtherCopyBanner(
        copy: URL(fileURLWithPath: "/Applications/JamfReports.app"), teamID: "TEAMABCDEF",
        isGone: true, onRemoved: {},
        retryNote: OtherCopyBanner.retryNote(
            wasGone: true, failed: .init(message: OtherCopyBanner.notMoved)))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}

#Preview("Another copy that stays") {
    OtherCopyBanner(
        copy: URL(fileURLWithPath: "/Applications/JamfReports.app"), teamID: "TEAMABCDEF",
        onRemoved: {},
        failure: .init(message: """
            Could not move it to the Trash: You do not have permission to move the file \
            “JamfReports” to the trash. An app installed by a package needs an administrator to \
            remove it, for example with your management tool.
            """)
    )
    .padding()
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .preferredColorScheme(.dark)
}
#endif
