import SwiftUI

/// jamf-cli connection status chip: a status dot (breathing when jamf-cli is
/// missing) + a version/mode label. A click opens a popover with the resolved
/// jamf-cli path. Extracted from `Titlebar` so it can sit as a system toolbar
/// item in the Liquid Glass shell (macOS 26) while staying a plain view on the
/// current chrome. Behavior is unchanged from the prior inline `Titlebar.statusChip`.
struct CLIStatusChip: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var showingPath = false

    var body: some View {
        // Demo mode never runs jamf-cli, so this Mac's copy (or its absence,
        // which pulsed amber on every demo screen) says nothing about the demo.
        let isWarn = !workspace.demoMode && workspace.jamfCLIPath == nil
        let dotColor = workspace.demoMode
            ? Theme.Colors.fgMuted : (isWarn ? Theme.Colors.warn : Theme.Colors.ok)
        return Button {
            showingPath.toggle()
        } label: {
            chipContent(isWarn: isWarn, dotColor: dotColor)
        }
        .buttonStyle(.plain)
        .help("Show the jamf-cli path")
        .popover(isPresented: $showingPath, arrowEdge: .bottom) {
            chipPopover
        }
    }

    /// The dot + label. On macOS 26 the system Liquid Glass toolbar already
    /// wraps the item in a glass capsule, so the chip draws no background of
    /// its own (a self-drawn rounded rect would nest visibly inside the
    /// capsule). On macOS 14/15 the standard toolbar gives the item no
    /// container, so the chip supplies its own.
    @ViewBuilder
    private func chipContent(isWarn: Bool, dotColor: Color) -> some View {
        let content = HStack(spacing: 6) {
            dot(isWarn: isWarn, color: dotColor)
            Text(cliStatusText)
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)

        if #available(macOS 26, *) {
            content
        } else {
            content.background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(workspace.demoMode
                          ? Theme.Colors.gold.opacity(0.08)
                          : Color.white.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
                    )
            )
        }
    }

    /// Breathing in the warn state, on a layer: a SwiftUI repeating animation redraws the
    /// whole window on every frame. The layer draws no shadow, so its glow stays still.
    @ViewBuilder
    private func dot(isWarn: Bool, color: Color) -> some View {
        if isWarn {
            LayerPulse(spec: .init(
                circle: true, color: color, fromOpacity: 1, toOpacity: 0.7, toScale: 0.85,
                duration: 1.0, autoreverses: true))
                .frame(width: 6, height: 6)
                .background(Circle().fill(color.opacity(0.6)).blur(radius: 3))
                .accessibilityHidden(true)
        } else {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .shadow(color: color.opacity(0.6), radius: 3)
        }
    }

    private var chipPopover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("JAMF-CLI PATH")
                .font(Theme.Fonts.mono(10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.Text.tertiary(contrast))
            Text(popoverPathText)
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Colors.fg)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(minWidth: 220, alignment: .leading)
    }

    private var popoverPathText: String {
        if workspace.demoMode { return DemoData.jamfCLINote }
        return workspace.jamfCLIPath ?? L("not found on PATH")
    }

    private var cliStatusText: String {
        Self.statusText(
            path: workspace.jamfCLIPath, version: workspace.jamfCLIVersion,
            demoMode: workspace.demoMode)
    }

    /// The chip's label. `nonisolated` so tests can call it without a view.
    nonisolated static func statusText(path: String?, version: String?, demoMode: Bool) -> String {
        if demoMode { return L("jamf-cli · demo") }
        guard path != nil else { return L("jamf-cli missing") }
        return L("jamf-cli \(version ?? "unknown") · live")
    }
}

#if DEBUG
#Preview("jamf-cli chip: missing and found") {
    VStack(alignment: .leading, spacing: 12) {
        chipPreview(path: nil)
        chipPreview(path: "/usr/local/bin/jamf-cli")
    }
    .padding(20)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

@MainActor
private func chipPreview(path: String?) -> some View {
    let workspace = WorkspaceStore(demoMode: false)
    workspace.jamfCLIPath = path
    return CLIStatusChip().environment(workspace)
}
#endif
