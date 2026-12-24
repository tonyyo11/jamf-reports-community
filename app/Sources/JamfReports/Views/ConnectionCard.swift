import SwiftUI

/// Data Sources card for a Jamf Platform API Connection: the profiles that share one Jamf
/// Account integration's client ID and secret. Shown when the active profile is a member of one,
/// or uses the Platform API and is in none (then it offers to start one). The app records the
/// grouping per Mac (`ConnectionStore`) and never keeps the secret.
struct ConnectionCard: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var sheet: Sheet?
    @State private var pendingRemoval: Connection.Member?
    @State private var actionError: String?

    enum Sheet: String, Identifiable {
        case add, updateAll, rename
        var id: String { rawValue }
    }

    private var activeProfile: JamfCLIProfile? { Self.activeProfile(in: workspace) }

    private static func activeProfile(in workspace: WorkspaceStore) -> JamfCLIProfile? {
        workspace.profiles.first { $0.name == workspace.profile }
    }

    private var state: ConnectionCardState { Self.state(in: workspace) }

    static func state(in workspace: WorkspaceStore) -> ConnectionCardState {
        ConnectionCardState.resolve(
            profile: workspace.profile, authMethod: activeProfile(in: workspace)?.authMethod ?? "",
            connections: workspace.activeConnections,
            unreadable: workspace.activeConnectionsUnreadable)
    }

    private var liveOnlyHelp: String { workspace.demoMode ? DemoData.liveOnlyHelp : "" }

    var body: some View {
        Group {
            switch state {
            case .member(let connection): memberCard(connection)
            case .canStart: startCard(unreadable: false)
            case .unreadable: startCard(unreadable: true)
            case .hidden: EmptyView()
            }
        }
        .sheet(item: $sheet) { sheet in
            if case .member(let connection) = state { sheetContent(sheet, connection) }
        }
    }

    // MARK: - Member card

    private func memberCard(_ connection: Connection) -> some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                header(connection)
                Text("These profiles share one Jamf Account integration's client ID and secret. Removing a profile here changes only this grouping.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(connection.members, id: \.profile) { memberRow($0, in: connection) }
                }
                actions
                if let actionError {
                    Text(actionError).font(.caption).foregroundStyle(Theme.Colors.danger)
                        .announces(actionError)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .confirmationDialog(
            "Remove \"\(pendingRemoval?.label ?? "")\" from \(connection.name)?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from connection", role: .destructive) { removePending() }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("The jamf-cli profile and its workspace are not deleted. The profile moves out of this connection's group.")
        }
    }

    private func header(_ connection: Connection) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(Theme.Colors.goldBright)
                .font(.system(size: 16))
            SectionHeader(title: L("Connection · \(connection.name)"))
            Spacer()
            Pill(text: GatewayRegion(rawValue: connection.region.rawValue)?.label ?? L("Other region"))
            Pill(text: connection.level == .tenant ? L("Tenant (legacy)") : L("Environment"), tone: .gold)
        }
    }

    private func memberRow(_ member: Connection.Member, in connection: Connection) -> some View {
        let hasWorkspace = workspace.initializedProfiles.contains { $0.name == member.profile }
        return HStack(spacing: 8) {
            Text(member.label).font(.callout.weight(.medium)).foregroundStyle(Theme.Colors.fg)
            Mono(text: member.profile, size: 11, color: Theme.Colors.fg2)
            if member.profile == workspace.profile { Pill(text: L("Active"), tone: .gold) }
            Spacer()
            Pill(text: productLabel(member.product),
                 tone: member.product == .unknown ? .muted : .teal)
            Pill(text: hasWorkspace ? L("Workspace") : L("No workspace"),
                 tone: hasWorkspace ? .teal : .muted)
            PNPButton(title: L("Remove"), style: .ghost, size: .sm) {
                guard !workspace.demoMode else { return }
                pendingRemoval = member
            }
            .disabled(workspace.demoMode)
            .help(workspace.demoMode
                ? DemoData.liveOnlyHelp
                : L("Remove from this connection. The profile and workspace stay."))
        }
    }

    private func productLabel(_ product: Connection.Member.Product) -> String {
        switch product {
        case .pro: L("Jamf Pro")
        case .school: L("Jamf School")
        case .unknown: L("Product unknown")
        }
    }

    private var actions: some View {
        WrappingRow(spacing: 8) {
            actionButton(L("Add environments\u{2026}"), icon: "plus", help: "") { sheet = .add }
            actionButton(
                L("Update credentials for all\u{2026}"), icon: "key.horizontal",
                help: L("Re-register every profile in this connection with a new client secret.")
            ) { sheet = .updateAll }
            actionButton(L("Rename\u{2026}"), icon: "pencil", help: "") { sheet = .rename }
        }
    }

    private func actionButton(
        _ title: String, icon: String, help: String, action: @escaping () -> Void
    ) -> some View {
        PNPButton(title: title, icon: icon, size: .sm) {
            guard !workspace.demoMode else { return }
            action()
        }
        .disabled(workspace.demoMode)
        .help(workspace.demoMode ? DemoData.liveOnlyHelp : help)
    }

    // MARK: - Start card

    private func startCard(unreadable: Bool) -> some View {
        ConnectionStartCard(
            profile: workspace.profile, unreadable: unreadable, isDisabled: workspace.demoMode,
            help: liveOnlyHelp, actionError: actionError, start: startConnection)
    }

    // MARK: - Sheets

    @ViewBuilder
    private func sheetContent(_ sheet: Sheet, _ connection: Connection) -> some View {
        switch sheet {
        case .add: credentialsSheet(.addEnvironments, connection)
        case .updateAll: credentialsSheet(.updateAll, connection)
        case .rename:
            ConnectionRenameSheet(
                connection: connection, store: workspace.connectionStore,
                onSaved: { workspace.reloadConnections() })
        }
    }

    private func credentialsSheet(
        _ mode: ConnectionCredentialsModel.Mode, _ connection: Connection
    ) -> some View {
        ConnectionCredentialsSheet(
            model: ConnectionCredentialsModel(
                connection: connection, mode: mode,
                dependencies: ConnectionCredentialsModel.liveDependencies(
                    profiles: { [workspace] in workspace.profiles },
                    store: workspace.connectionStore)),
            onFinished: { changed in
                if changed { workspace.credentialsChanged() }
                workspace.reloadConnections()
            },
            onSetUpSchool: {
                NotificationCenter.default.post(
                    name: .showAddSheet, object: nil,
                    userInfo: ["product": AddSheetPlan.NewProduct.jamfSchool.rawValue])
            })
    }

    // MARK: - Actions

    private func removePending() {
        guard let member = pendingRemoval, !workspace.demoMode else { return }
        pendingRemoval = nil
        do {
            try workspace.connectionStore.removeMember(profile: member.profile)
            actionError = nil
        } catch {
            actionError = L("Could not update the connection: \(error.localizedDescription)")
        }
        workspace.reloadConnections()
    }

    private func startConnection() {
        guard !workspace.demoMode else { return }
        Task {
            // Off the main actor: the file is jamf-cli's, on a path the environment can move.
            let text = await Task.detached {
                ProfileService.readConfigFileText(at: ProfileService.defaultConfigFileURL)
            }.value
            do {
                try ConnectionStarter.start(
                    profile: workspace.profile, storedURL: activeProfile?.url ?? "",
                    configText: text, store: workspace.connectionStore)
                actionError = nil
            } catch {
                actionError = L("Could not start the connection: \(error.localizedDescription)")
            }
            workspace.reloadConnections()
        }
    }
}

/// The card of a Platform API profile in no known connection. It takes what it draws, so a
/// preview can draw it with the connections file unreadable.
private struct ConnectionStartCard: View {
    let profile: String
    let unreadable: Bool
    let isDisabled: Bool
    let help: String
    let actionError: String?
    let start: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .foregroundStyle(Theme.Colors.goldBright)
                        .font(.system(size: 16))
                    SectionHeader(title: L("Connection"))
                }
                if unreadable {
                    let note = L("The list of connections on this Mac could not be read.")
                    InlineBanner(
                        icon: "exclamationmark.triangle.fill", tone: .warn, announcement: note
                    ) {
                        Text(note)
                    }
                }
                Text(unreadable
                    ? L("This profile may already be part of a connection. Starting one begins a new list, and only once a copy of the old one is kept.")
                    : L("This profile uses the Jamf Platform API but is not part of a connection. Start one to add the other environments of the same Jamf Account integration, each with its own jamf-cli profile."))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                PNPButton(title: L("Start a connection with \(profile)"), icon: "plus",
                          size: .sm, action: start)
                    .disabled(isDisabled)
                    .help(help)
                if let actionError {
                    Text(actionError).font(.caption).foregroundStyle(Theme.Colors.danger)
                        .announces(actionError)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

#if DEBUG
#Preview("Connection: none, and the list could not be read") {
    VStack(spacing: 16) {
        ForEach([false, true], id: \.self) { unreadable in
            ConnectionStartCard(
                profile: "acme-prod", unreadable: unreadable, isDisabled: false, help: "",
                actionError: nil, start: {})
        }
    }
    .padding(20)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
