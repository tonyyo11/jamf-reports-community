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
