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
            action: InlineBannerAction(label: L("Retry"), icon: "arrow.clockwise") { retry() }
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

#if DEBUG
#Preview("Read failure: banner and card") {
    VStack(spacing: Theme.Metrics.cardPad) {
        PartialReadBanner(
            text: "Couldn't read the latest blueprint snapshot — blueprint-status-20261220.json may be corrupt.",
            retry: {})
        ReadFailureCard(
            title: "Couldn't read DDM data",
            text: "Couldn't read the latest blueprint snapshot — blueprint-status-20261220.json may be corrupt.",
            remedy: .sources, retry: {})
    }
    .padding(Theme.Metrics.cardPad)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
