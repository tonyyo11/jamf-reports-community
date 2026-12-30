import SwiftUI

/// The Jamf Protect row of Data Sources > Additional Products: Add, or CONNECTED / not found
/// with Reconnect and Disconnect. Disconnect writes config.yaml for `workspace` only.
struct ProtectProductControl: View {
    let workspace: String
    let state: ProtectConnection.State
    let demoMode: Bool
    /// The workspace runs on this login alone, so it cannot be disconnected.
    let isOnlyLogin: Bool
    let onConnect: () -> Void
    /// Called after config.yaml was rewritten, so the card reloads.
    let onDisconnected: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var confirmDisconnect = false
    /// What a disconnect did and what it did not, each shown while the workspace it was made
    /// for is the card's.
    @State private var note: ProfileSaveNote?
    @State private var errorText: ProfileSaveNote?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row
            caption(ProtectConnection.credentialsNote)
            if let line = note?.line(for: workspace) {
                caption(line).textSelection(.enabled).announces(line, event: note?.id)
            }
            if let line = errorText?.line(for: workspace) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .announces(line, event: errorText?.id)
            }
        }
        .onChange(of: workspace) { confirmDisconnect = false }
        .confirmationDialog(
            "Disconnect Jamf Protect?", isPresented: $confirmDisconnect, titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive, action: disconnect)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This turns off protect in this workspace's config.yaml and removes the profile name from it. The jamf-cli profile is not removed.")
        }
    }

    @ViewBuilder
    private var row: some View {
        switch state {
        case .notConnected:
            PNPButton(title: L("Add Jamf Protect"), icon: "shield.lefthalf.filled", size: .sm,
                      action: connect)
                .disabled(demoMode)
                .help(demoMode ? DemoData.liveOnlyHelp : "")
        case .connected(let profile):
            HStack(spacing: 8) {
                Pill(text: L("CONNECTED"), tone: .teal, icon: "checkmark")
                profileText(L("Jamf Protect · \(profile)"))
                actions
            }
        case .profileMissing(let profile):
            HStack(spacing: 8) {
                Pill(text: L("NOT FOUND"), tone: .warn, icon: "exclamationmark.triangle")
                profileText(L("Profile \(profile) not found in jamf-cli"))
                actions
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        PNPButton(title: L("Reconnect"), icon: "arrow.triangle.2.circlepath", size: .sm,
                  action: connect)
            .disabled(demoMode)
            .help(demoMode ? DemoData.liveOnlyHelp : "")
        if !isOnlyLogin {
            PNPButton(title: L("Disconnect"), icon: "xmark.circle", style: .ghost, size: .sm) {
                guard !demoMode else { return }
                confirmDisconnect = true
            }
            .disabled(demoMode)
            .help(demoMode ? DemoData.liveOnlyHelp : "")
        }
    }

    private func profileText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Reconnecting ends what the last disconnect said.
    private func connect() {
        note = nil
        errorText = nil
        onConnect()
    }

    private func disconnect() {
        guard !demoMode else { return }
        let missing: Bool
        let profile: String
        switch state {
        case .connected(let name): (missing, profile) = (false, name)
        case .profileMissing(let name): (missing, profile) = (true, name)
        case .notConnected: return
        }
        note = nil
        errorText = nil
        do {
            let report = try ProtectConnection.disconnect(workspace: workspace)
            errorText = nil
            let disconnected = ProtectConnection.disconnectedNote(profile: profile, profileMissing: missing)
            let kept = report.backupName.map {
                L("\(disconnected) A copy of config.yaml is in \($0).")
            } ?? disconnected
            note = ProfileSaveNote(
                profile: workspace,
                line: [kept, report.backupOmissionNote].compactMap { $0 }.joined(separator: " "))
            onDisconnected()
        } catch {
            errorText = ProfileSaveNote(
                profile: workspace,
                line: L("Couldn't disconnect Jamf Protect: \(error.localizedDescription)"))
        }
    }
}

#if DEBUG
extension ProtectProductControl {
    /// The control as it reads after a disconnect kept a copy of config.yaml that leaves out both
    /// addresses: the longest note a disconnect adds.
    fileprivate init(afterKeptCopy workspace: String) {
        self.init(workspace: workspace, state: .notConnected, demoMode: false, isOnlyLogin: false,
                  onConnect: {}, onDisconnected: {})
        var report = ConfigSaveReport()
        report.backupName = "config.yaml.bak-20261219-213045"
        report.backupOmitted = ["notify.url", "output.timestamp_authority"]
        let disconnected = ProtectConnection.disconnectedNote(
            profile: "acme-protect", profileMissing: false)
        _note = State(initialValue: ProfileSaveNote(profile: workspace, line: [
            L("\(disconnected) A copy of config.yaml is in \(report.backupName ?? "")."),
            report.backupOmissionNote,
        ].compactMap { $0 }.joined(separator: " ")))
    }
}

#Preview("Jamf Protect row, kept copy note") {
    Card(padding: 18) { ProtectProductControl(afterKeptCopy: "acme") }
        .padding(16)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}
#endif
