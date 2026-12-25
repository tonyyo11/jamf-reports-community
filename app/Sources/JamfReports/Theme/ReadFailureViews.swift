import SwiftUI

/// The warning over the rows that did read when part of a screen's read failed. One banner for
/// every screen that keeps what it could read: the sentence is the screen's own
/// (`<Service>.text(for:)`), and Retry reloads it.
struct PartialReadBanner: View {
    let text: String
    let retry: @MainActor () -> Void

    var body: some View {
        InlineBanner(
            icon: "exclamationmark.triangle.fill", tone: .warn,
            action: InlineBannerAction(label: L("Retry"), icon: "arrow.clockwise") { retry() },
            announcement: text
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                Text("Showing what could be read.")
            }
        }
    }
}

/// The card for a read that did not happen and left no rows: the same error state as the
/// posture screens. `remedy` is the screen that repairs it, when there is one.
struct ReadFailureCard: View {
    let title: String
    let text: String
    var remedy: Tab?
    var commands: [String] = []
    let retry: @MainActor () -> Void

    var body: some View {
        Card(padding: 24) {
            ErrorStateView(
                title: title, message: text, commands: commands, remedy: remedy, retry: retry)
        }
    }
}

extension ReadFailureCard {
    /// A refused data folder, on a screen whose empty state offers a collect: the collect would
    /// refuse the same folder, so this names the setting and offers Retry alone.
    init(
        refusedFolder refusal: WorkspacePaths.DataDirRefusal,
        doctorAvailable: Bool,
        retry: @escaping @MainActor () -> Void
    ) {
        self.init(
            title: L("Data folder not read"),
            text: SourcesView.dataFolderNotUsedText(refusal, doctorAvailable: doctorAvailable),
            remedy: doctorAvailable ? nil : .sources, retry: retry)
    }
}

/// The refused-folder card as a screen uses it: it names Config Doctor only where the Health
/// Audit tab is shown, and offers Data Sources where it is not.
struct RefusedFolderCard: View {
    let refusal: WorkspacePaths.DataDirRefusal
    let retry: @MainActor () -> Void
    @Environment(WorkspaceStore.self) private var workspace
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""

    var body: some View {
        ReadFailureCard(
            refusedFolder: refusal,
            doctorAvailable: workspace.tabVisibility(hiddenRaw: hiddenTabsRaw).isVisible(.audit),
            retry: retry)
    }
}

/// What a screen draws for one `SnapshotRead`: the error card for a read that did not happen
/// (Data Sources as its remedy when re-collecting repairs it), the caller's own state for
/// nothing collected, and the caller's content for what was read. The read happens before the
/// view, so this takes the result and never a URL. The sentence is the screen's own
/// (`<Service>.text(for:)`); a banner over partly read content belongs to that content, since
/// Jamf Protect's offers Refresh (a collect) where `PartialReadBanner`'s Retry only reloads.
struct SnapshotReadStateView<Value: Sendable, Content: View, Empty: View>: View {
    let read: SnapshotRead<Value>
    let failureTitle: String
    let sentence: (PostureReadFailure) -> String
    let retry: @MainActor () -> Void
    @ViewBuilder let notCollected: () -> Empty
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        switch read {
        case .notCollected:
            notCollected()
        case .notRead(let failure):
            ReadFailureCard(
                title: failureTitle, text: sentence(failure), remedy: failure.remedyTab,
                retry: retry)
        case .value(let value):
            content(value)
        }
    }
}

#if DEBUG
#Preview("Snapshot read state: each case") {
    VStack(spacing: Theme.Metrics.cardPad) {
        ForEach(0..<3, id: \.self) { index in
            SnapshotReadStateView(
                read: [
                    SnapshotRead<[String]>.notCollected, .notRead(.folderNotUsed),
                    .value(["mac-1", "mac-2"]),
                ][index],
                failureTitle: "Couldn't read Jamf Protect data",
                sentence: { _ in "Couldn't read the latest Jamf Protect snapshot." },
                retry: {},
                notCollected: {
                    Card(padding: 24) {
                        EmptyStateView(
                            systemImage: "shield.lefthalf.filled",
                            title: "No Jamf Protect data yet",
                            message: "Its data arrives with the next collect.")
                    }
                },
                content: { rows in
                    Card(padding: 24) { Text(rows.joined(separator: ", ")) }
                })
        }
    }
    .padding(Theme.Metrics.cardPad)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Read failure: banner and card") {
    VStack(spacing: Theme.Metrics.cardPad) {
        PartialReadBanner(
            text: "Couldn't read the latest blueprint snapshot — blueprint-status-20261220.json may be corrupt.",
            retry: {})
        ReadFailureCard(
            title: "Couldn't read DDM data",
            text: "Couldn't read the latest blueprint snapshot — blueprint-status-20261220.json may be corrupt.",
            remedy: .sources, retry: {})
        ReadFailureCard(refusedFolder: .folderNotUsed, doctorAvailable: true, retry: {})
    }
    .padding(Theme.Metrics.cardPad)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
