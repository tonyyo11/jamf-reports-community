import SwiftUI

/// Data Sources' Environment card (spec 6, D23): one row per product slot, with Check and
/// Remove. Add and Change go through the Add sheet until P5 and P6.
struct EnvironmentCard: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    let state: EnvironmentCardState
    let onAddProtect: () -> Void
    let onChanged: () -> Void
    @State private var pendingRemoval: EnvironmentCardState.Row?
    /// Check verdicts by jamf-cli profile name: two slots can name one profile.
    @State private var checks: [String: String] = [:]
    @State private var checking: Set<String> = []
    @State private var actionError: String?
    @State private var backupNote: String?
    @State private var pendingMerge: WorkspaceMergeJournal.Pending = .none
    /// The workspace task, the sheet's dismissal and a failed merge each reload the journal.
    @State private var journalReads = ReadSequence()
    @State private var mergeSession: MergeSession?
    @State private var confirmStartOver = false
    /// `WorkspaceMergeCandidates.list`, read in a task: it checks a folder per profile.
    @State private var mergeCandidates: [String] = []

    private struct MergeSession: Identifiable {
        let id = UUID()
        let model: WorkspaceMergeModel
        let resumes: Bool
    }

    private var demo: Bool { workspace.demoMode }

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                header
                ForEach(state.rows) { row in rowView(row) }
                mergeSection
                if let backupNote {
                    Text(backupNote).font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                        .announces(backupNote)
                }
                if let actionError {
                    Text(actionError).font(.caption).foregroundStyle(Theme.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .announces(actionError)
                }
            }
        }
        .task(id: state.workspace) { await reloadPendingMerge() }
        .task(id: mergeCandidatesKey) { await reloadMergeCandidates() }
        .sheet(item: $mergeSession, onDismiss: { Task { await reloadPendingMerge() } }) { session in
            WorkspaceMergeSheet(
                model: session.model, candidates: mergeCandidates, resumes: session.resumes,
                onFinished: mergeFinished, onFailed: { Task { await reloadPendingMerge() } })
        }
        .confirmationDialog(
            pendingRemoval.map { Self.removalTitle(for: $0.slot) }
                ?? L("Remove from this environment?"),
            isPresented: removalBinding,
            presenting: pendingRemoval
        ) { row in
            Button(L("Remove"), role: .destructive) { remove(row) }
        } message: { row in
            Text(L("The jamf-cli profile \(ConfigSchema.displayText(row.profile ?? "")) and its snapshots stay."))
        }
        .confirmationDialog(L("Start the merge over?"), isPresented: $confirmStartOver) {
            Button(L("Start over"), role: .destructive) { startOver() }
        } message: {
            Text(L("The unfinished merge's record moves into its merged folder. Files it already copied stay where they are."))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .foregroundStyle(Theme.Colors.goldBright).font(.system(size: 16))
                SectionHeader(title: L("Environment"))
                Spacer()
                Text(ConfigSchema.displayText(state.workspace))
                    .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
            }
            if !state.fromBlock {
                Text(L("From this workspace's settings. The first change writes a profiles block to config.yaml."))
                    .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func rowView(_ row: EnvironmentCardState.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(row.product).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.Text.primary)
                Text(row.profile.map(ConfigSchema.displayText) ?? L("Not set"))
                    .font(.subheadline).foregroundStyle(Theme.Text.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            WrappingRow { pills(row) }
            WrappingRow { actions(row) }
            if let verdict = row.profile.flatMap({ checks[$0] }) {
                Text(verdict).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                    .announces(verdict)
            }
        }
    }

    @ViewBuilder
    private func pills(_ row: EnvironmentCardState.Row) -> some View {
        if let auth = row.authMethod {
            Pill(text: JamfCLIAuthMethod.displayName(raw: auth), tone: .muted)
        }
        if let level = row.level {
            if level == .organization {
                Pill(text: L("Cannot serve Platform reports"), tone: .warn,
                     icon: "exclamationmark.triangle")
                    .help(EnvironmentProfiles.organizationLevelPlatformReason)
            } else {
                Pill(text: level.displayName, tone: .teal)
            }
        }
        if let date = row.newestSnapshot {
            Text(L("Newest snapshot \(Localization.relative(date, to: demo ? DemoData.referenceDate : Date()))"))
                .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
        }
        if row.pinNeedsConfirming {
            Pill(text: L("Confirm in Config Doctor"), tone: .warn)
        }
    }

    @ViewBuilder
    private func actions(_ row: EnvironmentCardState.Row) -> some View {
        let help = demo ? DemoData.liveOnlyHelp : ""
        if let profile = row.profile {
            PNPButton(title: L("Check"), icon: "stethoscope", style: .ghost, size: .sm) {
                check(row)
            }
            .disabled(demo || checking.contains(profile) || row.level == .organization)
            .help(row.level == .organization && !demo
                  ? EnvironmentProfiles.organizationLevelPlatformReason : help)
        }
        if row.slot == .platform || row.slot == .protect {
            // "Change…" is the verb; the Overview's "Change" tile is the noun.
            PNPButton(title: row.profile == nil ? L("Add") : L("Change…"),
                      icon: row.profile == nil ? "plus" : "arrow.triangle.2.circlepath",
                      style: .ghost, size: .sm) { add(row) }
                .disabled(demo).help(help)
        }
        if row.canRemove {
            PNPButton(title: L("Remove"), icon: "xmark.circle", style: .ghost, size: .sm) {
                pendingRemoval = row
            }
            .disabled(demo).help(help)
        }
    }

    private var platformSlot: String? { state.rows.first { $0.slot == .platform }?.profile }

    /// Everything the candidate list reads, so the task runs again when one changes.
    private var mergeCandidatesKey: [String] {
        [String(demo), state.workspace, platformSlot ?? ""] + workspace.profiles.map {
            "\($0.name)|\(String(describing: $0.status))|\(String(describing: $0.auth))|\($0.product)"
        }
    }

    private func reloadMergeCandidates() async {
        guard !demo else { mergeCandidates = []; return }
        let target = state.workspace, slot = platformSlot, profiles = workspace.profiles
        mergeCandidates = await Task.detached {
            WorkspaceMergeCandidates.list(
                target: target, targetPlatformSlot: slot, profiles: profiles,
                hasWorkspace: { ProfileService.hasWorkspace($0) })
        }.value
    }

    @ViewBuilder
    private var mergeSection: some View {
        if pendingMerge != .none {
            MergeResumeBanner(
                readable: pendingMerge.canResume, foreign: pendingMerge.isForeign,
                onResume: { startMerge(resumes: true) },
                onStartOver: { confirmStartOver = true })
        } else if !mergeCandidates.isEmpty {
            WrappingRow {
                PNPButton(title: L("Merge another workspace into this one"),
                          icon: "arrow.triangle.merge", style: .ghost, size: .sm) {
                    startMerge(resumes: false)
                }
            }
        }
    }

    private func reloadPendingMerge() async {
        let target = state.workspace
        let ticket = journalReads.begin()
        let journal = demo ? .none : await Task.detached {
            WorkspaceMergeJournal.state(target: target)
        }.value
        guard target == state.workspace, journalReads.isLatest(ticket) else { return }
        pendingMerge = journal
    }

    private func startMerge(resumes: Bool) {
        guard !demo else { return }
        let store = workspace
        let deps = WorkspaceMergeModel.Dependencies.live { from, to, keepTarget in
            await MainActor.run {
                let policy = AutomationPolicy.current().replacingWorkspace(
                    from, with: to, keepTargetExcluded: keepTarget)
                AppSupport.defaults.set(policy.serialize(), forKey: AutomationPolicy.storageKey)
            }
            await store.applyAutomationPolicy()
        }
        let model = WorkspaceMergeModel(target: state.workspace, deps: deps)
        // A resume opens on its progress, not on the chooser for a new merge.
        if resumes { model.phase = .checking }
        mergeSession = MergeSession(model: model, resumes: resumes)
    }

    private func startOver() {
        let target = state.workspace
        actionError = nil
        Task {
            do {
                try await WorkspaceMergeExecutor.startOver(
                    target: target, deps: .live(rewritePolicy: { _, _, _ in }))
            } catch {
                guard target == state.workspace else { return }
                actionError = error.localizedDescription
            }
            await reloadPendingMerge()
        }
    }

    /// Discovery, the sidebar and the active profile (P5's owner switch) read the new layout.
    private func mergeFinished(_ folder: String) {
        _ = journalReads.begin()
        pendingMerge = .none
        workspace.toast = Toast(
            message: L("Merge finished. The source folder is in \(ConfigSchema.fullDisplayText(folder).text)."),
            style: .success)
        workspace.credentialsChanged()
        onChanged()
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private func add(_ row: EnvironmentCardState.Row) {
        actionError = nil
        if row.slot == .protect {
            onAddProtect()
        } else {
            NotificationCenter.default.post(
                name: .showAddSheet, object: nil,
                userInfo: ["product": AddSheetPlan.NewProduct.platformAPI.rawValue])
        }
    }

    private func check(_ row: EnvironmentCardState.Row) {
        guard !demo, let profile = row.profile else { return }
        actionError = nil
        checking.insert(profile)
        // The last verdict goes, so the same one is spoken again when it comes back.
        checks[profile] = nil
        let started = state.workspace
        if row.slot == .securityCloud {
            Task {
                let line = await SecurityCloudCheck.run(profile: profile)
                checking.remove(profile)
                guard started == state.workspace else { return }
                checks[profile] = line ?? L("jamf-cli is not installed.")
            }
            return
        }
        let service = CLIDoctorService(executor: DefaultCLIExecutor(bridge: CLIBridge()))
        Task {
            let outcome = await service.run(profile: profile)
            checking.remove(profile)
            // A switch to another workspace rebuilt this view's state; its result is not ours.
            guard started == state.workspace else { return }
            switch outcome {
            case .notInstalled: checks[profile] = L("jamf-cli is not installed.")
            case .failed(let reason): checks[profile] = ConfigSchema.displayText(reason)
            case .report(let report):
                if report.health == .notChecked {
                    checks[profile] = SourcesView.noConnectionCheckNote
                    return
                }
                checks[profile] = SourcesView.healthPill(report.health).label + " · "
                    + SourcesView.connectivitySummary(report.connectivity)
            }
        }
    }

    private func remove(_ row: EnvironmentCardState.Row) {
        guard !demo else { return }
        let started = state.workspace
        actionError = nil
        backupNote = nil
        Task {
            do {
                // Protect goes through its own disconnect, which writes the old keys on a file
                // without a block and the slot under one.
                let report = try await Task.detached {
                    row.slot == .protect
                        ? try ProtectConnection.disconnect(workspace: started)
                        : try ProfilesConfigWriter.save(row.slot, to: nil, workspace: started)
                }.value
                guard started == state.workspace else { return }
                if let profile = row.profile { checks[profile] = nil }
                backupNote = report.backupName.map {
                    [L("A copy of config.yaml is in \($0)."), report.backupOmissionNote]
                        .compactMap { $0 }.joined(separator: " ")
                }
                onChanged()
            } catch {
                guard started == state.workspace else { return }
                actionError = error.localizedDescription
            }
        }
    }
}

/// Shown on the Environment card while a merge's journal is pending.
struct MergeResumeBanner: View {
    /// False when the journal cannot be read: only Start over is offered.
    var readable = true
    /// Started on another Mac or changed since: only Start over is offered.
    var foreign = false
    var onResume: () -> Void
    var onStartOver: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let note = foreign
                ? L("A merge into this workspace was started on another Mac, or its files changed.")
                : readable
                ? L("A merge into this workspace did not finish.")
                : L("A merge into this workspace did not finish and its record can't be read.")
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                action: readable
                    ? .init(label: L("Resume"), icon: "play.fill", handler: onResume) : nil,
                announcement: note
            ) {
                Text(note)
            }
            WrappingRow {
                PNPButton(title: L("Start over…"), icon: "arrow.counterclockwise",
                          style: .ghost, size: .sm, action: onStartOver)
            }
        }
    }
}

#if DEBUG
private func previewRow(
    _ slot: ProfilesConfigWriter.Slot, _ product: String, _ profile: String?,
    level: PlatformScopeLevel? = nil, pin: Bool = false
) -> EnvironmentCardState.Row {
    EnvironmentCardState.Row(
        slot: slot, product: product, profile: profile,
        authMethod: profile == nil ? nil : slot == .platform ? "platform" : "oauth2", level: level,
        newestSnapshot: profile == nil ? nil : Date().addingTimeInterval(-7200),
        pinNeedsConfirming: pin)
}

private let previewState = EnvironmentCardState(
    workspace: "acme", fromBlock: false,
    rows: [
        previewRow(.jamfPro, "Jamf Pro", "acme"),
        previewRow(.platform, "Platform API", "acme-platform", level: .organization, pin: true),
        previewRow(.protect, "Jamf Protect", nil),
    ])

#Preview("Merge resume banner") {
    Card(padding: 18) {
        VStack(spacing: 12) {
            MergeResumeBanner(onResume: {}, onStartOver: {})
            MergeResumeBanner(readable: false, onResume: {}, onStartOver: {})
        }
    }
        .padding(16)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}

#Preview("Environment card") {
    EnvironmentCard(state: previewState, onAddProtect: {}, onChanged: {})
        .environment(WorkspaceStore(demoMode: true))
        .padding(16)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}

extension EnvironmentCard {
    /// The card as it reads after a removal kept a copy of config.yaml that leaves out both
    /// addresses, which is the longest note a save adds.
    fileprivate init(afterKeptCopy state: EnvironmentCardState) {
        self.init(state: state, onAddProtect: {}, onChanged: {})
        var report = ConfigSaveReport()
        report.backupName = "config.yaml.bak-20261219-213045"
        report.backupOmitted = ["notify.url", "output.timestamp_authority"]
        _backupNote = State(initialValue: [
            L("A copy of config.yaml is in \(report.backupName ?? "")."), report.backupOmissionNote,
        ].compactMap { $0 }.joined(separator: " "))
    }
}

#Preview("Environment card, kept copy note") {
    EnvironmentCard(afterKeptCopy: previewState)
        .environment(WorkspaceStore(demoMode: true))
        .padding(16)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .preferredColorScheme(.dark)
}
#endif

extension EnvironmentCard {
    /// One title per product a row can disconnect. Internal for tests.
    nonisolated static func removalTitle(for slot: ProfilesConfigWriter.Slot) -> String {
        switch slot {
        case .protect: L("Remove Jamf Protect from this environment?")
        case .platform: L("Remove Platform API from this environment?")
        case .securityCloud: L("Remove Jamf Security Cloud from this environment?")
        case .jamfPro, .jamfSchool: L("Remove from this environment?")
        }
    }
}
