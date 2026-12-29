import SwiftUI

/// Reusable empty state component with optional icon, title, message, and action button.
/// Generalizes the pattern from CompliancePostureView and other screens with consistent
/// styling and accessibility support.
struct EmptyStateView: View {
    let icon: Image?
    let title: String
    let message: String
    let commands: [String]
    let primaryAction: EmptyStateAction?
    let secondaryAction: EmptyStateAction?

    @Environment(\.colorSchemeContrast) private var contrast

    /// `jamf-reports collect` for the tiers that collect `kinds` (no `--tiers` when none
    /// maps). `collect` has no default profile, so the profile is always named.
    nonisolated static func collectCommand(profile: String, kinds: [String]) -> String {
        let tiers = Set(kinds.compactMap(CollectionTier.tier(forReport:)))
        let command = "\(ProductName.command) collect \(ProfileName.profileOption(profile))"
        guard !tiers.isEmpty else { return command }
        let list = CollectionTier.allCases.filter(tiers.contains).map(\.rawValue)
        return command + " --tiers " + list.joined(separator: ",")
    }

    init(
        icon: Image? = nil,
        title: String,
        message: String,
        commands: [String] = [],
        primaryAction: EmptyStateAction? = nil,
        secondaryAction: EmptyStateAction? = nil
    ) {
        self.icon = icon
        self.title = title
        self.message = message
        self.commands = commands
        self.primaryAction = primaryAction
        self.secondaryAction = secondaryAction
    }

    /// Convenience initializer for SF Symbol icons
    init(
        systemImage: String,
        title: String,
        message: String,
        commands: [String] = [],
        primaryAction: EmptyStateAction? = nil,
        secondaryAction: EmptyStateAction? = nil
    ) {
        self.icon = Image(systemName: systemImage)
        self.title = title
        self.message = message
        self.commands = commands
        self.primaryAction = primaryAction
        self.secondaryAction = secondaryAction
    }

    /// For a state that says something failed: spoken when it appears (WCAG 4.1.3).
    func announced(_ failed: Bool = true) -> some View {
        announces(failed ? "\(title). \(message)" : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Only the text is one element; the button stays reachable on its own.
            VStack(alignment: .leading, spacing: 8) {
                if let icon = icon {
                    HStack {
                        icon
                            .font(.system(size: 28))
                            .foregroundStyle(Theme.Colors.fgMuted)
                            .accessibilityHidden(true)
                        Spacer()
                    }
                }

                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }

            if !commands.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(commands, id: \.self) { command in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(command)
                                .font(.caption.monospaced())
                                .foregroundStyle(Theme.Colors.fgMuted)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            CopyButton(text: command, what: L("command"))
                                .accessibilityValue(command)
                        }
                    }
                }
                .padding(.top, 4)
            }

            if primaryAction != nil || secondaryAction != nil {
                HStack {
                    if let primaryAction {
                        PNPButton(
                            title: primaryAction.label,
                            icon: primaryAction.icon,
                            style: .gold,
                            action: primaryAction.action
                        )
                    }
                    if let secondaryAction {
                        PNPButton(
                            title: secondaryAction.label,
                            icon: secondaryAction.icon,
                            action: secondaryAction.action
                        )
                    }
                    Spacer()
                }
                .padding(.top, 4)
            }
        }
    }
}

/// Action configuration for empty state primary button
struct EmptyStateAction {
    let label: String
    let icon: String?
    let action: @MainActor () -> Void

    init(label: String, icon: String? = nil, action: @MainActor @escaping () -> Void) {
        self.label = label
        self.icon = icon
        self.action = action
    }
}

#Preview("Basic empty state") {
    Card(padding: 24) {
        EmptyStateView(
            title: "No compliance snapshot yet",
            message: "Run `jamf-cli pro report security` to populate this screen."
        )
    }
    .frame(width: 400)
    .padding()
    .background(Theme.Colors.winBG)
}

#Preview("Empty state with icon") {
    Card(padding: 32) {
        EmptyStateView(
            systemImage: "desktopcomputer.and.arrow.down",
            title: "No computer inventory yet",
            message: "run Generate Report to populate"
        )
    }
    .frame(width: 400)
    .padding()
    .background(Theme.Colors.winBG)
}

#Preview("Empty state with action") {
    Card(padding: 18) {
        EmptyStateView(
            systemImage: "doc.badge.plus",
            title: "No reports yet",
            message: "run Generate from Overview",
            primaryAction: EmptyStateAction(
                label: "Go to Overview",
                icon: "house",
                action: { print("Navigate to Overview") }
            )
        )
    }
    .frame(width: 400)
    .padding()
    .background(Theme.Colors.winBG)
}