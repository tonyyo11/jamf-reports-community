import SwiftUI

/// True read/operation failure (corrupt file, permission denied, decode error) —
/// distinct from a legitimate "no data yet" empty state. Defaults a warning glyph
/// and an optional Retry action. Reuses `EmptyStateView`'s layout (one source of truth).
struct ErrorStateView: View {
    let title: String
    let message: String
    let commands: [String]
    let systemImage: String
    let retry: (@MainActor () -> Void)?
    /// A screen that repairs the failure, offered as a button beside Retry (Data Sources, to
    /// collect again). `commands` is for text a person types, never for a sentence.
    let remedy: Tab?

    init(title: String, message: String, commands: [String] = [],
         systemImage: String = "exclamationmark.triangle.fill", remedy: Tab? = nil,
         retry: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.message = message
        self.commands = commands
        self.systemImage = systemImage
        self.remedy = remedy
        self.retry = retry
    }

    /// Opens `tab` the way every other jump does, through `.navigateToTab`.
    @MainActor static func open(_ tab: Tab) {
        NotificationCenter.default.post(
            name: .navigateToTab, object: nil, userInfo: ["tab": tab.rawValue])
    }

    var body: some View {
        EmptyStateView(
            systemImage: systemImage,
            title: title,
            message: message,
            commands: commands,
            primaryAction: retry.map {
                EmptyStateAction(label: L("Retry"), icon: "arrow.clockwise", action: $0)
            },
            secondaryAction: remedyAction
        )
        .announces("\(title). \(message)")
    }

    /// The button beside Retry: the one `body` draws, so a test that fires it tests the card.
    var remedyAction: EmptyStateAction? {
        remedy.map { tab in
            EmptyStateAction(label: L("Open \(tab.label)"), icon: tab.sfSymbol) {
                Self.open(tab)
            }
        }
    }

    /// Test seam: fire the remedy action without a rendered button.
    @MainActor func invokeRemedyForTesting() { remedyAction?.action() }

    /// Test seam: fire the retry action without a rendered button.
    @MainActor func invokeRetryForTesting() { retry?() }
}
