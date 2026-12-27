import SwiftUI

struct ContentView: View {
    @Environment(WorkspaceStore.self) private var workspace
    /// Nil in previews and tests that build the shell without the app.
    @Environment(PresentController.self) private var present: PresentController?
    /// Default landing tab once a workspace exists. Overview is the
    /// app's home page — it surfaces every metric at a glance, while
    /// Trends only renders after at least two scheduled runs (so a
    /// freshly-onboarded workspace would otherwise land on an empty
    /// "No trend data yet" screen).
    @State private var tab: Tab = .overview
    /// Keeps the Audit tab selected for the workspace Config Doctor was asked for.
    @State private var configDoctorHold = Tab.ConfigDoctorHold()
    /// Tracks the chooser → OnboardingView handoff on a truly fresh
    /// install (no profiles, no persisted demo preference). Transient
    /// UI state — does not need to survive relaunch. If the user quits
    /// the app mid-onboarding, the chooser shows again on next launch,
    /// which is the right behaviour: they didn't commit to a path.
    @State private var userPickedOnboarding = false
    /// Secondary onboarding (#181 follow-on): how the setup screen was
    /// dismissed. A completed setup re-offers if every workspace is later
    /// wiped (on-disk state IS first launch again); a skip is permanent.
    @AppStorage(ExistingCLISetupFlow.outcomeKey) private var existingCLISetupOutcomeRaw = ""
    @AppStorage("sidebarMode") private var sidebarModeRaw: String = SidebarMode.expanded.rawValue
    @AppStorage("defaultTrendRange") private var defaultTrendRangeRaw: String = TrendRange.w4.rawValue
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""
    /// Drives the Automation tab's breadcrumb: "POLICY" in managed mode,
    /// "SCHEDULES" when the operator manages hand-built agents directly.
    @AppStorage(AutomationPolicy.storageKey) private var automationPolicyRaw: String = ""
    @State private var isRefreshingAll = false
    /// Nil until the first measurement, so a window launched narrow compacts without animating.
    @State private var isNarrowWindow: Bool?
    /// The open Add sheet (`.showAddSheet`).
    @State private var addRequest: AddSheetRequest?
    /// Bumped when the Add sheet starts onboarding, so the tab builds a new flow that takes
    /// the queued product even when setup was already showing.
    @State private var onboardingRun = 0

    /// What the shell shows. `sidebarModeRaw` stays the user's choice; the width rule never
    /// writes it.
    private var sidebarMode: SidebarMode {
        SidebarMode.effective(
            stored: SidebarMode(rawValue: sidebarModeRaw) ?? .expanded,
            isNarrow: isNarrowWindow ?? false
        )
    }

    var body: some View {
        // Set here, below the store, so a Customize Apply re-renders every screen.
        root.environment(\.percentFormat, workspace.percentFormat)
            .background(MainWindowRegistrar { present?.registry.register($0) })
    }

    /// Every branch sits under Present's cover; the launch work attaches to the shell's
    /// container, so it runs once however often the cover comes and goes (spec §4).
    private var root: some View {
        PresentRoot(
            covered: present?.windowsCovered ?? false,
            showsShell: !(workspace.profiles.isEmpty && !workspace.demoMode)
                && !showExistingCLISetup,
            beforeShell: { beforeShell }, shell: { shell }, attach: { withLaunchWork($0) })
    }

    @ViewBuilder
    private var beforeShell: some View {
        if workspace.profiles.isEmpty && !workspace.demoMode {
            if userPickedOnboarding {
                OnboardingView(onStartOver: { userPickedOnboarding = false })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.Colors.winBG.ignoresSafeArea())
            } else {
                FirstLaunchChooserView(onStartOnboarding: { userPickedOnboarding = true })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.Colors.winBG.ignoresSafeArea())
            }
        } else if showExistingCLISetup {
            // Secondary onboarding: jamf-cli profiles exist (so the connection
            // onboarding never runs) but no profile has a workspace yet —
            // walk through automation setup + the first collection instead of
            // dropping into an empty shell (#181).
            ExistingCLISetupView(profiles: workspace.profiles)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Colors.winBG.ignoresSafeArea())
        }
    }

    /// The Add sheet's New workspace: the product's onboarding path, on a fresh flow.
    private func startOnboarding(_ product: AddSheetPlan.NewProduct) {
        let (path, connection) = product.onboarding
        FirstLaunchChooserView.queueOnboarding(path, connection: connection)
        onboardingRun += 1
        tab = .onboarding
    }

    private var showExistingCLISetup: Bool {
        ExistingCLISetupFlow.shouldOffer(
            profileCount: workspace.profiles.count,
            initializedProfileCount: workspace.initializedProfiles.count,
            demoMode: workspace.demoMode,
            outcome: ExistingCLISetupFlow.storedOutcome()
        )
    }

    private var shell: some View {
        NavigationStack {
            HStack(spacing: 0) {
                if sidebarMode != .hidden {
                    Sidebar(activeTab: Binding(get: { tab }, set: { land($0) }), mode: sidebarMode)
                        .frame(width: sidebarMode == .compact
                               ? Theme.Metrics.sidebarWidthCompact
                               : Theme.Metrics.sidebarWidthExpanded)
                        .transition(.move(edge: .leading))
                }
                VStack(spacing: 0) {
                    // App-wide health strip: per-kind collection failures and
                    // schedule problems follow the operator onto every screen
                    // instead of waiting on Overview or Run History. Never in
                    // demo mode: its issues describe a real tenant, and its
                    // Collect now is a no-op there.
                    if !workspace.demoMode {
                        GlobalHealthBanner(
                            freshnessIssues: workspace.dataFreshnessIssues,
                            automationIssues: workspace.automationHealthIssues,
                            isRemediating: workspace.isRemediatingFreshness,
                            sharedConfigKeys: AutomationHealthModel.shared.sharedConfigKeys,
                            sharedConfigUnreadable:
                                AutomationHealthModel.shared.sharedConfigUnreadable,
                            sharedFolderUnlisted:
                                AutomationHealthModel.shared.sharedFolderUnlisted,
                            firstSightReviewKeys:
                                AutomationHealthModel.shared.firstSightReviewKeys,
                            automationFolderRefused:
                                AutomationHealthModel.shared.automationFolderRefused,
                            scheduleStoreUnreadable:
                                AutomationHealthModel.shared.scheduleStoreUnreadable,
                            otherCopy: workspace.otherCopyState,
                            onOpenAutomation: { land(.schedules) },
                            onCollectNow: collectNowAction,
                            onOpenConfigDoctor: { openConfigDoctor(of: $0) },
                            attentionItems: AutomationHealthModel.shared.attentionItems,
                            onOpenBackups: { openBackups(of: $0) },
                            onOpenRunHistory: { log in
                                AutomationHealthModel.shared.openRunLogRequested = log
                                land(.runs)
                            },
                            onDismissAttention: { workspace.dismissAttention($0) }
                        )
                    }
                    // Reports a newer stable release; also in demo mode, since it is
                    // about the app rather than a tenant.
                    AppUpdateBanner(model: AppUpdateModel.shared)
                    ZStack(alignment: .bottom) {
                        detailView
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.Colors.winBG)

                        if let toast = workspace.toast {
                            toastView(toast, in: workspace)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                                .zIndex(100)
                        }
                    }

                    WorkspaceStatusBar()
                }
            }
            .background(Theme.Colors.winBG.ignoresSafeArea())
            .navigationTitle(tab.host.label)
            .navigationSubtitle(subtitle(for: tab) ?? "")
            .toolbar { shellToolbar }
        }
        // A Bool transform fires only on threshold crossings, and fires once for the initial
        // width, so a window launched narrow compacts too.
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < Theme.Metrics.sidebarAutoCompactBelow
        } action: { narrow in
            applyWindowWidth(narrow: narrow)
        }
        .sheet(item: $addRequest) { request in
            AddSheet(requested: request.product, onStartOnboarding: startOnboarding)
        }
        .motionSafeAnimation(.snappy(duration: 0.28), value: sidebarMode)
        .motionSafeAnimation(.snappy, value: workspace.toast != nil)
        // For the health strip; the Automation screens look again when opened.
        .task(id: workspace.demoMode) { await workspace.refreshOtherCopies() }
    }

    /// The launch work and the notification receivers, on the shell's cover container.
    private func withLaunchWork(_ container: some View) -> some View {
        container
            .onReceive(NotificationCenter.default.publisher(for: .cycleSidebar)) { _ in
                cycleSidebar()
            }
            .onReceive(NotificationCenter.default.publisher(for: .showAddSheet)) { note in
                if let refusal = AddSheetPlan.addRefusal(
                    onboardingRunHasWork: workspace.onboardingRunHasWork) {
                    workspace.toast = Toast(message: refusal, style: .info)
                    return
                }
                addRequest = AddSheetRequest(product: (note.userInfo?["product"] as? String)
                    .flatMap(AddSheetPlan.NewProduct.init(rawValue:)))
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToTab)) { note in
                if let raw = note.userInfo?["tab"] as? String, let newTab = Tab.resolving(raw) {
                    let visibility = workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
                    if let refusal = visibility.navigationRefusal(to: newTab) {
                        if newTab == .audit {
                            AutomationHealthModel.shared.openConfigDoctorRequested = false
                        }
                        workspace.toast = Toast(
                            message: refusal, style: .info,
                            action: visibility.isAvailable(newTab) ? .settings : nil)
                        return
                    }
                    workspace.takeDeviceLink(note.userInfo, destination: newTab)
                    workspace.pendingAuditSection = newTab == .audit
                        ? note.userInfo?[MobileDevicesSection.userInfoKey] as? String : nil
                    land(newTab)
                }
            }
            // The cover took the Add sheet down; cleared, it does not come back on Stop presenting.
            .onChange(of: present?.windowsCovered == true) { _, covered in
                if covered { addRequest = nil }
            }
            // Switching to a Jamf School workspace removes the Jamf Pro tabs, and disconnecting
            // Protect there removes the Protect tab; do not leave the detail pane on one.
            .onChange(of: workspace.environmentProducts) { _, _ in settleOnVisibleTab() }
            // Two workspaces can have the same products, and then nothing else settles the switch:
            // Audit, kept for one, stayed selected in the other.
            .onChange(of: workspace.profile) { _, _ in settleOnVisibleTab() }
            // A managed `hiddenTabs` can change under the open window; Settings, where a person
            // edits it, is a core tab and never hides itself.
            .onChange(of: hiddenTabsRaw) { _, _ in settleOnVisibleTab() }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToPreviousTab)) { _ in
                let visibility = workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
                switch previousTabStep(
                    from: tab, in: visibility, devicePageOpen: workspace.devicePageOpen) {
                case .closeDevicePage: workspace.devicePageOpen = false
                case .tab(let dest): land(dest)
                case .none: break
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToNextTab)) { _ in
                let visibility = workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
                if let dest = nextVisibleTab(from: tab, in: visibility) { land(dest) }
            }
            .task {
                // Its own task, so a slow GitHub answer holds up none of the launch work below.
                Task { await AppUpdateModel.shared.checkIfDue() }
                // First: nothing else at launch reads config.yaml, and every screen takes
                // its names, decimals and security policy from it.
                await workspace.loadConfigReportingError()
                await workspace.autoUpdateJamfCLIIfNeeded()
                // PR-24: wire up the background refresh coordinator. The
                // foreground observer re-checks staleness when the app
                // reactivates; the initial trigger covers this launch, since
                // willBecomeActive may have already fired before the observer
                // registered. Both no-op in demo mode.
                workspace.registerForegroundRefresh()
                workspace.triggerRefresh(for: workspace.profile)
                // v2.2.0 launch freshness sweep: surface a prompt for heavy-tier
                // data older than a week (never auto-collected — on-prem safety)
                // and silently refresh week-old audit data (config analysis,
                // cheap). Both no-op in demo mode.
                await workspace.checkHeavyTierStaleness()
                await workspace.autoRefreshAuditIfStale()
                // MFS-2: one-shot Spotlight + permissions backfill on existing workspaces, once per
                // app version (`OnboardingFlow.createWorkspace` covers new ones), then this
                // Mac's legacy-residue sweep. Both walk folders and the first runs mdutil, so
                // they stay off the main actor. Demo mode touches nothing on this Mac; the next
                // launch (or the tick) runs them.
                if !workspace.demoMode {
                    Task.detached(priority: .utility) {
                        WorkspaceMigration.runIfNeeded()
                        LegacyResidueCleanup.sweepPerMac()
                    }
                }
                // v2.2.0 managed automation: make Login Items agree with the
                // policy-driven schedule. No-op in demo mode.
                await workspace.applyAutomationPolicy()
                // Catch-up backstop: collect today's freshness snapshot if the
                // scheduled run was missed (e.g. asleep at 06:00). No-op when
                // already collected today or automation is unmanaged.
                await workspace.catchUpCollectIfNeeded()
                // Data-freshness self-remediation: re-collect the tiers whose kinds
                // are failing or far past cadence. Rate-limited to once an hour and
                // scoped to the affected tiers; no-op when nothing is wrong.
                await workspace.remediateStaleDataIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: .systemActionDenied)) { note in
                if let toast = Toast.denied(note.userInfo) { workspace.toast = toast }
            }
    }

    /// Shell chrome moved into the system (Liquid Glass) toolbar: the sidebar
    /// toggle on the leading edge, the jamf-cli status chip and global refresh
    /// button on the trailing edge. The title/subtitle come from
    /// navigationTitle/navigationSubtitle; per-view `.searchable` fields render
    /// in the same toolbar.
    @ToolbarContentBuilder
    private var shellToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: cycleSidebar) {
                Image(systemName: "sidebar.left")
            }
            .help("Toggle sidebar")
            .accessibilityLabel("Toggle sidebar")
        }
        ToolbarItem(placement: .primaryAction) {
            CLIStatusChip()
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                guard !isRefreshingAll, !workspace.demoMode else { return }
                Task {
                    isRefreshingAll = true
                    defer { isRefreshingAll = false }
                    await workspace.runTierRefresh(Set(CollectionTier.allCases))
                    NotificationCenter.default.post(name: .refreshActiveTab, object: nil)
                }
            } label: {
                Image(systemName: isRefreshingAll ? "hourglass" : "arrow.clockwise")
            }
            .disabled(isRefreshingAll || workspace.demoMode)
            .help("Refresh all data now")
            .accessibilityLabel("Refresh all data")
            .accessibilityValue(isRefreshingAll ? L("Refreshing…") : "")
        }
    }

    private var detailView: some View {
        TabPage(tab: $tab, onboardingRun: onboardingRun)
    }

    /// The one setter for a tab a request can name a host for: the sidebar, a link, Cmd-[ and
    /// Cmd-] write through it, so `tab` holds a part while Security is on screen and never the
    /// row itself.
    /// Moves off a tab that the products or the hidden-tab choice just took out of the sidebar.
    private func settleOnVisibleTab() {
        let requested = configDoctorHold.requested(settling: workspace.profile)
        tab = Tab.afterVisibilityChange(
            current: tab, visibility: workspace.tabVisibility(hiddenRaw: hiddenTabsRaw),
            composition: workspace.environmentComposition,
            requested: requested)
    }

    /// The workspace a Needs attention item is about; nil is the open one.
    private func openWorkspace(of owner: String?) {
        if let owner, owner != workspace.profile { workspace.setProfile(owner) }
    }

    private func openBackups(of owner: String?) {
        openWorkspace(of: owner)
        land(.backups)
    }

    private func openConfigDoctor(of owner: String?) {
        openWorkspace(of: owner)
        // Its products load after this: a refused Protect-only workspace has no Audit tab.
        configDoctorHold.ask(for: workspace.profile)
        AutomationHealthModel.shared.openConfigDoctorRequested = true
        land(.audit)
    }

    /// The health strip's Collect now. A refused data folder refuses that collect too.
    private var collectNowAction: (() -> Void)? {
        guard AutomationHealthModel.shared.dataFolderRefusal == nil else { return nil }
        return { Task { await workspace.collectFailingNow() } }
    }

    private func land(_ target: Tab) {
        configDoctorHold.landed(on: target)
        tab = Tab.landing(
            target, current: tab, visibility: workspace.tabVisibility(hiddenRaw: hiddenTabsRaw),
            composition: workspace.environmentComposition)
    }

    private func subtitle(for tab: Tab) -> String? {
        switch tab {
        case .overview:          L("FLEET")
        case .fleet:             L("WORKSPACE SUMMARY")
        case .devices:           L("INVENTORY")
        case .trends:            TrendRange(rawValue: defaultTrendRangeRaw)?.rawValue ?? TrendRange.w4.rawValue
        case .audit:             L("HEALTH & HYGIENE")
        // Demo mode always shows the schedules list (see `AutomationTab`).
        case .schedules:
            !workspace.demoMode && AutomationPolicy.parse(automationPolicyRaw).isManaged
                ? L("POLICY") : L("SCHEDULES")
        case .runs:              L("STDOUT")
        case .config:            "CONFIG.YAML"
        case .customize:         L("SHEETS")
        case .sources:           L("INPUTS")
        case .backups:           L("CONFIG SNAPSHOTS")
        case .settings:          L("APP")
        case .onboarding:        L("FIRST RUN")
        case .reports:           nil
        case .securityPosture:   L("SCORE & CONTROLS")
        case .compliancePosture: L("BANDS & GAPS")
        case .complianceBenchmarks: L("BENCHMARKS & RULES")
        case .patch:             L("TITLES & FAILURES")
        case .updates:           L("PLANS & FAILURES")
        case .ddmBlueprints:     L("DEVICE STATUS · BLUEPRINTS")
        case .policyProfile:     L("FINDINGS & STATUS")
        case .extensionAttributes: L("COVERAGE & VALUES")
        case .outreach:          L("STALE TIERS")
        case .protectDashboard:  L("ALERTS & AGENTS")
        case .securityCloud:     L("RISK & MATCH")
        case .security, .compliance, .patchUpdates, .reportHistory: nil
        case .groupInventory:    L("CLASSIC API")
        }
    }

    private func cycleSidebar() {
        sidebarModeRaw = SidebarMode.cycled(
            stored: SidebarMode(rawValue: sidebarModeRaw) ?? .expanded,
            isNarrow: isNarrowWindow ?? false
        ).rawValue
    }

    private func applyWindowWidth(narrow: Bool) {
        guard isNarrowWindow != nil else {
            var launch = Transaction()
            launch.disablesAnimations = true
            withTransaction(launch) { isNarrowWindow = narrow }
            return
        }
        isNarrowWindow = narrow
    }

    @ViewBuilder
    fileprivate func toastView(_ toast: Toast, in store: WorkspaceStore) -> some View {
        HStack(spacing: 12) {
            Image(systemName: toastIcon(toast.style))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(toastColor(toast.style))
                .accessibilityHidden(toast.severityWord == nil)
                .accessibilityLabel(toast.severityWord ?? "")

            Text(toast.message)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)

            if let action = toast.action {
                PNPButton(title: action.label, style: .ghost, size: .sm) {
                    NotificationCenter.default.post(
                        name: .navigateToTab, object: nil, userInfo: action.navigation)
                    store.toast = nil
                }
            }

            Button {
                store.toast = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Colors.fgMuted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
        )
        .padding(.bottom, 40)
        // One timer per toast: onAppear ran once, when the first toast appeared, so a toast
        // that replaced another while it was up never cleared and sat over the page.
        .task(id: toast.id) {
            if !toast.isReturn {
                AccessibilityNotification.Announcement(toast.spoken).post()
            }
            await store.expireToast(toast)
        }
    }

    private func toastIcon(_ style: Toast.Style) -> String {
        switch style {
        case .info:    "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger:  "xmark.octagon.fill"
        }
    }

    private func toastColor(_ style: Toast.Style) -> Color {
        switch style {
        case .info:    Theme.Colors.info
        case .success: Theme.Colors.ok
        case .warning: Theme.Colors.warn
        case .danger:  Theme.Colors.danger
        }
    }
}

extension SidebarMode {
    /// A narrow window offers only the compact and hidden sidebars: the expanded one would leave
    /// the page too little width. Expanded shows compact there; compact and hidden are kept.
    static func effective(stored: SidebarMode, isNarrow: Bool) -> SidebarMode {
        stored == .expanded && isNarrow ? .compact : stored
    }

    /// Cycles from the mode on screen. While narrow it alternates compact and hidden, never
    /// reaching expanded; the window has to widen past the threshold for that.
    static func cycled(stored: SidebarMode, isNarrow: Bool) -> SidebarMode {
        let next = effective(stored: stored, isNarrow: isNarrow).next()
        return isNarrow && next == .expanded ? .compact : next
    }
}

/// The screen a sidebar tab shows.
struct TabPage: View {
    /// A binding because the Security parts switch between themselves by writing it.
    @Binding var tab: Tab
    let onboardingRun: Int
    @Environment(WorkspaceStore.self) private var workspace

    var body: some View {
        switch tab {
        case .overview:
            if workspace.isSchoolWorkspace {
                SchoolOverviewView()
            } else if workspace.environmentProducts.isProtectOnly {
                ProtectView(asOverview: true)
            } else {
                OverviewView()
            }
        case .fleet:             FleetView()
        case .devices:           DeviceListView()
        case .trends:            TrendsView()
        case .audit:             AuditView()
        case .schedules:         AutomationTab()
        case .config:            ConfigView()
        case .customize:         CustomizeView()
        case .sources:           SourcesView()
        case .backups:           BackupsView()
        case .settings:          SettingsView()
        case .onboarding:        OnboardingView(run: onboardingRun).id(onboardingRun)
        case .securityPosture, .protectDashboard, .securityCloud, .security,
             .compliancePosture, .complianceBenchmarks, .compliance,
             .patch, .updates, .patchUpdates, .reports, .runs, .reportHistory:
            // One arm keeps one view identity across tabs, so the host is the identity: the
            // page's state does not carry from one host to the next. This .id is why the
            // part host's tasks restart per host.
            PartHostView(selection: $tab).id(tab.host)
        case .ddmBlueprints:     DDMBlueprintView()
        case .policyProfile:     PolicyProfileView()
        case .extensionAttributes: ExtensionAttributesView()
        case .outreach:          OutreachView()
        case .groupInventory:    GroupsView()
        }
    }
}

/// Reads the status line in its own body, so a collect's log lines redraw only the status bar,
/// not the window shell around every screen.
private struct WorkspaceStatusBar: View {
    @Environment(WorkspaceStore.self) private var workspace

    var body: some View { StatusBar(status: workspace.statusLine) }
}

#if DEBUG
/// The notice alone, with a store of its own: a success times itself out through it.
#Preview("Toast: a failure that waits, and a success") {
    let shell = ContentView()
    let store = WorkspaceStore(demoMode: true, jamfCLIProfileNames: { [] })
    return VStack(spacing: 0) {
        shell.toastView(Toast(
            message: "Refresh failed for the workspace. See the run log.",
            style: .danger, action: .runHistory), in: store)
        shell.toastView(Toast(message: "Copied.", style: .success), in: store)
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
