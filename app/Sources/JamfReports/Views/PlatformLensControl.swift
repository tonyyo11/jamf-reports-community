import SwiftUI

/// The pop-up button both Overviews carry to narrow their figures to one platform. The list is
/// `WorkspaceStore.lensPlatforms`; callers draw it only when `showsPlatformLens`.
struct PlatformLensControl: View {
    @Environment(WorkspaceStore.self) private var workspace

    var body: some View {
        HStack(spacing: 10) {
            Text(L("Platform")).font(Theme.Fonts.kicker).foregroundStyle(Theme.Colors.fgMuted)
            Picker(L("Platform"), selection: choice) {
                Text(L("All platforms")).tag(DevicePlatform?.none)
                ForEach(workspace.lensPlatforms, id: \.self) { platform in
                    Text(LShown(platform.rawValue)).tag(Optional(platform))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            if let lens = workspace.platformLens {
                Text(L("Showing \(LShown(lens.rawValue)) only"))
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                PNPButton(title: L("Show all platforms"), size: .sm) {
                    workspace.platformLens = nil
                }
            }
        }
    }

    private var choice: Binding<DevicePlatform?> {
        Binding(get: { workspace.platformLens }, set: { workspace.platformLens = $0 })
    }
}

/// A section a platform choice leaves unchanged says so beneath it; with no choice it is drawn
/// as it always was.
struct AllPlatformsCaptioned<Content: View>: View {
    let lensed: Bool
    @ViewBuilder let content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if lensed {
            VStack(alignment: .leading, spacing: 6) {
                content
                Text(L("All platforms"))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        } else {
            content
        }
    }
}
