import SwiftUI

/// Opens the Add sheet from anywhere in the shell; `ContentView` presents it. `userInfo["product"]`
/// may name an `AddSheetPlan.NewProduct` raw value to open on.
extension Notification.Name {
    static let showAddSheet = Notification.Name("JamfReports.showAddSheet")
}

struct AddSheetRequest: Identifiable {
    let id = UUID()
    var product: AddSheetPlan.NewProduct?
}

extension AddSheetPlan.NewProduct {
    var title: String {
        switch self {
        case .jamfPro: L("Jamf Pro")
        case .platformAPI: L("Platform API")
        case .jamfSchool: L("Jamf School")
        }
    }

    var icon: String {
        switch self {
        case .jamfPro: "server.rack"
        case .platformAPI: "person.badge.key.fill"
        case .jamfSchool: "graduationcap.fill"
        }
    }

    var summary: String {
        switch self {
        case .jamfPro: L("A Jamf Pro server with an API client (OAuth2): on-prem, GovCloud or cloud.")
        case .platformAPI: L("A Jamf Account integration, recommended for Jamf Cloud.")
        case .jamfSchool: L("A Jamf School network, with its Network ID and API key.")
        }
    }

    /// The onboarding path and connection type this product runs.
    @MainActor var onboarding: (OnboardingFlow.ProductPath, OnboardingFlow.ProConnectionType?) {
        switch self {
        case .jamfPro: (.pro, .oauth2)
        case .platformAPI: (.pro, .platformGateway)
        case .jamfSchool: (.school, nil)
        }
    }
}

/// One Add flow (environment spec 5.1, first slice): Settings › Add connection, the workspace
/// menu's Add item and Data Sources' Jamf School suggestion all open it. New workspace runs the
/// product's onboarding path; Add to current connects Jamf Protect to the active Jamf Pro
/// workspace; the profiles jamf-cli already has that no workspace uses are listed for either.
struct AddSheet: View {
    var requested: AddSheetPlan.NewProduct?
    /// Starts the onboarding path for a new workspace; the sheet has closed by then.
    var onStartOnboarding: (AddSheetPlan.NewProduct) -> Void
    /// The two effects of adding a Platform profile, so tests can stand in for jamf-cli and the
    /// config.yaml write. `hostVerdict` blocks on jamf-cli, so the default runs it detached.
    var hostVerdict: @Sendable (_ workspace: String, _ platform: String) async
        -> PlatformHostCheck.Verdict = { workspace, platform in
            await Task.detached {
                AddSheetPlan.liveHostVerdict(workspace: workspace, platform: platform)
            }.value
        }
    /// The ID check Connect new runs, so a profile it refused cannot be added from the listing.
    /// No jamf-cli to ask reads as undecided, as everywhere else.
    var connectionCheck: @Sendable (_ profile: String) async -> ConnectionCheck.Verdict = { profile in
        guard let binary = ExecutableLocator.locate("jamf-cli") else {
            return .undecided(exitCode: nil)
        }
        return await ConnectionCheck.run(
            profile: profile, runner: ConnectionCheck.runner(binary: binary))
    }
    /// Seeding a `profiles:` block can run `config list`, so the default writes off the main actor.
    var writePlatform: @Sendable (_ profile: String, _ workspace: String) async throws -> Void = {
        profile, target in
        _ = try await Task.detached {
            try ProfilesConfigWriter.save(.platform, to: profile, workspace: target)
        }.value
    }

    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var choice: AddSheetPlan.Choice = .newWorkspace
    @State private var choiceTouched = false
    @State private var discovery: AddSheetDiscovery?
    @State private var isChecking = false
    @State private var adoptFlow: ExistingCLISetupFlow?
    @State private var adoptingName: String?
    @State private var message: String?
    @State private var errorText: String?
    @State private var showingProtectConnect = false
    @State private var isAddingPlatform = false
    @State private var isConnectingPlatform = false
    @State private var isCreatingProtect = false
    /// A refresh asked for while one runs (an action finishing during the twin probe).
    @State private var recheckPending = false
    @State private var twinProbe: Task<AddSheetDiscovery, Never>?

    private var currentTakesProtect: Bool {
        AddSheetPlan.currentTakesProtect(
            demoMode: workspace.demoMode, current: workspace.profile,
            initialized: workspace.initializedProfiles.map(\.name))
    }

    /// An adoption, a Platform connect or a Protect environment is being set up: the sheet must
    /// not close under it.
    private var isAdopting: Bool {
        adoptFlow?.isRunning == true || isConnectingPlatform || isCreatingProtect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().background(Theme.Colors.hairlineStrong)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if currentTakesProtect { choiceRow }
                    suggestionsSection
                    productsSection
                    existingProfilesSection
                }
                .padding(20)
            }
            Divider().background(Theme.Colors.hairlineStrong)
            footer
        }
        .frame(minWidth: 600, idealWidth: 680, minHeight: 560, idealHeight: 640)
        .background(Theme.Colors.winBG)
        .interactiveDismissDisabled(isAdopting)
        .background {
            Button("", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .task { await recheck() }
        .onDisappear { twinProbe?.cancel() }
        // A banner appears mid-list with no focus change, so VoiceOver would not say it.
        .onChange(of: message) { _, text in announce(text) }
        .onChange(of: errorText) { _, text in announce(text) }
        .sheet(isPresented: $showingProtectConnect, onDismiss: { Task { await recheck() } }) {
            ProductConnectSheetView(profileSlug: workspace.profile)
        }
    }

    // MARK: - Header and footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Add")
                .font(Theme.Fonts.serif(22, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
            Text("Set up a new workspace, add Jamf Protect or a Platform API profile to this one, or use a profile jamf-cli already has.")
                .font(.callout)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(EdgeInsets(top: 24, leading: 24, bottom: 16, trailing: 24))
    }

    private var footer: some View {
        HStack {
            Spacer()
            PNPButton(title: L("Close"), style: .neutral, size: .md, action: close)
                .disabled(isAdopting)
        }
        .padding(16)
    }

    private func announce(_ text: String?) {
        if let text { AccessibilityNotification.Announcement(text).post() }
    }

    private func close() {
        guard !isAdopting else { return }
        dismiss()
    }

    // MARK: - Step 1: what are you adding

    private var choiceRow: some View {
        HStack(alignment: .top, spacing: 12) {
            choiceCard(
                .newWorkspace, icon: "folder.badge.plus", title: L("New workspace"),
                body: L("Jamf Pro, the Platform API or Jamf School, in a workspace of its own."))
            choiceCard(
                .addToCurrent, icon: "plus.rectangle.on.rectangle",
                title: L("Add to \(workspace.profile)"),
                body: (workspace.isSchoolWorkspace ? L("Jamf Protect alerts and analytics beside this workspace's Jamf School data.") : L("Jamf Protect, or a Platform API profile, beside this workspace's Jamf Pro data.")))
        }
    }

    private func choiceCard(
        _ value: AddSheetPlan.Choice, icon: String, title: String, body: String
    ) -> some View {
        let selected = choice == value
        return Button {
            choice = value
            choiceTouched = true
        } label: {
            HStack(alignment: .top, spacing: 12) {
                productIcon(icon, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.Colors.fg)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(body)
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Colors.winBG2, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? Theme.Colors.gold : Theme.Colors.hairlineStrong,
                                  lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The add-to-current card holds a running Platform connect; leaving it must wait.
        .disabled(isAdopting)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func productIcon(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(Theme.Colors.goldBright)
            .frame(width: size, height: size)
            .background(Theme.Colors.gold.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    // MARK: - Products

    @ViewBuilder
    private var productsSection: some View {
        if AddSheetPlan.step(choice: choice, takesProtect: currentTakesProtect) == .addToCurrent {
            protectCard
            platformCard
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 170), spacing: 12, alignment: .top)],
                spacing: 12
            ) {
                ForEach(AddSheetPlan.NewProduct.allCases) { productCard($0) }
            }
        }
    }

    private func productCard(_ product: AddSheetPlan.NewProduct) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            productIcon(product.icon, size: 36)
            Text(product.title).font(.headline).foregroundStyle(Theme.Colors.fg)
            Text(product.summary)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.fg2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            PNPButton(title: L("Connect new"), icon: "arrow.right", size: .sm) {
                startOnboarding(product)
            }
            .disabled(isAdopting)
            .accessibilityLabel("Connect new \(product.title) workspace")
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .background(Theme.Colors.winBG2, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.Colors.hairlineStrong))
    }

    private func startOnboarding(_ product: AddSheetPlan.NewProduct) {
        guard !isAdopting else { return }
        dismiss()
        onStartOnboarding(product)
    }

    private var protectCard: some View {
        Card(padding: 16) {
            HStack(alignment: .top, spacing: 12) {
                productIcon("shield.lefthalf.filled", size: 36)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Jamf Protect").font(.headline).foregroundStyle(Theme.Colors.fg)
                    if let connected = discovery?.currentProtect {
                        Text("\(workspace.profile) already uses the Jamf Protect profile \(connected). Change it from Data Sources.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Connect a Jamf Protect tenant with an API client. Its alerts, computers and plans are collected with this workspace.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                            .fixedSize(horizontal: false, vertical: true)
                        PNPButton(title: L("Connect new"), icon: "arrow.right", size: .sm) {
                            showingProtectConnect = true
                        }
                        .disabled(isAdopting || discovery == nil)
                        .accessibilityLabel("Connect new Jamf Protect profile to \(workspace.profile)")
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// A Platform profile slot (spec 5.1). Connect new registers a profile in it.
    @ViewBuilder
    private var platformCard: some View {
        if discovery?.currentHasJamfPro == true {
            Card(padding: 16) {
                HStack(alignment: .top, spacing: 12) {
                    productIcon("person.badge.key.fill", size: 36)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Platform API").font(.headline).foregroundStyle(Theme.Colors.fg)
                        if let have = discovery?.currentPlatform {
                            Text("\(workspace.profile) already uses the Platform API profile \(have). Change it from Data Sources.")
                                .font(.footnote)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Connect a new Platform API profile here, or add one jamf-cli already has from the list below. It must reach this workspace's Jamf Pro. The Platform reports are collected with this workspace.")
                                .font(.footnote)
                                .foregroundStyle(Theme.Colors.fg2)
                                .fixedSize(horizontal: false, vertical: true)
                            PlatformSlotConnectForm(
                                workspace: workspace.profile,
                                // jamf-cli's whole listing: the app's own list leaves out Protect
                                // and Security Cloud logins and slot profiles.
                                existingProfiles: {
                                    (discovery?.allProfileNames ?? [])
                                        + workspace.profiles.map(\.name)
                                },
                                disabled: workspace.demoMode,
                                isRunning: $isConnectingPlatform,
                                onAdded: { text in
                                    message = text
                                    errorText = nil
                                    workspace.credentialsChanged()
                                    Task { await recheck() }
                                })
                                .id(workspace.profile)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private var suggestionsSection: some View {
        if !workspace.demoMode, let suggestions = discovery?.suggestions, !suggestions.isEmpty {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(suggestions) { suggestion in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(AddSheetPlan.suggestionText(suggestion))
                                .font(.footnote)
                                .foregroundStyle(Theme.Colors.fg2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            PNPButton(title: L("Add"), icon: "plus", size: .sm) {
                                Task {
                                    await addPlatform(suggestion.profile, to: suggestion.workspace)
                                }
                            }
                            .disabled(isAdopting || isChecking || isAddingPlatform)
                            .accessibilityLabel("Add \(suggestion.profile) to \(suggestion.workspace)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Step 2: profiles jamf-cli already has

    private var listing: AddSheetPlan.Listing {
        AddSheetPlan.listing(
            demoMode: workspace.demoMode, isChecking: isChecking, choice: choice,
            takesProtect: currentTakesProtect, discovery: discovery)
    }

    private var existingProfilesSection: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Profiles jamf-cli already has")
                        .font(.headline)
                        .foregroundStyle(Theme.Colors.fg)
                    Spacer()
                    PNPButton(title: L("Re-check"), icon: "arrow.clockwise", size: .sm) {
                        Task { await recheck() }
                    }
                    .disabled(isChecking || isAdopting || workspace.demoMode)
                }
                if let message { banner(message, tone: .info, icon: "checkmark.circle.fill") }
                if let errorText {
                    banner(errorText, tone: .warn, icon: "exclamationmark.triangle.fill")
                }
                existingProfilesBody
            }
        }
    }

    @ViewBuilder
    private var existingProfilesBody: some View {
        switch listing {
        case .demo:
            note(L("Demo mode is on. Profiles jamf-cli already has are listed once a real connection is set up."))
        case .reading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                note(L("Reading jamf-cli's profiles…"))
            }
        case .unreadable:
            note(L("Could not read jamf-cli's profiles. Check that jamf-cli is installed, then Re-check."))
        case .empty(let text):
            note(text)
        case .rows(let rows):
            VStack(alignment: .leading, spacing: 0) {
                if AddSheetPlan.step(choice: choice, takesProtect: currentTakesProtect)
                    == .addToCurrent {
                    rowGroup(L("Jamf Protect"), rows.filter { $0.use == .addToCurrent(.protect) })
                    rowGroup(L("Platform API"), rows.filter { $0.use == .addToCurrent(.platform) })
                } else {
                    rowList(rows)
                }
            }
        }
        if AddSheetPlan.step(choice: choice, takesProtect: currentTakesProtect) == .newWorkspace,
           !workspace.demoMode {
            rowGroup(L("Jamf Protect"), AddSheetPlan.ownEnvironmentRows(discovery))
        }
    }

    @ViewBuilder
    private func rowGroup(_ title: String, _ rows: [AddSheetPlan.UnassignedProfile]) -> some View {
        if !rows.isEmpty {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.Colors.fg)
                .padding(.top, 6)
            rowList(rows)
        }
    }

    private func rowList(_ rows: [AddSheetPlan.UnassignedProfile]) -> some View {
        ForEach(rows) { row in
            profileRow(row)
            if row.id != rows.last?.id {
                Divider().background(Theme.Hairline.standard)
            }
        }
    }

    private func profileRow(_ row: AddSheetPlan.UnassignedProfile) -> some View {
        HStack(alignment: .top, spacing: 10) {
            productIcon(icon(for: row.product), size: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Mono(text: row.name, size: 12, color: Theme.Colors.fg)
                    Pill(text: row.product.displayName, tone: .muted)
                }
                if !row.url.isEmpty {
                    Text(row.url)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                rowDetail(row)
            }
            Spacer(minLength: 8)
            rowAction(row)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func rowDetail(_ row: AddSheetPlan.UnassignedProfile) -> some View {
        if case .unavailable(let reason) = row.use {
            note(reason)
        } else {
            if let twin = discovery?.twinNotes[row.name] { note(twin) }
            if row.name == adoptingName, let flow = adoptFlow {
                if let checkNote = flow.connectionNotes[row.name] { note(checkNote) }
                adoptStatus(flow.statuses[row.name] ?? .pending, flow: flow)
            }
        }
    }

    @ViewBuilder
    private func adoptStatus(
        _ status: ExistingCLISetupFlow.ProfileStatus, flow: ExistingCLISetupFlow
    ) -> some View {
        switch status {
        case .pending: EmptyView()
        case .initializing: note(L("Creating the workspace…"))
        case .collecting: note(L("Collecting · \(flow.progress.summary)"))
        case .done:
            note([L("Workspace set up"), flow.kindSummaries[adoptingName ?? ""]?.summary]
                .compactMap { $0 }.joined(separator: " · "))
        case .failed(let reason):
            Text(reason)
                .font(.caption)
                .foregroundStyle(Theme.Colors.warn)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func rowAction(_ row: AddSheetPlan.UnassignedProfile) -> some View {
        switch row.use {
        case .newWorkspace:
            if row.name == adoptingName && adoptFlow?.isRunning == true {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Setting up \(row.name)")
            } else {
                PNPButton(title: L("Set up workspace"), icon: "folder.badge.plus", size: .sm) {
                    Task { await adopt(row) }
                }
                .disabled(isAdopting || isChecking)
                .accessibilityLabel("Set up workspace for \(row.name)")
            }
        case .addToCurrent(let slot):
            if AddSheetPlan.step(choice: choice, takesProtect: currentTakesProtect)
                == .addToCurrent {
                PNPButton(title: L("Add to \(workspace.profile)"), icon: "plus", size: .sm) {
                    if slot == .platform {
                        Task { await addPlatform(row.name, to: workspace.profile) }
                    } else {
                        Task { await addProtect(row) }
                    }
                }
                .disabled(isAdopting || isChecking || isAddingPlatform)
                .accessibilityLabel("Add \(row.name) to \(workspace.profile)")
            }
            if AddSheetPlan.offersOwnEnvironment(row) {
                PNPButton(
                    title: L("Its own environment (Jamf Protect only)"),
                    icon: "folder.badge.plus", size: .sm
                ) { Task { await createProtectEnvironment(row) } }
                .disabled(isAdopting || isChecking || isAddingPlatform)
                .accessibilityLabel("Make \(row.name) an environment of its own")
            }
        case .unavailable:
            EmptyView()
        }
    }

    private func icon(for product: JamfCLIProduct) -> String {
        switch product {
        case .pro, .unknown: "server.rack"
        case .school: "graduationcap.fill"
        case .protect: "shield.lefthalf.filled"
        case .securityCloud: "cloud.fill"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func banner(_ text: String, tone: InlineBannerTone, icon: String) -> some View {
        InlineBanner(icon: icon, tone: tone, announcement: text) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    /// Reads jamf-cli's profiles again (off the main actor), then sets the opening choice once.
    private func recheck() async {
        guard !workspace.demoMode else { return }
        guard !isChecking else {
            // Run again once this one ends (an action finishing during the twin probe), and drop
            // that probe's now out-of-date rows.
            recheckPending = true
            twinProbe?.cancel()
            return
        }
        isChecking = true
        defer { isChecking = false }
        repeat {
            recheckPending = false
            await checkOnce()
        } while recheckPending
    }

    private func checkOnce() async {
        let current = currentTakesProtect ? workspace.profile : nil
        let found = await Task.detached { AddSheetDiscovery.load(currentWorkspace: current) }.value
        discovery = found
        choice = AddSheetPlan.recheck(
            found: found, takesProtect: currentTakesProtect, choice: choice,
            choiceTouched: choiceTouched, requested: requested, current: current)
        twinProbe?.cancel()
        let probe = Task.detached {
            AddSheetDiscovery.load(currentWorkspace: current, probeTwins: true)
        }
        twinProbe = probe
        let probed = await withTaskCancellationHandler { await probe.value } onCancel: {
            probe.cancel()
        }
        guard !probe.isCancelled, probed.unassigned != nil else { return }
        // A host learned only now can move a Platform profile off the add rows, so the rows and
        // the opening choice follow the probe too.
        discovery = probed
        choice = AddSheetPlan.recheck(
            found: probed, takesProtect: currentTakesProtect, choice: choice,
            choiceTouched: choiceTouched, requested: requested, current: current)
    }

    /// Sets up a workspace for a profile jamf-cli already has: the setup the first launch runs
    /// for existing profiles (workspace, School routing, first collect), for this one profile.
    private func adopt(_ row: AddSheetPlan.UnassignedProfile) async {
        guard !isAdopting else { return }
        message = nil
        errorText = nil
        let flow = ExistingCLISetupFlow(profiles: [AddSheetPlan.adoptionProfile(for: row)])
        adoptFlow = flow
        adoptingName = row.name
        await flow.run(mayCollect: { await workspace.manualCollectMayStart(full: false) })
        guard flow.canContinue else {
            errorText = flow.completionText
            return
        }
        workspace.reloadFromDisk()
        (message, errorText) = AddSheetPlan.adoptionOutcome(
            name: row.name, status: flow.statuses[row.name],
            note: flow.connectionNotes[row.name])
        await recheck()
    }

    /// Names a Platform profile jamf-cli already has in `target`'s `platform` slot, after the
    /// host check: a profile that reaches another Jamf Pro would mix two servers' data.
    private func addPlatform(_ profile: String, to target: String) async {
        guard !workspace.demoMode, !isAddingPlatform else { return }
        message = nil
        errorText = nil
        isAddingPlatform = true
        defer { isAddingPlatform = false }
        let gate = await PlatformSlotGate.evaluate(
            profile: profile, tenantLevel: false,
            check: { await connectionCheck(profile) },
            hostVerdict: { await hostVerdict(target, profile) })
        guard case .proceed(let note) = gate else {
            if case .refused(let text) = gate { errorText = text }
            return
        }
        do {
            try await writePlatform(profile, target)
            message = AddSheetPlan.platformAddedMessage(profile: profile, workspace: target) + note
            workspace.credentialsChanged()
        } catch {
            errorText = L("Could not add \(profile): \(error.localizedDescription)")
        }
        await recheck()
    }

    /// Makes a Protect login a workspace of its own, then refreshes the profiles and tabs.
    private func createProtectEnvironment(_ row: AddSheetPlan.UnassignedProfile) async {
        guard !workspace.demoMode, !isCreatingProtect else { return }
        isCreatingProtect = true
        defer { isCreatingProtect = false }
        message = nil
        errorText = nil
        do {
            let login = row.name
            try await Task.detached {
                try OnboardingFlow.createProtectOnlyEnvironment(login: login)
            }.value
            message = L("\(row.name) is set up as a Jamf Protect environment. Switch to it from the workspace menu.")
            workspace.credentialsChanged()
        } catch {
            errorText = L("Could not add \(row.name): \(error.localizedDescription)")
        }
        await recheck()
    }

    /// Names a Protect profile jamf-cli already has in this workspace's config.yaml.
    private func addProtect(_ row: AddSheetPlan.UnassignedProfile) async {
        guard currentTakesProtect else { return }
        message = nil
        errorText = nil
        let target = workspace.profile, login = row.name
        do {
            let report = try await Task.detached {
                try OnboardingFlow.writeProtectConfig(
                    profileSlug: target, protectProfileName: login)
            }.value
            message = ([L("Jamf Protect profile \(row.name) added to \(workspace.profile). The next collect reads its data.")] + report.notes).joined(separator: " ")
        } catch {
            errorText = L("Could not add \(row.name): \(error.localizedDescription)")
        }
        await recheck()
    }
}
