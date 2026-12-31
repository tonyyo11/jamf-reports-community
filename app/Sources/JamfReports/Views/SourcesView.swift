import AppKit
import SwiftUI
import TipKit

struct SourcesView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var families: [SnapshotFamily] = []
    @State private var familyReloads = 0
    @State private var resolutionError: String?
    @State private var showElevateScopeConfirm = false
    @State private var pendingScopeProfile: String?
    @State private var scopeRefreshTrigger = 0
    @State private var capabilitySnapshot: CLICapabilitySnapshot?
    @State private var capabilityService: CapabilityService?
    @State private var doctorOutcome: CLIDoctorService.Outcome?
    @State private var doctorRunning = false
    @State private var cliBridge = CLIBridge()
    @State private var showingProtectConnect = false
    @State private var environment = EnvironmentProfiles.none
    @State private var cliProfileNames: [String]?
    @State private var showingEAWalkthrough = false
    @State private var showingReauth = false
    @State private var sourcesPlan: CollectSourcesPlan?
    /// Five triggers reload the plan; the one that started last paints.
    @State private var planReads = ReadSequence()
    /// config.yaml is there and does not decode, so there is no plan to show.
    @State private var configUnreadable = false
    /// Newest snapshot per kind, read off the main actor when the plan is built.
    @State private var cachedAt: [String: Date] = [:]
    @State private var expandedProducts: Set<CollectSourcesPlan.Product> = []
    /// A School workspace's own profile from `config list`, for the Platform API row.
    @State private var schoolResolved: ProfileAuthMethod.Resolved?
    @State private var schoolPlatformCheck: SchoolPlatformCheck.Verdict?
    @State private var reauthOpensPlatform = false
    @State private var environmentCard: EnvironmentCardState?
    @State private var unassigned: [AddSheetPlan.UnassignedProfile] = []
    /// The source whose switch was turned off, waiting for the confirmation.
    @State private var pendingTurnOff: CollectSourcesPlan.Source?
    /// Bumped when the source changes, so Source timing starts clean for the new workspace.
    @State private var timingReset = 0

    private var isSchoolWorkspace: Bool {
        sourcesPlan?.sources.first?.product == .school
    }

    /// The plan's commands that run, and of those the ones with a snapshot.
    private var runningSources: [CollectSourcesPlan.Source] {
        sourcesPlan?.sources.filter { $0.skipReason == nil } ?? []
    }

    private var cachedSourceCount: Int {
        runningSources.filter { cachedAt[$0.kind] != nil }.count
    }

    var body: some View {
        PageScaffold(spacing: 14) {
            header

            if let error = resolutionError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Colors.danger)
                        .accessibilityLabel(L("Error"))
                    Text(error)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.danger)
                    Spacer()
                }
                .padding(12)
                .background(Theme.Colors.danger.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .announces(error)
            }

            if let card = workspace.demoMode
                ? DemoData.environmentCard(for: workspace.profile) : environmentCard {
                EnvironmentCard(
                    state: card, onAddProtect: { showingProtectConnect = true },
                    onChanged: { reloadEnvironment(); reloadSourcesPlan() })
                    .id(card.workspace)
            }
            if !workspace.demoMode, !unassigned.isEmpty {
                UnassignedProfilesCard(
                    rows: unassigned, workspace: workspace.profile,
                    acceptsSecurityCloud: environmentCard?.acceptsSecurityCloud == true,
                    demo: workspace.demoMode,
                    onChanged: { reloadEnvironment(); reloadSourcesPlan(); reloadUnassigned() })
            }
            // Stacked, so the command card keeps the full width its monospace lines need.
            VStack(alignment: .leading, spacing: 14) {
                cliCard
                // Jamf School has no Extension Attributes to adopt.
                if workspace.environmentProducts.has(.jamfPro) { eaCard }
            }
            doctorCard
            SourceTimingCard(plan: sourcesPlan).id(timingReset)
            if isSchoolWorkspace { schoolPlatformCard }
            // A new identity per workspace, so one workspace's error or sheet does not stay.
            ConnectionCard().id(workspace.profile)
            // The matrix lists `pro` commands, which a School workspace never runs.
            if workspace.environmentProducts.has(.jamfPro) { capabilityCard }
            familiesCard
            additionalProductsCard
        }
        .sheet(isPresented: $showingProtectConnect, onDismiss: reloadEnvironment) {
            ProductConnectSheetView(profileSlug: workspace.profile)
        }
        .sheet(isPresented: $showingEAWalkthrough) {
            CSVEAWalkthroughSheet(profile: workspace.profile).id(workspace.profile)
        }
        .sheet(isPresented: $showingReauth) {
            ReauthenticateSheet(
                profileSlug: workspace.profile,
                prefillURL: activeProfileServerURL,
                prefillAuthMethod: activeProfileAuthMethod,
                isSchool: isSchoolWorkspace,
                schoolPlatform: isSchoolWorkspace ? schoolPlatformRow : nil,
                opensSchoolPlatform: reauthOpensPlatform,
                onSchoolPlatformCheck: { schoolPlatformCheck = $0 },
                onSaved: {
                    workspace.credentialsChanged()
                    runDoctor()
                    reloadSourcesPlan()
                }
            )
        }
        .task(id: "\(workspace.demoMode)|\(workspace.profile)|\(familyReloads)") { await loadFamilies() }
        .onAppear {
            reload()
            reloadCapabilities()
        }
        .onChange(of: workspace.profile) { _, _ in sourceChanged() }
        // The same profile name can be the demo workspace or a real one.
        .onChange(of: workspace.demoMode) { _, _ in sourceChanged() }
        // A data folder mended while the screen is open is read again here.
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reload()
        }
        .confirmationDialog(
            "Elevate \"\(pendingScopeProfile ?? "")\" to Full Admin?",
            isPresented: $showElevateScopeConfirm,
            titleVisibility: .visible
        ) {
            Button("Elevate to Full Admin", role: .destructive) {
                if let target = pendingScopeProfile {
                    ProfileService.setScope(.fullAdmin, for: target)
                    scopeRefreshTrigger &+= 1
                }
                pendingScopeProfile = nil
            }
            Button("Cancel", role: .cancel) {
                pendingScopeProfile = nil
            }
        } message: {
            Text(Self.scopeExplanation(.fullAdmin))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Kicker(text: L("Inputs to the workbook"), tone: .gold, isHeading: false)
            Text("Data Sources")
                .font(Theme.Fonts.serifTitle())
                .foregroundStyle(Theme.Text.primary)
                .accessibilityAddTraits(.isHeader)
            Text("Live API · cached snapshots · historical archives")
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    private var cliCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.fill").foregroundStyle(Theme.Colors.gold)
                        .font(.system(size: 16))
                        .accessibilityHidden(true)
                    SectionHeader(title: L("jamf-cli · live"))
                    Spacer()
                    Pill(
                        text: cachedSourceCount == 0
                            ? L("No cache")
                            : L("\(cachedSourceCount) cached"),
                        tone: cachedSourceCount == 0 ? .muted : .teal
                    )
                }
                // One line when it fits; otherwise the cache path takes its own line
                // rather than wrapping every word into a narrow column.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        cliProfileLine(label: "jamf-cli profile")
                        Text("·")
                        cliCacheLine
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        // The card title already says jamf-cli; drop it before the
                        // profile name has to truncate.
                        ViewThatFits(in: .horizontal) {
                            cliProfileLine(label: "jamf-cli profile")
                            cliProfileLine(label: "profile")
                        }
                        cliCacheLine
                    }
                }
                .font(Theme.Fonts.mono(11.5))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                scopeCaption

                sourcesList
            }
        }
        .frame(maxWidth: .infinity)
        .alert(
            pendingTurnOff.map { L("Turn off \($0.kind)?") } ?? "",
            isPresented: Binding(
                get: { pendingTurnOff != nil }, set: { if !$0 { pendingTurnOff = nil } }),
            presenting: pendingTurnOff
        ) { source in
            Button(L("Turn Off"), role: .destructive) { setCollecting(source.kind, false) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { source in
            Text(Self.quietSentence(for: source.kind))
        }
    }

    /// What a full collect runs for this workspace, a group per product, from the same lists
    /// the collects run (`CollectSourcesPlan`).
    @ViewBuilder
    private var sourcesList: some View {
        if let plan = sourcesPlan {
            Text("What a full collect runs for this workspace.")
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
            if plan.changedOnAnotherMac { changedOnAnotherMacLine }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(CollectSourcesPlan.Product.allCases, id: \.self) { product in
                    let sources = plan.sources(for: product)
                    if !sources.isEmpty { sourceGroup(product, sources) }
                }
            }
        } else if configUnreadable {
            Text(CollectSourcesPlanAssembly.unreadableConfigText)
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        } else {
            Text("Reading what this workspace collects…")
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    private func sourceGroup(
        _ product: CollectSourcesPlan.Product, _ sources: [CollectSourcesPlan.Source]
    ) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expandedProducts.contains(product) },
            set: { open in
                if open { expandedProducts.insert(product) } else { expandedProducts.remove(product) }
            }
        )) {
            VStack(spacing: 0) {
                if product == .platformAPI, isSchoolWorkspace {
                    Text("Experimental: Jamf School blueprints through the Platform API")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }
                ForEach(sources) { source in
                    sourceRow(source)
                    if source.id != sources.last?.id {
                        Divider().background(Theme.Hairline.standard)
                    }
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(LShown(product.rawValue))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.Text.primary)
                Spacer()
                Text(Self.groupSummary(sources, cachedAt: cachedAt))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private func sourceRow(_ source: CollectSourcesPlan.Source) -> some View {
        let state = sourcesPlan?.switchState(for: source)
            ?? .init(control: .hidden, changedOnAnotherMac: false)
        // The label wraps at its full height: truncated, it still reserved the wrapped
        // height below the cards row.
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Mono(text: source.command,
                     color: source.skipReason == nil ? Theme.Text.secondary
                        : Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                if let note = ServerHealth.optInLabel(source.kind) {
                    Text(note).font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Self.rowStatus(source, state: state.control, cachedAt: cachedAt[source.kind]))
                .font(.caption)
                .foregroundStyle(state.changedOnAnotherMac
                    ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 220, alignment: .trailing)
            sourceSwitch(source, state: state.control)
        }
        .padding(.vertical, 6)
    }

    /// One line for the whole card while the list waits for a Confirm: a peer's edit, a pin or
    /// a config.yaml this Mac cannot read.
    private var changedOnAnotherMacLine: some View {
        HStack(spacing: 8) {
            Text("Not confirmed on this Mac; review it in Config Doctor")
                .font(.caption)
                .foregroundStyle(Theme.Colors.warn)
            Button(L("Review")) {
                AutomationHealthModel.shared.openConfigDoctorRequested = true
                NotificationCenter.default.post(
                    name: .navigateToTab, object: nil, userInfo: ["tab": Tab.audit.rawValue])
            }
            .buttonStyle(.link)
            .font(.caption)
        }
    }

    /// The trailing switch; none for a source skipped for another reason.
    @ViewBuilder
    private func sourceSwitch(
        _ source: CollectSourcesPlan.Source, state: CollectSourcesPlan.SourceSwitch
    ) -> some View {
        if case .optIn(let on) = state {
            Toggle("", isOn: Binding(
                get: { on },
                set: { newValue in setOptedIn(source.kind, newValue) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel(L("Collect \(source.kind)"))
                .disabled(workspace.demoMode)
                .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
        } else if state == .on || state == .off || state == .locked {
            let held = sourcesPlan?.holdsSkipSwitches == true
            Toggle("", isOn: Binding(
                get: { state != .off },
                set: { on in
                    guard !workspace.demoMode else { return }
                    if on { setCollecting(source.kind, true) } else { pendingTurnOff = source }
                }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel(L("Collect \(source.kind)"))
                .disabled(state == .locked || workspace.demoMode || held)
                .help(switchHelp(state: state, held: held))
        }
    }

    private func switchHelp(state: CollectSourcesPlan.SourceSwitch, held: Bool) -> String {
        if workspace.demoMode { return DemoData.liveOnlyHelp }
        if state == .locked {
            return L("This source cannot be turned off: the daily summary and most screens are built from it.")
        }
        return held ? L("Not confirmed on this Mac; review it in Config Doctor") : ""
    }

    /// Writes the switch, then reloads the card and the health strip.
    private func setCollecting(_ kind: String, _ on: Bool) {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
        Task {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try CollectSkipConfigWriter.setCollecting(kind, on, profile: profile)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure { workspace.toast = Toast(message: failure, style: .danger) }
            reloadSourcesPlan()
            await workspace.refreshDataFreshness()
        }
    }

    /// Writes an opt-in switch. A removal is always written; an addition waits for no one.
    private func setOptedIn(_ kind: String, _ on: Bool) {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
        Task {
            let failure = await Task.detached(priority: .userInitiated) { () -> String? in
                do {
                    try CollectSkipConfigWriter.setOptedIn(on, kind: kind, profile: profile)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure { workspace.toast = Toast(message: failure, style: .danger) }
            reloadSourcesPlan()
            await workspace.refreshDataFreshness()
        }
    }

    /// The row's trailing text: the switch's state in words, else `sourceStatus`.
    nonisolated static func rowStatus(
        _ source: CollectSourcesPlan.Source, state: CollectSourcesPlan.SourceSwitch,
        cachedAt: Date?
    ) -> String {
        switch state {
        case .off: L("Turned off in this workspace")
        case .optIn(on: false): L("Off until turned on")
        case .followsPatchStatus: L("Turned off with patch-status")
        case .followsEnrollmentInstances: L("Turned off with device-enrollment-instances")
        case .noDevices(.mac): L("No computers in Jamf Pro")
        case .noDevices(.mobile): L("No mobile devices in Jamf Pro")
        default: sourceStatus(source, cachedAt: cachedAt)
        }
    }

    /// What turning `kind` off does, one sentence per source family: it stops updating, the
    /// screens keep its last data with its date, and the daily summary stops using it.
    nonisolated static func quietSentence(for kind: String) -> String {
        // Not patch-status data: it feeds no Security Score part.
        if kind == "patch-policies" {
            return L("Patch policy results stop updating. Screens and report tabs keep showing what was last collected, with its date; the daily summary stops using it.")
        }
        if kind.hasPrefix("patch-") {
            return L("Patch data stops updating. Patch screens and report tabs keep showing what was last collected, with its date; the daily summary and the patch part of the Security Score stop using it.")
        }
        if kind.hasPrefix("update-") {
            return L("OS update data stops updating. The OS Updates screen and report tabs keep showing what was last collected, with its date; the daily summary stops using it.")
        }
        if kind.hasPrefix("protect-") {
            return L("This Jamf Protect data stops updating. The Jamf Protect screen and report tabs keep showing what was last collected, with its date; the daily summary stops using it.")
        }
        if kind == ReportEngine.sofaKind {
            return L("The SOFA feed stops updating. OS currency keeps showing what was last collected, with its date; the daily summary and the macOS and XProtect current parts of the Security Score stop using it.")
        }
        if kind == "ea-results" || kind == "computer-extension-attributes" {
            return L("Extension attribute data stops updating. Screens and report tabs keep showing what was last collected, with its date; the daily summary and security agent coverage stop using it.")
        }
        return L("This source stops updating. Screens keep showing what was last collected, with its date, and the daily summary stops using it.")
    }

    /// "12 run · 10 cached · 4 skipped", each part only when it is not zero.
    nonisolated static func groupSummary(
        _ sources: [CollectSourcesPlan.Source], cachedAt: [String: Date]
    ) -> String {
        let running = sources.filter { $0.skipReason == nil }
        let cached = running.filter { cachedAt[$0.kind] != nil }.count
        let skipped = sources.count - running.count
        var parts = [running.count == 1 ? L("\(running.count) run") : L("\(running.count) runs")]
        if cached > 0 { parts.append(L("\(cached) cached")) }
        if skipped > 0 { parts.append(L("\(skipped) skipped")) }
        return parts.joined(separator: " · ")
    }

    nonisolated static func sourceStatus(
        _ source: CollectSourcesPlan.Source, cachedAt: Date?
    ) -> String {
        if let reason = source.skipReason { return L("skipped: \(reason)") }
        guard let cachedAt else { return L("not cached") }
        return L("cached \(FileDisplay.date(cachedAt))")
    }

    private func cliProfileLine(label: String) -> some View {
        HStack(spacing: 4) {
            Text(label).fixedSize()
            Text(workspace.profile)
                .foregroundStyle(Theme.Colors.goldBright)
                .lineLimit(1)
                .truncationMode(.middle)
            scopeChip(for: workspace.profile)
                .disabled(workspace.demoMode)
        }
    }

    /// Says what the Limited / Full Admin chip beside the profile name means, so the badge
    /// does not stand unexplained.
    @ViewBuilder
    private var scopeCaption: some View {
        let _ = scopeRefreshTrigger
        let scope: APIScope = workspace.demoMode
            ? .limited : ProfileService.scope(for: workspace.profile)
        Text(Self.scopeExplanation(scope))
            .font(.footnote)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// `ProfileService.scope(for:)` is read only by this screen: nothing in the app checks it
    /// before running an operation, and it never reaches jamf-cli, so it cannot widen or
    /// narrow the API client's rights. The text says so rather than promising a gate.
    static func scopeExplanation(_ scope: APIScope) -> String {
        L("\(scope.displayName) is a label kept on this Mac for this profile. It does not change what the jamf-cli credentials can do, and nothing in the app is gated on it yet.")
    }

    private var cliCacheLine: some View {
        HStack(spacing: 4) {
            Text("cache").fixedSize()
            Text(cliCacheDisplayPath)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(cliCacheDisplayPath)
        }
    }

    private var eaCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "tablecells.badge.ellipsis")
                        .foregroundStyle(Theme.Colors.tealBright)
                        .font(.system(size: 16))
                    SectionHeader(title: L("Extension Attributes"))
                }
                Text("Pick the Extension Attributes and security agents collected from Jamf Pro to track in config.yaml. A CSV export can be imported once instead.")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                PNPButton(title: L("Adopt EAs"), icon: "tablecells.badge.ellipsis", size: .sm) {
                    guard !workspace.demoMode else { return }
                    showingEAWalkthrough = true
                }
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? DemoData.liveOnlyHelp
                      : L("Pick collected Extension Attributes (or import a CSV once) to track in config.yaml."))
                TipView(SourcesTips.eaTracking)
                    .frame(maxWidth: 460, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Capability matrix

    /// Connection health card. On-demand `jamf-cli doctor` health probe: profile
    /// resolution, credential state, and a live HEAD reachability check of the
    /// configured server. Runs only when the user clicks — it makes a network
    /// call, unlike the local `pro --help` capability probe.
    private var doctorCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "stethoscope")
                        .foregroundStyle(Theme.Colors.tealBright)
                        .font(.system(size: 16))
                    SectionHeader(title: L("jamf-cli · connection health"))
                    Spacer()
                    if doctorRunning {
                        Pill(text: L("probing…"), tone: .muted)
                    } else if case .report(let r) = doctorOutcome {
                        let v = Self.healthPill(r.health)
                        Pill(text: v.label, tone: v.tone, icon: v.icon)
                    }
                    // Demo mode: the sheet would register a real jamf-cli profile
                    // under the demo's name, and the check runs `jamf-cli doctor`.
                    Button("Update credentials\u{2026}") {
                        guard !workspace.demoMode else { return }
                        reauthOpensPlatform = false
                        showingReauth = true
                    }
                    .disabled(workspace.demoMode)
                    .help(workspace.demoMode
                          ? DemoData.liveOnlyHelp
                          : L("Re-register this profile's jamf-cli credentials (URL, client ID, and secret) without leaving the app."))
                    Button(doctorOutcome == nil ? "Check connection" : "Re-check") {
                        runDoctor()
                    }
                    .disabled(doctorRunning || workspace.demoMode)
                    .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
                }
                TipView(SourcesTips.connectionHealth)
                    .frame(maxWidth: 460, alignment: .leading)

                doctorBody
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var doctorBody: some View {
        switch doctorOutcome {
        case .none:
            Text("Run a live diagnosis of the active profile's credentials and server reachability — useful when a collect returns 401 or no data.")
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .padding(.vertical, 6)
        case .notInstalled:
            doctorMessageRow(Self.notInstalledNote, tone: .warn)
        case .failed(let reason):
            doctorMessageRow(reason, tone: .danger)
        case .report(let report):
            doctorReportRows(report)
        }
    }

    @ViewBuilder
    private func doctorMessageRow(_ text: String, tone: Pill.Tone) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone == .danger
                ? "exclamationmark.triangle.fill" : "exclamationmark.circle")
                .foregroundStyle(tone == .danger ? Theme.Colors.danger : Theme.Colors.gold)
            Text(text).font(.caption).foregroundStyle(Theme.Text.secondary)
            Spacer()
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func doctorReportRows(_ report: CLIDoctorReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            doctorRow(L("Profile"), report.profile?.name ?? "—")
            doctorRow(L("Server"), report.profile?.effectiveUrl ?? report.profile?.url ?? "—")
            doctorRow(L("Auth method"), JamfCLIAuthMethod.displayName(raw: report.profile?.authMethod))
            doctorRow(L("Credentials"), Self.credentialSummary(report))
            doctorRow(L("Connectivity"), report.health == .notChecked
                ? Self.noConnectionCheckNote : Self.connectivitySummary(report.connectivity))

            if report.health == .environmentReference {
                doctorMessageRow(Self.environmentReferenceNote, tone: .warn)
            }
            if Self.healthNeedsCredentials(report.health) {
                HStack(spacing: 8) {
                    Image(systemName: "key.slash")
                        .foregroundStyle(Theme.Colors.gold)
                    Text("This profile's credentials need attention.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.secondary)
                    Spacer()
                    PNPButton(title: L("Update credentials\u{2026}"), icon: "key.horizontal", size: .sm) {
                        reauthOpensPlatform = false
                        showingReauth = true
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    static var environmentReferenceNote: String {
        L("Credential is an environment-variable reference; the app starts jamf-cli with a cleaned environment, so it cannot sign in from here. Use a keychain or file reference (jamf-cli config add-profile).")
    }

    /// Health verdicts where re-registering credentials is the likely remedy.
    static func healthNeedsCredentials(_ health: CLIDoctorReport.Health) -> Bool {
        switch health {
        case .credentialsUnresolved, .unauthorized, .noProfile, .environmentReference:
            return true
        case .healthy, .unreachable, .notChecked:
            return false
        }
    }

    /// The active profile's recorded server URL, for prefilling the reauth sheet.
    private var activeProfileServerURL: String {
        workspace.profiles.first(where: { $0.name == workspace.profile })?.url ?? ""
    }

    /// The active profile's recorded auth method, for selecting the reauth form.
    private var activeProfileAuthMethod: String {
        workspace.activeCLIProfile?.auth?.rawValue ?? ""
    }

    @ViewBuilder
    private func doctorRow(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                Spacer()
                Mono(text: value, color: Theme.Text.secondary)
            }
            .padding(.vertical, 6)
            Divider().background(Theme.Hairline.standard)
        }
    }

    /// Maps the health verdict to a UI label/tone/icon. Static + pure so it can
    /// be reasoned about independently of the view.
    static func healthPill(
        _ health: CLIDoctorReport.Health
    ) -> (label: String, tone: Pill.Tone, icon: String) {
        switch health {
        case .healthy:
            return (L("Healthy"), .teal, "checkmark.circle.fill")
        case .credentialsUnresolved:
            return (L("Credentials unresolved"), .warn, "key.slash")
        case .unauthorized:
            return (L("Unauthorized"), .danger, "lock.trianglebadge.exclamationmark")
        case .notChecked:
            return (L("Not checked"), .muted, "questionmark.circle")
        case .unreachable:
            return (L("Unreachable"), .danger, "wifi.slash")
        case .noProfile:
            return (L("No profile"), .danger, "questionmark.circle")
        case .environmentReference:
            return (L("Environment credential"), .warn, "key.slash")
        }
    }

    static func credentialSummary(_ report: CLIDoctorReport) -> String {
        let creds = report.profile?.credentials ?? []
        guard !creds.isEmpty else { return L("none resolved") }
        let resolved = creds.filter { $0.resolved == true }.count
        return L("\(resolved)/\(creds.count) resolved")
    }

    static var noConnectionCheckNote: String {
        L("jamf-cli has no connection check for this login")
    }

    static func connectivitySummary(_ c: CLIDoctorReport.Connectivity?) -> String {
        guard let c, let code = c.statusCode, code > 0 else { return L("no response") }
        if let ms = c.latencyMs { return L("HTTP \(code) · \(ms)ms") }
        return L("HTTP \(code)")
    }

    static func doctorAnnouncement(_ outcome: CLIDoctorService.Outcome) -> String {
        switch outcome {
        case .notInstalled: notInstalledNote
        case .failed(let reason): reason
        case .report(let report): healthPill(report.health).label
        }
    }

    private static var notInstalledNote: String {
        L("jamf-cli is not installed — install it via Homebrew or from the jamf-cli GitHub releases page, then click Re-check above.")
    }

    private func runDoctor() {
        guard !workspace.demoMode else { return }
        doctorRunning = true
        let profile = workspace.profile
        let service = CLIDoctorService(executor: DefaultCLIExecutor(bridge: cliBridge))
        Task {
            let outcome = await service.run(profile: profile)
            // Ignore a result that arrived after the user switched profiles.
            guard profile == workspace.profile else { return }
            doctorOutcome = outcome
            doctorRunning = false
            AccessibilityNotification.Announcement(Self.doctorAnnouncement(outcome)).post()
        }
    }

    private var capabilityCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "checklist").foregroundStyle(Theme.Colors.tealBright)
                        .font(.system(size: 16))
                    SectionHeader(title: L("jamf-cli · command matrix"))
                    Spacer()
                    if workspace.demoMode {
                        Pill(text: "demo", tone: .muted)
                    } else if capabilitySnapshot == nil {
                        Pill(text: L("probing…"), tone: .muted)
                    } else if let ver = capabilitySnapshot?.version {
                        Pill(text: "v\(ver)", tone: .muted)
                    } else if capabilitySnapshot?.availability.isEmpty == true {
                        Pill(text: L("not installed"), tone: .warn)
                    } else {
                        Pill(text: L("version unknown"), tone: .muted)
                    }
                }

                if let snap = capabilitySnapshot {
                    VStack(spacing: 0) {
                        let commands = CapabilityService.trackedCommands
                        ForEach(Array(commands.enumerated()), id: \.offset) { idx, cmd in
                            let status = snap.availability[cmd] ?? .blocked
                            HStack {
                                Mono(text: "pro \(cmd)", color: Theme.Text.secondary)
                                Spacer()
                                Pill(
                                    text: status == .available ? "available" : "blocked",
                                    tone: status == .available ? .teal : .warn
                                )
                            }
                            .padding(.vertical, 6)
                            if idx < commands.count - 1 {
                                Divider().background(Theme.Hairline.standard)
                            }
                        }
                    }
                } else {
                    Text("Checking installed commands…")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .padding(.vertical, 10)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var familiesCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive").foregroundStyle(Theme.Text.tertiary(contrast))
                        .font(.system(size: 16))
                        .accessibilityHidden(true)
                    SectionHeader(title: L("Snapshot Archive Families"))
                    Spacer()
                    PNPButton(title: L("Open in Finder"), icon: "folder", size: .sm) {
                        guard !workspace.demoMode else { return }
                        let url = (try? WorkspacePaths.historicalDir(for: workspace.profile))
                                    ?? (ProfileService.workspaceURL(for: workspace.profile)
                                        ?? WorkspaceRootStore.defaultRoot)
                                        .appendingPathComponent("snapshots", isDirectory: true)
                        SystemActions.openFolder(url)
                    }
                    .disabled(workspace.demoMode)
                    .help(workspace.demoMode
                          ? DemoData.liveOnlyHelp
                          : L("Open the snapshots directory where dated archives live."))
                }
                if families.isEmpty {
                    emptyFamiliesState
                } else {
                    Table(families) {
                        TableColumn("Family") { f in
                            Text(f.name)
                                .font(Theme.Fonts.mono(12, weight: .semibold))
                                .foregroundStyle(Theme.Colors.goldBright)
                                .lineLimit(1)
                        }
                        .width(min: 90, ideal: 150, max: 220)
                        TableColumn("Globs") { f in
                            Mono(text: f.glob).lineLimit(1).truncationMode(.middle).help(f.glob)
                        }
                        .width(min: 80, ideal: 170, max: 260)
                        TableColumn("Snapshots") { f in Mono(text: "\(f.snapshotCount)") }
                            .width(min: 64, ideal: 80, max: 96)
                        TableColumn("Latest") { f in
                            // The day fits the column; the time is in the tooltip.
                            Mono(text: f.latestDate.map { FileDisplay.day($0) } ?? "—")
                                .help(f.latestDate.map(FileDisplay.date) ?? "")
                        }
                        .width(min: 84, ideal: 110, max: 140)
                        TableColumn("Storage") { f in Mono(text: FileDisplay.size(f.totalBytes)) }
                            .width(min: 56, ideal: 76, max: 96)
                        // The one flexible column, so the row's width is always filled and
                        // never overruns into a horizontal scroll bar.
                        TableColumn("Used By") { f in
                            Text(f.usedBy.isEmpty ? "—" : LShown(f.usedBy))
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(LShown(f.usedBy))
                        }
                        .width(min: 80)
                    }
                    .pageTableHeight(rows: families.count, columns: [150, 170, 80, 110, 76, 80])
                    .scrollContentBackground(.hidden)
                    Text(isSchoolWorkspace
                        ? "Families appear as snapshot types are archived: summaries (daily trend data: a day's first collect writes it, and each later collect that fetches new data rebuilds it) plus dated Jamf School device, group, and user archives."
                        : "Families appear as snapshot types are archived: summaries (daily trend data: a day's first collect writes it, and each later collect that fetches new data rebuilds it) plus dated computers, mobile, compliance, and patching archives. A jamf-cli-only workspace typically shows only summaries.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var emptyFamiliesState: some View {
        EmptyStateView(
            systemImage: "archivebox",
            title: L("No snapshot families yet"),
            message: L("Families appear after collection runs: summaries (written by a collect that fetches data), plus dated computers, mobile, compliance, and patching archives.")
        )
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding(.vertical, 8)
    }

    /// The profile or demo mode changed: nothing of the previous source stays on screen.
    private func sourceChanged() {
        pendingTurnOff = nil
        schoolResolved = nil
        environmentCard = nil
        unassigned = []
        sourcesPlan = nil
        configUnreadable = false
        families = []
        cachedAt = [:]
        schoolPlatformCheck = nil
        doctorOutcome = nil
        doctorRunning = false
        timingReset &+= 1
        reload()
        reloadCapabilities()
    }

    private func reload() {
        guard !workspace.demoMode else {
            // The demo workspace, never this Mac's: no folder is read.
            families = DemoData.snapshotFamilies(for: workspace.profile)
            environment = DemoData.environmentProfiles(for: workspace.profile)
            sourcesPlan = DemoData.sourcesPlan(for: workspace.profile)
            schoolResolved = environment.jamfSchool.map {
                DemoData.resolvedProfile($0, workspace: workspace.profile)
            }
            cachedAt = Dictionary(uniqueKeysWithValues: (sourcesPlan?.sources ?? []).compactMap {
                source in DemoData.cacheDate(for: [source.kind], profile: workspace.profile)
                    .map { (source.kind, $0) }
            })
            resolutionError = nil
            return
        }
        reloadEnvironment()
        reloadSourcesPlan()
        reloadUnassigned()
        familyReloads += 1

        resolutionError = Self.resolutionErrorText(for: workspace.profile)
    }

    /// Reads the snapshot families off the main thread; the task is cancelled when the
    /// profile, demo mode or `familyReloads` changes, so reads never land out of order.
    private func loadFamilies() async {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { profile == workspace.profile && !workspace.demoMode },
            read: { SnapshotArchiveService().families(profile: profile) }
        ) else { return }
        families = loaded
    }

    private func reloadEnvironment() {
        environment = workspace.demoMode
            ? .none : EnvironmentProfiles.read(workspace: workspace.profile)
        workspace.refreshEnvironmentProducts()
        guard let named = environment.protect else {
            cliProfileNames = nil
            return
        }
        // `workspace.profiles` leaves out a profile that only serves as Protect's login, so
        // jamf-cli's own list is the answer. Read off the main actor: it runs `config list`.
        let profile = workspace.profile
        Task {
            let names = await Task.detached {
                ProfileService.discoverJamfCLIProfiles(scheduleCounts: [:]).map(\.name)
            }.value
            guard profile == workspace.profile,
                  environment.protect == named else { return }
            cliProfileNames = names
        }
    }

    /// Builds the plan and reads each kind's newest snapshot off the main actor: resolving the
    /// auth method runs `jamf-cli config list` (cached per profile), and the snapshot folders
    /// may sit on a synced share.
    private func reloadSourcesPlan() {
        let profile = workspace.profile
        let version = workspace.jamfCLIVersion
        let skipExpensive = AppSupport.defaults.bool(forKey: "skipExpensiveCollections")
        let ticket = planReads.begin()
        Task {
            let read = await Task.detached(priority: .userInitiated) {
                Self.readPlan(profile: profile, version: version, skipExpensive: skipExpensive)
            }.value
            guard planReads.isLatest(ticket), profile == workspace.profile,
                  !workspace.demoMode else { return }
            sourcesPlan = read.plan
            cachedAt = read.dates
            schoolResolved = read.school
            environmentCard = read.card
            configUnreadable = read.unreadable
        }
    }

    /// What `reloadSourcesPlan` reads off the main actor. `unreadable` is a config.yaml that is
    /// there and does not decode: it cannot say which products the workspace has, and read as
    /// no config it would list a Jamf Pro plan, so no plan is built from it.
    struct PlanRead: Sendable {
        var plan: CollectSourcesPlan?
        var dates: [String: Date] = [:]
        var school: ProfileAuthMethod.Resolved?
        var card: EnvironmentCardState?
        var unreadable = false
    }

    nonisolated static func readPlan(
        profile: String, version: String?, skipExpensive: Bool
    ) -> PlanRead {
        let (config, unreadable) = ConfigLoader.read(profile: profile)
        if unreadable { return PlanRead(unreadable: true) }
        let assembled = CollectSourcesPlanAssembly.build(
            profile: profile, config: config, installedVersion: version,
            skipExpensive: skipExpensive,
            authResolver: { ProfileAuthMethod.resolve(profile: $0) },
            advisoryCauses: { StateFileStore.advisoryCauses(profile: $0) },
            fleetState: {
                FleetState.load(dataDir: try? WorkspacePaths.dataDir(for: profile))
            })
        let plan = assembled.plan
        let environment = assembled.environment
        let school = assembled.product == .jamfSchool ? assembled.workspaceAuth : nil
        // The derived Platform slot can equal the MDM profile: resolve each name once.
        var resolved: [String: ProfileAuthMethod.Resolved?] = [:]
        let card = EnvironmentCardState.build(
            workspace: profile, environment: environment,
            resolve: { name in
                if let known = resolved[name] { return known }
                let value = ProfileAuthMethod.resolve(profile: name)
                resolved[name] = value
                return value
            },
            newest: { Self.newestSnapshot(of: $0, profile: profile) },
            drifted: SharedConfigPin.check(profile: profile, persist: false).awaitsConfirm)
        return PlanRead(
            plan: plan,
            dates: Self.newestSnapshots(kinds: plan.sources.map(\.kind), profile: profile),
            school: school, card: card)
    }

    nonisolated private static func newestSnapshot(
        of slot: ProfilesConfigWriter.Slot, profile: String
    ) -> Date? {
        newestSnapshots(kinds: EnvironmentCardState.kinds(for: slot), profile: profile)
            .values.max()
    }

    /// `AddSheetDiscovery.load` runs `jamf-cli config list`, so it stays off the main actor.
    private func reloadUnassigned() {
        let profile = workspace.profile
        Task {
            let rows = await Task.detached {
                AddSheetDiscovery.load(currentWorkspace: profile).unassigned ?? []
            }.value
            guard profile == workspace.profile, !workspace.demoMode else { return }
            unassigned = rows
        }
    }

    private func reloadCapabilities() {
        guard !workspace.demoMode else {
            // The probe runs this Mac's jamf-cli, which demo mode never does.
            capabilityService = nil
            capabilitySnapshot = DemoData.jamfCLICapabilities
            return
        }
        capabilitySnapshot = nil
        let executor = DefaultCLIExecutor(bridge: cliBridge)
        let service = CapabilityService(executor: executor)
        capabilityService = service
        Task {
            capabilitySnapshot = await service.snapshot()
        }
    }

    /// Interactive scope chip. Limited↔Full Admin via Menu; elevation to
    /// Full Admin requires explicit confirmation since it gates destructive
    /// operations on the live tenant.
    @ViewBuilder
    private func scopeChip(for profile: String) -> some View {
        let _ = scopeRefreshTrigger
        // The scope is an app-wide preference keyed by profile name; a demo
        // profile shows the default and never sets one.
        let scope: APIScope = workspace.demoMode ? .limited : ProfileService.scope(for: profile)
        Menu {
            Button {
                if scope != .limited, !workspace.demoMode {
                    ProfileService.setScope(.limited, for: profile)
                    scopeRefreshTrigger &+= 1
                }
            } label: {
                Label(
                    APIScope.limited.displayName,
                    systemImage: scope == .limited ? "checkmark" : ""
                )
            }
            Button {
                if scope != .fullAdmin, !workspace.demoMode {
                    pendingScopeProfile = profile
                    showElevateScopeConfirm = true
                }
            } label: {
                Label(
                    APIScope.fullAdmin.displayName,
                    systemImage: scope == .fullAdmin ? "checkmark" : ""
                )
            }
        } label: {
            Pill(
                text: scope.displayName,
                tone: scope == .fullAdmin ? .warn : .muted,
                icon: "chevron.down"
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(scopeHelp(scope))
    }

    private func scopeHelp(_ scope: APIScope) -> String {
        if workspace.demoMode { return DemoData.liveOnlyHelp }
        return L("\(Self.scopeExplanation(scope)) Click to change.")
    }

    /// Older builds wrote these kinds under other folder names; their snapshots still count.
    private nonisolated static let legacyCacheNames: [String: [String]] = [
        "computers": ["computers-list", "computers_list"],
        "ea-results": ["ea_results"], "patch-status": ["patch_status"],
        "app-status": ["app_status"], "update-status": ["update_status"],
        "protect-overview": ["protect_overview"],
    ]

    /// The newest snapshot date of each kind under `profile`'s data folder, read through the
    /// workspace path guard. A kind with no snapshot is absent.
    nonisolated static func newestSnapshots(kinds: [String], profile: String) -> [String: Date] {
        guard let root = WorkspacePathGuard.root(for: profile) else { return [:] }
        // A data_dir the path rules refuse shows no dates, never the default folder's.
        guard let configured = try? WorkspacePaths.dataDir(for: profile),
              let dataDir = WorkspacePathGuard.validate(configured, under: root) else { return [:] }
        var dates: [String: Date] = [:]
        for kind in kinds {
            // One pick across the old and new folder names, so a stamped file under one beats
            // a later file time under another: the pickers' own rule (regular files only, no
            // manifest, conflict copy or `.partial`, the stamp in the name before the file time).
            let names = [kind] + (legacyCacheNames[kind] ?? [])
            let files = names.flatMap { cacheFiles(for: $0, dataDir: dataDir, root: root) }
            dates[kind] = FileManager.newestSnapshotDate(among: files)
        }
        return dates
    }

    /// The demo's own workspace path in demo mode, not this Mac's root, which
    /// may have been moved to a team folder.
    private func workspaceDisplayPath(subpath: String) -> String {
        workspace.demoMode
            ? DemoData.workspaceDisplayPath(profile: workspace.profile, subpath: subpath)
            : WorkspaceRootStore.displayPath(profile: workspace.profile, subpath: subpath)
    }

    /// What stands where the data folder's path would, when `dataDir` refused to give one.
    static func dataFolderNotUsedText(
        _ refusal: WorkspacePaths.DataDirRefusal, doctorAvailable: Bool = true
    ) -> String {
        switch (refusal, doctorAvailable) {
        case (.configUnreadable, true):
            L("config.yaml could not be read, so the data folder is not known (Config Doctor says why)")
        case (.configUnreadable, false):
            L("""
                config.yaml could not be read, so the data folder is not known (Data Sources \
                says why)
                """)
        case (.folderNotUsed, true):
            L("jamf_cli.data_dir is not used on this Mac (Config Doctor says why)")
        case (.folderNotUsed, false):
            L("jamf_cli.data_dir is not used on this Mac (Data Sources says why)")
        }
    }

    /// Why a folder of `profile`'s workspace does not resolve, nil when all three do. A refused
    /// data folder says what Config Doctor's row says: a School workspace has no Health Audit.
    static func resolutionErrorText(for profile: String) -> String? {
        func generic(_ error: Error) -> String {
            let rootPath = WorkspaceRootStore.displayPath(profile: profile)
            let why = WorkspacePaths.RefusalReason(
                of: error, workspace: ProfileService.workspaceURL(for: profile)).shownText
            return L("""
                Couldn't resolve this profile's workspace folders: \(why). Check the profile \
                name and that \(rootPath) exists and is writable.
                """)
        }
        do {
            _ = try WorkspacePaths.dataDir(for: profile)
        } catch {
            if case WorkspacePaths.PathError.invalidProfile = error { return generic(error) }
            let words = ConfigDoctorService.dataDirRefusalWords(error, profile: profile)
            // A config.yaml that cannot be read has no data_dir to change.
            if case WorkspacePaths.PathError.configReadError = error { return words.message }
            return words.message + " " + words.remedy
        }
        do {
            _ = try WorkspacePaths.historicalDir(for: profile)
            _ = try WorkspacePaths.outputDir(for: profile)
            return nil
        } catch {
            return generic(error)
        }
    }

    private var cliCacheDisplayPath: String {
        if workspace.demoMode { return workspaceDisplayPath(subpath: "jamf-cli-data") + "/" }
        guard let root = WorkspacePathGuard.root(for: workspace.profile) else {
            return WorkspaceRootStore.displayPath(profile: workspace.profile,
                                                  subpath: "jamf-cli-data") + "/"
        }
        // A refused data_dir is named as refused, never shown as the default folder.
        let dataDir: URL
        do {
            dataDir = try WorkspacePaths.dataDir(for: workspace.profile)
        } catch {
            // Without Config Doctor the reason is on this screen, at the top.
            return workspace.tabVisibility(hiddenRaw: hiddenTabsRaw).isVisible(.audit)
                ? Self.dataFolderNotUsedText(WorkspacePaths.dataDirRefusalKind(error))
                : L("Data folder not read")
        }
        let rootPath = root.path
        let dataPath = dataDir.path
        if dataPath.hasPrefix(rootPath + "/") {
            let suffix = String(dataPath.dropFirst(rootPath.count + 1))
            return WorkspaceRootStore.displayPath(profile: workspace.profile, subpath: suffix) + "/"
        }
        return dataPath + "/"
    }

    // MARK: - Jamf School Platform API

    private var schoolPlatformRow: SchoolPlatformRow {
        .state(resolved: schoolResolved, lastCheck: schoolPlatformCheck)
    }

    /// Opens Update credentials on the School form: `school setup` rebuilds the whole profile,
    /// so the Platform API fields are added there with the Network ID and API key.
    private var schoolPlatformCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(schoolPlatformRow.label)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(schoolPlatformRow == .rejected
                                         ? Theme.Colors.warn : Theme.Colors.fg)
                    Spacer()
                    PNPButton(title: schoolPlatformRow.actionTitle, icon: "key.horizontal",
                              size: .sm) {
                        guard !workspace.demoMode else { return }
                        reauthOpensPlatform = true
                        showingReauth = true
                    }
                    .disabled(workspace.demoMode)
                    .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
                }
                Text(SchoolPlatformCheck.experimentalNote)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                if let check = schoolPlatformCheck { SchoolPlatformFields.banner(check) }
            }
        }
    }

    // MARK: - Additional products card

    private var additionalProductsCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "plus.app.fill").foregroundStyle(Theme.Colors.goldBright)
                        .font(.system(size: 16))
                    SectionHeader(title: L("Additional Products"))
                }
                Text("Connect Jamf Protect to extend report coverage for the active workspace.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                if isSchoolWorkspace {
                    Text(Self.schoolProtectNote)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Sets up a real jamf-cli connection and writes config.yaml.
                ProtectProductControl(
                    workspace: workspace.profile,
                    state: ProtectConnection.state(
                        configured: environment.protect,
                        cliProfiles: cliProfileNames),
                    demoMode: workspace.demoMode,
                    isOnlyLogin: environment.runsOnProtectAlone(workspace: workspace.profile),
                    onConnect: { showingProtectConnect = true },
                    onDisconnected: reloadEnvironment)

                if !isSchoolWorkspace {
                    Text("Jamf School uses its own workspace: add one with Settings › Add connection.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Jamf Protect on a Jamf School workspace (2.11): collected and reported as on Jamf Pro,
    /// and from 2.12 backed up on its own, since there is no Jamf Pro part.
    nonisolated static var schoolProtectNote: String {
        L("Experimental: Jamf Protect with Jamf School. Protect is collected, reported and backed up; a backup holds Jamf Protect alone, as there is no Jamf Pro.")
    }

    /// JSON snapshots, and the jamf-cli dashboard's page, the one kind saved as HTML.
    private nonisolated static func cacheFiles(
        for cacheName: String, dataDir: URL, root: URL
    ) -> [URL] {
        let directory = dataDir.appendingPathComponent(cacheName, isDirectory: true)
        var candidates: [URL] = []
        if let validatedDirectory = WorkspacePathGuard.validate(directory, under: root),
           let files = try? FileManager.default.contentsOfDirectory(
            at: validatedDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
           ) {
            candidates.append(contentsOf: files)
        }

        if let files = try? FileManager.default.contentsOfDirectory(
            at: dataDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            candidates.append(
                contentsOf: files.filter {
                    $0.lastPathComponent.hasPrefix("\(cacheName)_")
                        && $0.pathExtension.lowercased() == "json"
                }
            )
        }

        return candidates.compactMap { candidate -> URL? in
            guard ["json", "html"].contains(candidate.pathExtension.lowercased()) else {
                return nil
            }
            return WorkspacePathGuard.validate(candidate, under: root)
        }
    }
}

#if DEBUG
#Preview("Sources") { pagePreview(SourcesView()) }
#endif
