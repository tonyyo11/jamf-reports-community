import SwiftUI

/// The privileges box on onboarding's Connect step: what a full collect needs, what the server
/// settings sources use when granted, and what only the opt-in admin hygiene counts need.
struct OnboardingPrivilegesBox: View {
    let privileges: [CommandCatalog.Privilege]
    let usedWhenGranted: [CommandCatalog.Privilege]
    let optional: [CommandCatalog.Privilege]

    private func privilegeLabel(_ privilege: CommandCatalog.Privilege) -> Text {
        let name = Text(privilege.name).foregroundStyle(Theme.Colors.fg2)
        let source = Text(privilege.source.rawValue).foregroundStyle(Theme.Colors.fgMuted)
        return Text("\(name) \(source)")
    }

    /// Privileges for the server settings sources: collected by default, and quietly left out
    /// when the login lacks them.
    private var usedWhenGrantedGroup: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Used when granted; the app works without them")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
            Text(usedWhenGranted.map(\.name).joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(Theme.Colors.fg2)
        }
        .padding(.top, 4)
    }

    /// Privileges only the opt-in admin hygiene counts need; off by default, so none is required.
    private var optionalPrivilegesGroup: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Optional, only if you turn on admin hygiene")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
            Text(optional.map(\.name).joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(Theme.Colors.fg2)
            Text("View Local Admin Password can also read the passwords LAPS holds. \(ProductName.display) saves only a count.")
                .font(.caption2)
                .foregroundStyle(Theme.Colors.fg2)
        }
        .padding(.top, 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Required Jamf Pro API privileges")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 6) {
                ForEach(privileges, id: \.name) { privilege in
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.Chart.tealLight)
                        privilegeLabel(privilege).font(.caption)
                    }
                }
            }
            Text("Names marked jamf-cli come from jamf-cli's command list. It lists none for report and Classic commands, so \(ProductName.display) adds those from its own permissions page.")
                .font(.caption2)
                .foregroundStyle(Theme.Colors.fg2)
            usedWhenGrantedGroup
            optionalPrivilegesGroup
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.025))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

#if DEBUG
#Preview("Onboarding privileges") {
    OnboardingPrivilegesBox(
        privileges: CommandCatalog.bundledCollectPrivileges,
        usedWhenGranted: CommandCatalog.bundledUsedWhenGrantedPrivileges,
        optional: CommandCatalog.bundledOptionalPrivileges)
        .padding(.horizontal, Theme.Metrics.pagePadH)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .padding(.vertical)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
