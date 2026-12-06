import SwiftUI
import Charts

struct OverviewView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("defaultTrendRange") private var defaultTrendRangeRaw: String = TrendRange.w4.rawValue

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .title) private var summaryKPISize: CGFloat = 22
    @ScaledMetric(relativeTo: .title) private var deviceCountSize: CGFloat = 26
    @State private var bridge = CLIBridge()
    /// Shared, navigation-surviving instance (see WorkspaceStore.trendStore) so
    /// re-entering Overview shows cached data instantly instead of a cold scan.
    private var trendStore: TrendStore { workspace.trendStore }
    @State private var isRunning = false
    /// True while the heavy-tier "Refresh now" prompt's collection is running.
    @State private var isRefreshingHeavyTiers = false
    /// True while the never-fetched banner's "Collect now" first collect runs (#181).
    @State private var isRunningFirstCollect = false
    /// When enabled, "Generate Report" runs a Health Audit before generating so
    /// audit-derived workbook content is current. Shared with GenerateSheet.
    @AppStorage("includeAuditInGenerate") private var includeAuditInGenerate = false
    @AppStorage(OSVersionName.groupsSmallVersionsKey) private var groupsSmallOSVersions = true
    /// T-13 fingerprints captured from the live generate log so the success
    /// toast can surface the first artifact's 12-char short hash. Cleared
    /// after each run completes. PR-15.
    @State private var generatedHashes: [String: String] = [:]
    /// Another Mac's live claim on this workspace, phrased for the banner; see `peerActivityText`.
    @State private var peerActivity: String?
    @State private var activitySelection: RecentDeviceRow.ID? = nil
    /// The Customize Overview sheet.
    @State private var showCustomize = false
    /// What the data-driven sections show on a live profile (see
    /// `OverviewLiveData`); `liveLoaded` is false until the first read lands.
    @State private var live = OverviewLiveData.empty
    @State private var liveLoaded = false
    /// State-driven drill-down instead of a NavigationStack — this view is
    /// hosted inside ContentView.shell's own NavigationStack, and nested
    /// stacks are unsupported (the pushed page layers over the outer stack's
    /// root, silently swallowing tab-switch actions fired from inside it).
    @State private var drill: OverviewDrillDown?
    @State private var checklist: GettingStartedChecklist?
    @State private var pendingSharedRoot: URL?
    private var defaultTrendRange: TrendRange {
        TrendRange(rawValue: defaultTrendRangeRaw) ?? .w4
    }

    /// Single source of truth for "fleet total" denominators used by
    /// security-agent cards, the failing-rules subtitle, and other
    /// coverage math on this screen.
    ///
    /// - Demo mode: the canonical demo fleet total (DemoData.totalDevices,
    ///   currently 524, derived from `totalDevicesTrend`).
    /// - Live mode: the most recent trend-summary total devices, or `0`
    ///   if no trend data has been collected yet. `0` signals "unknown"
    ///   to the helpers, which render a placeholder rather than
    ///   nonsensical math like "47 / 0".
    ///
    /// M-02 fix: replaces a hardcoded `502` literal that was internally
    /// inconsistent with the rest of demo mode (other tiles already use
    /// 524).
    private var overviewFleetCount: Int {
        if workspace.demoMode {
            return DemoData.totalDevices
        }
        return trendStore.filteredSummaries.last?.totalDevices ?? 0
    }

    var body: some View {
        Group {
            if let drill {
                overviewDetail(drill)
            } else {
                overviewRoot
            }
        }
        .tint(Theme.Colors.goldBright)
        .onAppear {
            // Kick the summaries + ea-results scan OFF the main thread so
            // navigating to Overview never freezes; cached data stays on screen
            // and refreshes when the scan completes.
            Task { await loadTrendsOffMain() }
        }
        .onChange(of: workspace.profile) { _, _ in
            // The next tenant's sections show loading, never the last one's data.
            live = .empty
            liveLoaded = false
            checklist = nil
            Task {
                await loadTrendsOffMain()
                // Health inputs are now per-profile-filtered — recompute on
                // switch so the banner reflects the newly-active workspace.
                await workspace.refreshAutomationHealth()
            }
        }
        // Re-reads when the profile, the mode or the set of visible data-driven
        // sections changes — showing a hidden section loads it.
        .task(id: liveTaskID) {
            await loadLiveSectionsOffMain()
        }
        .onAppear {
            // Customize Reports' "Customize Overview" lands here.
            if workspace.overviewCustomizeRequested {
                workspace.overviewCustomizeRequested = false
                showCustomize = true
            }
        }
        .sheet(isPresented: $showCustomize) {
            OverviewCustomizeSheet(
                unavailable: { unavailableReason($0) },
                metricHasData: { !metricValues($0).isEmpty },
                complianceIsProxy: complianceIsProxy
            )
            .environment(workspace)
        }
        .onChange(of: workspace.demoMode) { _, _ in
            // A flip under one profile name is no profile change: the store still needs its scan.
            Task { await loadTrendsOffMain() }
        }
        .onChange(of: defaultTrendRangeRaw) { _, _ in
            // Range change only re-filters cached data — no disk read.
            if !workspace.demoMode { trendStore.setRange(defaultTrendRange) }
        }
        .task(id: "\(workspace.demoMode)|\(workspace.profile)") {
            guard !workspace.demoMode else { return }
            await reloadChecklist()
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            workspace.reloadFromDisk()
            Task {
                await loadTrendsOffMain()
                await loadLiveSectionsOffMain()
                await reloadChecklist()
                await workspace.refreshAutomationHealth()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .popToRootNavigation)) { _ in
            drill = nil
        }
    }

    private var overviewRoot: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !workspace.demoMode, !workspace.isWorkspaceInitialized {
                    workspaceInitBanner
                }
                if !workspace.demoMode, let cl = checklist, !cl.isComplete {
                    GettingStartedCard(checklist: cl, onAction: performStepAction)
                }
                // PR-13: shared StaleDataBanner surfaces freshness above
                // the KPI grid. Suppressed in demo mode (canonical demo
                // dataset is intentionally static). Renders nothing when
                // source is .fresh. #181: never-fetched gains a "Collect
                // now" action that runs the full first collect.
                if !workspace.demoMode {
                    StaleDataBanner(
                        source: trendStore.cacheSource,
                        onCollect: { runFirstCollect() },
                        isCollecting: isRunningFirstCollect
                    )
                }
                // v2.2.0: heavy-tier (per-device) data missing or older
                // than a week. Never auto-collected — the button is the
                // only trigger. Hidden while the never-fetched banner is
                // up: its "Collect now" already runs every tier, so a
                // second prompt would be a redundant warn surface.
                if !workspace.demoMode, !workspace.staleHeavyTiers.isEmpty,
                   trendStore.cacheSource != .neverFetchedLive {
                    heavyTierStalePrompt
                }
                // 2.6 dead-man switch: a scheduled run that should have
                // fired but produced no artifact surfaces here instead of
                // silence. One banner summarizing all issues, not N banners.
                if !workspace.demoMode, !workspace.automationHealthIssues.isEmpty {
                    automationHealthBanner
                }
                // 2.7.0: on a shared workspace, say when another Mac is mid-run.
                // Without this, Refresh looks like it did nothing — the run is
                // real, it just belongs to someone else.
                if let peer = peerActivity {
                    InlineBanner(icon: "person.2", tone: .info) {
                        Text(peer)
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // R1: these KPI cards render the daily digest, not live
                // inventory — say so, and flag cached/missing inputs (R4).
                if !workspace.demoMode, let latest = trendStore.filteredSummaries.last {
                    ProvenanceBadge(asOf: latest.date, sources: latest.collectionSources)
                }
                // DRAFT — needs visual verification at PageScaffold.minSupportedWidth.
                // Everything below the banners is the person's own layout
                // (Customize Overview). A section this profile cannot fill shows
                // a one-line notice saying what it needs, in its own slot.
                ForEach(sectionRows, id: \.self) { row in
                    sectionRow(row)
                }
            }
            .padding(EdgeInsets(top: Theme.Metrics.pagePadTop,
                                leading: Theme.Metrics.pagePadH,
                                bottom: Theme.Metrics.pagePadBottom,
                                trailing: Theme.Metrics.pagePadH))
        }
        .overlay {
            // The store outlives this screen: until it holds this profile's data the overlay
            // shows, not the last profile's figures or an empty first frame.
            if !workspace.demoMode, (!trendStore.isLoaded(for: workspace.profile)
                || (trendStore.isLoading && trendStore.filteredSummaries.isEmpty)) {
                trendsLoadingOverlay
            }
        }
        .task(id: PeerActivityKey(profile: workspace.profile, demoMode: workspace.demoMode)) {
            await pollPeerActivity(profile: workspace.profile, demoMode: workspace.demoMode)
        }
    }

    /// Prompt shown when .inventory / .scan data is older than a week.
    /// A live claim held by another machine, phrased for the operator.
    ///
    /// Read off the main actor into `peerActivity` once a minute while the screen is up: the
    /// claim changes on another Mac's schedule, and a stale "someone is collecting" is worse
    /// than none, so each pass replaces the text (nil clears it). One small file.
    private func pollPeerActivity(profile: String, demoMode: Bool) async {
        while !Task.isCancelled {
            let text = await Task.detached {
                Self.peerActivityText(profile: profile, demoMode: demoMode)
            }.value
            guard !Task.isCancelled else { return }
            peerActivity = text
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private nonisolated static func peerActivityText(profile: String, demoMode: Bool) -> String? {
        guard !demoMode,
              let claim = SharedWorkspace.readClaim(profile: profile),
              claim.host.id != SharedWorkspace.currentHost.id,
              !claim.isExpired(at: Date()) else { return nil }
        return L("\(claim.host.display) is running \(claim.operation) in this shared workspace \(ReportEngine.approximateAge(until: claim.expiresAt)). Scheduled runs here wait for it; Refresh still works.")
    }

    /// Mirrors StaleDataBanner's visual language but adds the action button —
    /// heavy collections only ever run when the operator asks.
    private var heavyTierStalePrompt: some View {
        InlineBanner(
            icon: "clock.badge.exclamationmark",
            tone: .warn,
            action: InlineBannerAction(
                label: isRefreshingHeavyTiers ? L("Refreshing…") : L("Refresh now"),
                icon: isRefreshingHeavyTiers ? "hourglass" : "arrow.clockwise",
                help: L("Run the per-device collections now. Can take several minutes on on-prem servers.")
            ) {
                guard !isRefreshingHeavyTiers else { return }
                Task {
                    isRefreshingHeavyTiers = true
                    defer { isRefreshingHeavyTiers = false }
                    await workspace.runHeavyTierRefresh()
                    await loadTrendsOffMain()
                    await loadLiveSectionsOffMain()
                }
            }
        ) {
            Text(heavyTierStaleMessage)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.warn)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(heavyTierStaleMessage)
    }

    private var heavyTierStaleMessage: String {
        let tiers = workspace.staleHeavyTiers
        let names = tiers.map(\.displayName).joined(separator: " and ")
        // All stale tiers produced no data in a recent collect → "missing"
        // would contradict the just-succeeded collection (#181 field report).
        if !tiers.isEmpty, workspace.heavyTiersWithNoData.isSuperset(of: tiers) {
            return L("\(names) data couldn't be collected in the last run — the tenant may not return it (e.g. no update plans). Retry, or check Run History.")
        }
        // The shortest window among the stale tiers holds for every one of them.
        let window = tiers.map(\.staleAfter).min() ?? CollectionTier.inventory.staleAfter
        let days = Int(window / 86_400)
        return L("\(names) data is missing or more than \(days) days old — Patch, Updates, and EA dashboards show stale values.")
    }

    /// 2.6 dead-man switch banner — one summary of overdue/failing scheduled
    /// runs, with a jump to the Automation screen. Only rendered when
    /// `automationHealthIssues` is non-empty (gated in `body`).
    private var automationHealthBanner: some View {
        InlineBanner(
            icon: "clock.badge.xmark",
            tone: .warn,
            action: InlineBannerAction(
                label: L("Open Automation"),
                icon: "gearshape.2",
                help: L("Review scheduled runs that are overdue or failing.")
            ) {
                navigate(to: .schedules)
            }
        ) {
            Text(automationHealthMessage)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.warn)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(automationHealthMessage)
    }

    private var automationHealthMessage: String {
        let issues = workspace.automationHealthIssues
        if issues.contains(where: { $0.kind == .tickerDisabled }) {
            return L("Automation is off — JamfReports is not allowed to run in the background. Open Automation to fix it.")
        }
        let overdue = issues.filter { $0.kind == .overdue }
        let failing = issues.filter { $0.kind == .failing }
        // Shared by BOTH branches: the failing branch used to show no timestamp
        // at all while its overdue sibling did (#213).
        let formatter = Self.relativeFormatter
        if let first = overdue.first {
            let when = first.expectedFire.map {
                formatter.localizedString(for: $0, relativeTo: Date())
            } ?? L("on schedule")
            let last = first.lastRunFinishedAt.map {
                formatter.localizedString(for: $0, relativeTo: Date())
            } ?? L("never")
            let more = overdue.count > 1 ? L(" (+\(overdue.count - 1) more)") : ""
            if first.isMulti {
                // Global all-profiles managed agent — label it fleet-wide so a
                // fresh per-profile operator doesn't read it as this workspace's
                // own backup/collect.
                return L("Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName(first.displayName)) should have run \(when); last success \(last)\(more).")
            }
            return L("Scheduled run overdue — \(first.displayName) should have run \(when); last success \(last)\(more).")
        }
        let more = failing.count > 1 ? L(" (+\(failing.count - 1) more)") : ""
        guard let firstFailing = failing.first else {
            return L("A scheduled run failed on its last run\(more) — check Automation.")
        }
        // Global all-profiles managed agent — same fleet-wide framing the
        // overdue branch uses.
        let name: String
        if firstFailing.isMulti {
            name = L("Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName(firstFailing.displayName))")
        } else {
            name = firstFailing.displayName
        }
        let last = firstFailing.lastRunFinishedAt.map {
            formatter.localizedString(for: $0, relativeTo: Date())
        } ?? L("never")
        // Name the cause when the run recorded an exit code, so the banner
        // says WHY (401 / 403 / 429 / network) rather than just "failed".
        if let reason = firstFailing.reason { return L("\(name) can't run\(more). \(reason)") }
        if let code = firstFailing.lastRunExitCode {
            return L("\(name) failed \(last)\(more). \(CLIBridge.explainExit(code, operation: L("Last run")))")
        }
        return L("\(name) failed on its last run \(last)\(more) — check Automation.")
    }


    /// Run the trend-store disk scan (summaries + ea-results) OFF the main
    /// thread, then publish on the main actor. That scan is what froze the UI
    /// when it ran synchronously from `.onAppear`; cached data stays on screen
    /// while it runs, so re-entering Overview never beachballs.
    private func loadTrendsOffMain() async {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
        // On a profile switch, drop the previous tenant's data so the overlay
        // (not stale data) shows during the new scan; same-profile is a no-op.
        trendStore.clearForProfileSwitch(to: profile)
        let generation = trendStore.beginLoading()
        let snapshot = await Task.detached(priority: .userInitiated) {
            TrendStore.computeSnapshot(profile: profile)
        }.value
        // The range as it is now: a range changed during the scan already filtered the store.
        trendStore.apply(
            snapshot, profile: profile, range: defaultTrendRange, generation: generation)
        await trendStore.backfillHistory(profile: profile)
    }

    /// First-load overlay: shown only while the initial scan runs with no cached
    /// data. Re-entry keeps data visible (no overlay) and refreshes silently.
    private var trendsLoadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
                .accessibilityLabel("Loading fleet data")
            Text("Loading fleet data…")
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    /// #181: the never-fetched banner's "Collect now". Full first collect via
    /// the workspace, then reload the trend store so the banner clears as soon
    /// as the first summary.json lands.
    private func runFirstCollect() {
        guard !isRunningFirstCollect else { return }
        Task {
            isRunningFirstCollect = true
            defer { isRunningFirstCollect = false }
            await workspace.runFirstCollect()
            await loadTrendsOffMain()
            await loadLiveSectionsOffMain()
            await reloadChecklist()
        }
    }

    /// Clears the current drill-down, returning to the Overview root. Called
    /// by breadcrumb "Overview" links inside drill-down detail views. We
    /// don't use `@Environment(\.dismiss)` here because the property is read
    /// on the root `OverviewView`; closures captured at that scope dismiss
    /// the root, which on a top-level macOS window closes the window itself.
    private func popDrillDown() {
        drill = nil
    }

    private var workspaceInitBanner: some View {
        Card(padding: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.Colors.gold)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Configuration incomplete")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Text(workspace.workspaceInitMessage ?? workspaceInitDefaultMessage)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if workspace.isInitializingWorkspace {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Setting up the workspace")
                } else {
                    PNPButton(title: L("Choose existing folder…"), icon: "folder", size: .sm) {
                        chooseExistingRoot()
                    }
                    .help("Point the app at a folder that already holds this profile's workspace.")
                    PNPButton(title: L("Initialize"), style: .gold, size: .sm) {
                        Task { await workspace.initializeWorkspace() }
                    }
                    .help("Create the workspace directory and seed it with a default config.yaml.")
                }
            }
        }
        .sharedFolderConsent(pending: $pendingSharedRoot) { adoptExistingRoot($0) }
    }

    /// The shell-side twin of the setup screen's "Already have a workspace
    /// folder?" card: an operator who once pressed Skip never sees that screen
    /// again, and this banner is where they land instead.
    private func chooseExistingRoot() {
        guard let url = WorkspaceFolderPicker.choose() else { return }
        if CloudStorage.isSharedStorage(url) {
            pendingSharedRoot = url
        } else {
            adoptExistingRoot(url)
        }
    }

    private func adoptExistingRoot(_ url: URL) {
        if let message = workspace.adoptExistingRoot(url) {
            workspace.workspaceInitMessage = message
        }
    }

    private var workspaceInitDefaultMessage: String {
        guard let url = ProfileService.workspaceURL(for: workspace.profile) else {
            let problem = ProfileName.problem(with: workspace.profile) ?? .empty
            return ProfileService.UnusableReason.unsupportedName(problem).explanation
        }
        let config = url.appendingPathComponent("config.yaml")
        if FileManager.default.fileExists(atPath: url.path) {
            return L("\(config.path) is missing. Initialize it to seed config.yaml and helper folders.")
        }
        return L("\(url.path) does not exist yet. Initialize it to seed config.yaml and helper folders.")
    }

    private var liveWorkspaceState: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Live Workspace"))
                    Spacer()
                    Pill(text: workspace.profile, tone: .gold)
                }

                HStack(spacing: 12) {
                    liveStateTile(
                        label: "jamf-cli",
                        value: workspace.jamfCLIVersion ?? L("Missing"),
                        sub: workspace.jamfCLIPath ?? L("Not found"),
                        ok: workspace.jamfCLIPath != nil
                    )
                    liveStateTile(
                        label: L("Trend summaries"),
                        value: "\(trendStore.filteredSummaries.count)",
                        sub: WorkspaceRootStore.displayPath(profile: workspace.profile) + "/",
                        ok: !trendStore.filteredSummaries.isEmpty
                    )
                }

                if trendStore.filteredSummaries.isEmpty {
                    Divider().background(Theme.Colors.hairline)
                    Text("No cached tenant summaries are available for this profile yet.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private func liveStateTile(label: String, value: String, sub: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Kicker(text: label, tone: ok ? .teal : .muted)
            Text(value)
                .font(Theme.Fonts.serif(summaryKPISize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .lineLimit(2)
            Mono(text: sub, size: 10.5, color: Theme.Text.tertiary(contrast))
                .lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(ok ? Theme.Colors.hairlineStrong : Theme.Colors.warn.opacity(0.45), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The demo fleet's departments, counted rather than claimed.
    private static let demoDepartmentCount = Set(DemoData.fleetMacs.map(\.department)).count

    private var headerKicker: String {
        // The demo's snapshot is its daily collect, which finished at 06:01.
        if workspace.demoMode { return L("Snapshot · Apr 25, 2026 · 06:01") }
        return L("Snapshot · \(trendStore.filteredSummaries.last?.date ?? L("No Data"))")
    }

    private var headerSubtitle: String {
        // The default is a whole string: French starts both "Compliance Benchmark" and
        // "%@ baseline" with "Référentiel", so nesting them repeated the word.
        let baseline = workspace.complianceBenchmarkLabel.map { L("\($0) baseline") }
            ?? L("Compliance Benchmark baseline")
        if workspace.demoMode {
            return L("\(DemoData.totalDevices) Macs across \(Self.demoDepartmentCount) departments · \(baseline)")
        }
        // No summary yet: no count to give, rather than "0 Macs".
        guard let latest = trendStore.filteredSummaries.last else { return baseline }
        if workspace.environmentComposition == .mobileOnly {
            // No Macs, so no compliance baseline either.
            guard let mobile = latest.mobileDeviceCount ?? latest.mobile?.managed else {
                return L("Mobile devices")
            }
            return mobile == 1 ? L("\(mobile) mobile device") : L("\(mobile) mobile devices")
        }
        let macs = latest.totalDevices
        return macs == 1 ? L("\(macs) Mac · \(baseline)") : L("\(macs) Macs · \(baseline)")
    }

    private var header: some View {
        PageHeader(
            kicker: headerKicker,
            title: L("\(workspace.org.name) Fleet Overview"),
            subtitle: headerSubtitle,
            // The demo dataset is frozen on purpose; an age warning on it is noise.
            lastModified: workspace.demoMode ? nil : trendStore.filteredSummaries.last?.parsedDate
        ) {
            HStack(spacing: 8) {
                PNPButton(title: L("Customize"), icon: "slider.horizontal.3") {
                    showCustomize = true
                }
                .help("Choose the Overview's sections and score cards, and their order.")
                PNPButton(title: L("Refresh"), icon: "arrow.clockwise") {
                    workspace.reloadFromDisk()
                    Task {
                        // Off-main scan so the explicit Refresh doesn't freeze
                        // the UI; picks up any newly-written summaries.
                        await loadTrendsOffMain()
                        await loadLiveSectionsOffMain()
                        await reloadChecklist()
                    }
                }
                .help("Reload workspace state and trend snapshots from disk. Doesn't run jamf-cli.")
                PNPButton(
                    title: isRunning ? L("Running…") : L("Generate Report"),
                    icon: isRunning ? "hourglass" : "play.fill",
                    style: .gold
                ) {
                    guard !isRunning else { return }
                    Task { await runGenerate() }
                }
                // Generating runs jamf-cli against the selected profile; in demo
                // mode that is the fictional meridian-prod, so it would create a
                // real workspace for it.
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? L("Demo data is fixed. Generating a report needs a live profile.")
                      : L("Collect if the data is stale, then build this profile's report."))
            }
        }
    }

    private func runGenerate() async {
        guard !workspace.demoMode else { return }
        guard ProfileService.isValid(workspace.profile) else {
            workspace.toast = Toast(message: L("Invalid profile name — generate aborted"), style: .danger)
            return
        }

        let profile = workspace.profile
        guard workspace.beginReportRun(for: profile) else { return }

        isRunning = true
        defer {
            workspace.clearRunInProgress(for: profile)
            isRunning = false
        }

        let freshnessDecision = await Task.detached(priority: .utility) {
            SnapshotFreshness.evaluate(profile: profile)
        }.value

        let shouldSkipCollect: Bool
        switch freshnessDecision {
        case .fresh:
            shouldSkipCollect = true
        case .stale, .noSnapshots:
            shouldSkipCollect = false
        }

        if shouldSkipCollect {
            workspace.globalStatus = "generate from cached snapshots · \(profile)"
        } else {
            workspace.globalStatus = "collect + generate · \(profile)"
        }

        // Status-bar race guard — see AuditView.runAudit comment.
        do {
            // Opt-in audit-before-generate (v2.2.0): refresh Health Audit data
            // so audit-derived workbook content reflects this run, not the
            // last manual audit. Failures warn and continue — a stale audit
            // is preferable to no report.
            if includeAuditInGenerate && !workspace.demoMode {
                workspace.globalStatus = "health audit · \(profile)"
                do {
                    _ = try await bridge.audit(profile: profile, category: nil) { [weak workspace] line in
                        Task { @MainActor in
                            guard let workspace, self.isRunning else { return }
                            workspace.globalStatus = line.text
                        }
                    }
                } catch {
                    AppLogger.cli.warning(
                        "Pre-generate audit failed; continuing with cached audit data: \(error.localizedDescription, privacy: .private)"
                    )
                }
            }

            // F3: GUI-only AI executive narrative, time-boxed (nil = section omitted). Both
            // branches ask the same way; the collect branch asks after its collect, so the
            // paragraph describes the snapshots the report is built from.
            let makeNarrative: () async -> String? = {
                if workspace.demoMode { return nil }
                return await ReportNarrative.makeForGUIGenerate(profile: profile)
            }

            let exit: Int32
            if shouldSkipCollect {
                // Emit a durable-intent message through the live log channel so the
                // skip reason is visible in globalStatus and any log viewer that reads
                // this stream. True Runs-log durability (writing to automation/logs/)
                // requires CLIBridge-side emit, which is outside this change's scope.
                let skipMessage: String
                if case .fresh(let ageMinutes) = freshnessDecision {
                    skipMessage = "[info] snapshots are fresh (\(ageMinutes)m old) — skipped collect;"
                        + " Trends will not gain a new data point this run"
                } else {
                    skipMessage = "[info] snapshots are fresh — skipped collect"
                }
                await MainActor.run { workspace.globalStatus = skipMessage }
                AppLogger.cli.info("\(skipMessage, privacy: .private)")

                // The report is built from snapshots a collect would replace, so it holds
                // the lock from the narrative on, as `collectThenGenerate` does.
                exit = try await CLIBridge.holdingGenerate {
                    let narrative = await makeNarrative()
                    return try await bridge.generate(
                        profile: profile, aiNarrative: narrative
                    ) { [weak workspace] line in
                        Task { @MainActor in
                            guard let workspace, self.isRunning else { return }
                            if let parsed = GenerateSheetState.parseSHA256LogLine(line.text) {
                                self.generatedHashes[parsed.filename] = parsed.hash
                            }
                            workspace.globalStatus = line.text
                        }
                    }
                }
            } else {
                exit = try await bridge.collectThenGenerate(
                    profile: profile, narrative: makeNarrative
                ) { [weak workspace] line in
                    Task { @MainActor in
                        guard let workspace, self.isRunning else { return }
                        // PR-15: capture T-13 SHA-256 fingerprints from the live log
                        // so the success toast surfaces the same artifact-hash
                        // provenance the Generate sheet shows. Same `[ok] sha256:
                        // <64hex> <basename>` sentinel; parser reused from
                        // GenerateSheetState to avoid drift.
                        if let parsed = GenerateSheetState.parseSHA256LogLine(line.text) {
                            self.generatedHashes[parsed.filename] = parsed.hash
                        }
                        workspace.globalStatus = line.text
                    }
                }
            }
            workspace.globalStatus = nil

            if exit == 0 {
                let suffix = firstFingerprintSummary()
                let message = suffix.isEmpty
                    ? L("Report generated successfully")
                    : L("Report generated · \(suffix)")
                workspace.toast = Toast(message: message, style: .success)
                workspace.reloadFromDisk()
                generatedHashes.removeAll()
                await loadTrendsOffMain()
                await loadLiveSectionsOffMain()
                // A generated report completes the checklist's last step — re-derive
                // it so the card ticks "Generate a report" and auto-hides.
                await reloadChecklist()
            } else {
                workspace.toast = Toast(message: L("Generate failed · exit \(exit)"), style: .danger)
                generatedHashes.removeAll()
            }
        } catch {
            workspace.globalStatus = nil
            // The bridge logs a refusal itself, as a notice.
            if !CLIBridgeError.isCollectRefusal(error) {
                AppLogger.cli.error("collectThenGenerate failed: \(error, privacy: .private)")
            }
            workspace.toast = Self.generateFailureToast(error)
            generatedHashes.removeAll()
        }
    }

    /// A scheduled run holding the tick lock, or another collect running, is a refusal, shown
    /// as information.
    nonisolated static func generateFailureToast(_ error: Error) -> Toast {
        WorkspaceStore.collectFailureToast(error, operation: L("Generate"))
    }

    /// Format the first artifact's 12-char short fingerprint for the toast.
    /// Empty when no `[ok] sha256:` lines were captured (e.g., legacy engine
    /// path or an engine that doesn't emit the T-13 sentinel).
    /// The workbook's fingerprint when there is one: with `html.with_workbook` on, the HTML
    /// report's is in the dictionary too, and `first` would pick either.
    private func firstFingerprintSummary() -> String {
        let workbook = generatedHashes.first { $0.key.hasSuffix(".xlsx") }
        guard let first = workbook ?? generatedHashes.first else { return "" }
        let short = String(first.value.prefix(12))
        return L("sha256: \(short)…")
    }

    // MARK: - Layout

    /// Visible sections that exist in this mode: the AI card needs macOS 27 and
    /// a live profile, and Workspace Status describes a real workspace.
    private var renderedSections: [OverviewSection] {
        let composition = workspace.environmentComposition
        return workspace.overviewLayout.visible.filter { section in
            guard section.availability(
                in: composition, hasJamfPro: workspace.environmentProducts.has(.jamfPro)
            ).isShown else { return false }
            switch section {
            case .aiInsight: return AIInsightCard.isOffered(demoMode: workspace.demoMode)
            case .workspaceStatus: return !workspace.demoMode
            default: return true
            }
        }
    }

    /// Two adjacent half-width sections share a row, but only when both have
    /// content: a notice is a thin full-width line.
    private var sectionRows: [[OverviewSection]] {
        OverviewLayout.rows(renderedSections) { section in
            section.isHalfWidth && unavailableReason(section) == nil
        }
    }

    /// A pair too wide for the page stacks: side by side at the minimum width, the macOS
    /// legend and the rule bars were squeezed to nothing. Side by side, the row is as
    /// tall as its taller card and both cards fill it, so their bottoms line up.
    @ViewBuilder
    private func sectionRow(_ row: [OverviewSection]) -> some View {
        if row.count == 2 {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    sectionView(row[0]).frame(maxWidth: .infinity, maxHeight: .infinity)
                    sectionView(row[1]).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 20) {
                    sectionView(row[0])
                    sectionView(row[1])
                }
            }
        } else if let section = row.first {
            sectionView(section)
        }
    }

    @ViewBuilder
    private func sectionView(_ section: OverviewSection) -> some View {
        if isLoadingLive(section) {
            loadingNotice(section)
        } else if let why = unavailableReason(section) {
            unavailableNotice(section, why)
        } else {
            switch section {
            case .aiInsight: aiInsightCard
            case .changes: changesSection
            case .managedDevices: managedDevicesSection
            case .mobileDevices: mobileDevicesSection
            case .scoreCards: statRow
            case .osDistribution: osDistributionCard
            case .topFailingRules: failingRulesCard
            case .securityAgents: securityAgents
            case .recentActivity: recentActivity
            case .workspaceStatus: liveWorkspaceState
            }
        }
    }

    /// Why a section has nothing to show on this profile; nil when it has.
    /// Demo mode always has content.
    private func unavailableReason(_ section: OverviewSection) -> OverviewUnavailable? {
        if section == .scoreCards {
            if workspace.selectedScoreCards.isEmpty {
                return OverviewUnavailable(reason: L("No score cards are selected."))
            }
            if offeredScoreCards.isEmpty {
                return OverviewUnavailable(
                    reason: L("None of the selected score cards applies here: the security policy does not count its control (Config › Scoring), or this environment has no devices of its type."),
                    remedy: .config)
            }
        }
        guard !workspace.demoMode else { return nil }
        switch section {
        case .managedDevices:
            return trendStore.filteredSummaries.isEmpty
                ? OverviewUnavailable(reason: L("No daily summary yet. A collect writes one."))
                : nil
        case .mobileDevices:
            return mobileSummary == nil
                ? OverviewUnavailable(
                    reason: L("The latest daily summary has no mobile figures yet. A collect writes them."))
                : nil
        case .osDistribution, .topFailingRules, .securityAgents, .recentActivity:
            return liveLoaded ? live.unavailable[section] : nil
        case .changes:
            return overviewChanges == nil
                ? OverviewUnavailable(
                    reason: L("No comparison yet: needs computers collected on two different days."))
                : nil
        case .scoreCards, .aiInsight, .workspaceStatus:
            return nil
        }
    }

    private func isLoadingLive(_ section: OverviewSection) -> Bool {
        !workspace.demoMode && !liveLoaded && OverviewLiveData.sections.contains(section)
    }

    /// A section that cannot fill: what it needs, the screen that fixes it, and
    /// a quick way to hide it for good.
    private func unavailableNotice(
        _ section: OverviewSection, _ why: OverviewUnavailable
    ) -> some View {
        Card(padding: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: section.sfSymbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.Colors.fgMuted)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(section.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Text(why.reason)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if section == .scoreCards {
                    PNPButton(title: L("Customize"), icon: "slider.horizontal.3", size: .sm) {
                        showCustomize = true
                    }
                } else if let tab = why.remedy {
                    PNPButton(title: L("Open \(tab.label)"), icon: tab.sfSymbol, size: .sm) {
                        navigate(to: tab)
                    }
                }
                Button {
                    workspace.overviewLayout.setVisible(section, false)
                } label: {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide \(section.title). Customize brings it back.")
                .accessibilityLabel("Hide \(section.title)")
            }
        }
    }

    private func loadingNotice(_ section: OverviewSection) -> some View {
        Card(padding: 14) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading \(section.title)")
                Text("Loading \(section.title)…")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    // MARK: - Live data

    /// Visible data-driven sections: what the live read covers.
    private var visibleLiveSections: Set<OverviewSection> {
        Set(renderedSections).intersection(OverviewLiveData.sections)
    }

    private var liveTaskID: String {
        let sections = visibleLiveSections.map(\.rawValue).sorted().joined(separator: ",")
        let loaded = workspace.summariesLoaded
        return "\(workspace.profile)|\(workspace.demoMode)|\(loaded)|\(sections)"
    }

    /// Reads the data-driven sections off the main thread, in the calling task:
    /// `.task(id:)` cancels a read whose profile or sections went out of date.
    private func loadLiveSectionsOffMain() async {
        // The summaries say which sections this environment has; reading before they load
        // would start the Mac sections' reads on a mobile-only workspace and then drop them.
        guard !workspace.demoMode, workspace.summariesLoaded else { return }
        let profile = workspace.profile
        let sections = visibleLiveSections
        let data: OverviewLiveData
        do {
            data = try await OverviewLiveDataLoader.load(profile: profile, sections: sections)
        } catch {
            // Only cancellation is thrown; the read that replaced this one paints.
            return
        }
        // A read started before a profile switch or a Customize change must not paint:
        // the refresh paths run in plain Tasks that `.task(id:)` does not cancel.
        guard !Task.isCancelled, profile == workspace.profile, !workspace.demoMode,
              sections == visibleLiveSections else { return }
        live = data
        liveLoaded = true
    }

    // Demo and live share one set of cards; these pick the source.

    private var osRows: [OSDistribution] {
        workspace.demoMode ? DemoData.osDistribution : live.osDistribution
    }

    /// The card's slices: with Settings' grouping on (the default) the small versions become
    /// one grey "Other" slice. The detail view and the versions count keep every version.
    private var osCardRows: [OSDistribution] {
        guard groupsSmallOSVersions else { return osRows }
        let (shown, rest) = OSVersionName.grouped(osRows, version: \.version, count: \.count)
        guard !rest.isEmpty else { return shown }
        return shown + [OSDistribution(
            version: L("Other (\(rest.count) versions)"), count: rest.reduce(0) { $0 + $1.count },
            pct: rest.reduce(0) { $0 + $1.pct }, colorHex: ChartPalette.neutralHex, current: false)]
    }

    /// Percent of Macs on their major's newest release; nil when unknown.
    private var osCurrentShare: Double? {
        guard workspace.demoMode else { return live.osCurrentShare }
        return DemoData.osDistribution.filter(\.current).reduce(0) { $0 + $1.pct }
    }

    private var osDeviceCount: Int {
        workspace.demoMode
            ? DemoData.osDistribution.reduce(0) { $0 + $1.count } : live.osDeviceCount
    }

    private var osVersionCount: Int {
        workspace.demoMode ? DemoData.osDistribution.count : live.osVersionCount
    }

    private var failingRules: [FailingRule] {
        workspace.demoMode ? DemoData.topFailingRules : live.failingRules
    }

    private var failingRuleTotal: Int {
        workspace.demoMode ? DemoData.topFailingRules.count : live.failingRuleCount
    }

    /// `charts.story: annotated`: how much of every failure the rules shown hold.
    private var failingRulesConcentration: String? {
        guard workspace.chartStory.annotates else { return nil }
        let total = workspace.demoMode
            ? DemoData.topFailingRules.reduce(0) { $0 + $1.fails } : live.failingRuleFailures
        return Self.concentrationText(shown: failingRules.prefix(Self.failingRulesShown).map(\.fails),
                                      ruleCount: failingRuleTotal,
                                      totalFailures: total, format: percentFormat)
    }

    /// "The top 5 of 41 failing rules hold 62.0% of all failures."; nil when every rule is
    /// shown, so the share would be all of them.
    nonisolated static func concentrationText(
        shown: [Int], ruleCount: Int, totalFailures: Int, format: PercentFormat
    ) -> String? {
        guard !shown.isEmpty, ruleCount > shown.count, totalFailures > 0 else { return nil }
        let share = Double(shown.reduce(0, +)) / Double(totalFailures) * 100
        return L("The top \(shown.count) of \(ruleCount) failing rules hold \(format.text(share)) of all failures.")
    }

    private var failingRulesLabel: String {
        if !workspace.demoMode, !live.failingRulesLabel.isEmpty { return live.failingRulesLabel }
        return workspace.complianceBenchmarkLabel ?? L("Compliance Benchmark")
    }

    /// The Macs the failing-rules card counted: the demo fleet, or live, the
    /// Macs whose results it read.
    private var failingRulesMacCount: Int {
        workspace.demoMode ? DemoData.totalDevices : live.failingRulesReportingMacs
    }

    private var agents: [SecurityAgent] {
        guard !workspace.demoMode else { return DemoData.securityAgents }
        return OverviewLiveDataLoader.agents(
            live.agents, overFleet: overviewFleetCount, edrAgentName: workspace.edrAgentName,
            edrSeries: trendStore.currentPoints(metric: .edrAgent).map(\.value))
    }

    private var recentRows: [RecentDeviceRow] {
        workspace.demoMode
            ? DemoData.deviceSample.map(RecentDeviceRow.init(demo:))
            : live.recentDevices
    }

    // MARK: - Sections

    /// v2.5 (macOS 27, opt-in): the daily digest as a plain-language insight.
    /// The card hides itself where `AIInsightCard.isOffered` is false and while
    /// `ai.enabled` is off.
    private var aiInsightCard: some View {
        let summaries = trendStore.filteredSummaries
        return AIInsightCard(
            title: L("AI Fleet Insight"),
            idleText: L("Turn today's fleet data into a plain-language summary using on-device intelligence."),
            provenanceText: L("AI-generated from the daily digest — verify against the tiles below."),
            input: summaries.last.map { current in
                Localization.english {
                    .fleet(current: current, previous: summaries.count >= 2
                        ? FleetReportEmitter.priorSummary(summaries, lookbackDays: 1) : nil)
                }
            }
        )
    }

    /// Historical computers-vs-mobile split, straight off the archived daily
    /// summary — Jamf Pro itself has no "how many managed Macs did we have on
    /// <past date>" answer. Demo mode shows the demo fleet and its iPads.
    @ViewBuilder
    private var managedDevicesSection: some View {
        if workspace.demoMode {
            managedDevicesTile(
                computers: DemoData.totalDevices,
                mobile: DemoData.mobileDeviceCount,
                spark: DemoData.totalDevicesTrend
            )
        } else if let latest = trendStore.filteredSummaries.last {
            // A fleet with no Macs plots its mobile devices; the Mac series has no points there.
            let sparkMetric: TrendSeries.Metric = latest.totalDevices > 0
                ? .managedDevices : .mobileManaged
            managedDevicesTile(
                computers: latest.totalDevices,
                mobile: latest.mobileDeviceCount,
                spark: trendStore.values(metric: sparkMetric),
                sparkMetric: sparkMetric
            )
        }
    }

    /// The latest summary's mobile figures; the demo fleet's own in demo mode.
    private var mobileSummary: MobileSummary? {
        workspace.demoMode ? DemoData.mobileSummary : trendStore.filteredSummaries.last?.mobile
    }

    private var overviewChanges: OverviewChanges? {
        workspace.demoMode ? DemoData.overviewChanges
            : trendStore.overviewChanges(format: percentFormat)
    }

    @ViewBuilder
    private var changesSection: some View {
        if let changes = overviewChanges {
            OverviewChangesCard(
                changes: changes,
                today: workspace.demoMode
                    ? changes.day : SummaryJSONParser.dateFormatter.string(from: Date()))
        }
    }

    private var mobileDevicesSection: some View {
        let latest = trendStore.filteredSummaries.last
        let subtitle = workspace.demoMode
            ? L("Demo fleet") : latest.map { L("Daily summary \(FleetInsightInput.safeDate($0.date))") }
                ?? L("Daily summary")
        return Group {
            if let summary = mobileSummary {
                MobileOverviewCard(
                    summary: summary,
                    formFactors: workspace.demoMode
                        ? DemoData.mobileFormFactorCounts : latest?.mobileFormFactorCounts,
                    subtitle: subtitle,
                    onOpen: { navigate(to: .mobileFleet) },
                    onOpenAudit: {
                        navigate(to: .audit, userInfo: [
                            MobileDevicesSection.userInfoKey: MobileDevicesSection.anchorID])
                    })
            }
        }
    }

    /// The computer count with the optional mobile count beside it — the
    /// app's most basic "how big is the fleet" answer.
    private func managedDevicesTile(
        computers: Int, mobile: Int?, spark: [Double],
        sparkMetric: TrendSeries.Metric = .managedDevices
    ) -> some View {
        let total = computers + (mobile ?? 0)
        let computerLabel = (computers == 1 ? L("\(computers) computer") : L("\(computers) computers"))
        // No Macs: the caption names the mobile devices alone, not "0 computers".
        let caption = computers == 0 && mobile != nil
            ? L("\(mobile ?? 0) mobile")
            : mobile.map { L("\(computerLabel) · \($0) mobile") } ?? computerLabel

        return StatTile(
            label: L("Devices"),
            value: "\(total)",
            sub: caption,
            sparkValues: spark,
            sparkColor: Color(hex: sparkMetric.colorHex),
            // The total adds mobile devices, which Computers does not list, so only a fleet
            // with none opens there.
            action: mobile == nil ? { navigate(to: .devices, userInfo: DevicesView.DeviceFilter.all.navigationUserInfo()) } : nil,
            actionHint: L("Opens Computers, every Mac in the latest inventory")
        )
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// The person's chosen score cards. Rows share one height, so a card with
    /// a caption, or one with no data yet, no longer knocks its neighbours'
    /// tops out of line.
    private var statRow: some View {
        EqualHeightTileGrid(minTileWidth: 220) {
            ForEach(offeredScoreCards) { metric in
                let hasData = !metricValues(metric).isEmpty
                let isDanger = hasData && Self.tileIsDanger(
                    metric: metric, values: metricValues(metric),
                    comparable: scoreCardComparable(metric), format: percentFormat)
                Button {
                    drill = .metric(metric.rawValue)
                } label: {
                    scoreCard(for: metric)
                        .modifier(StatTileHealthModifier(isDanger: isDanger))
                        .drillDownChrome()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(metricDetailTitle(metric)) details")
                // With no value, the hover says what the card needs instead.
                .help(hasData
                      ? "Open \(metricDetailTitle(metric)) details" : metric.dataRequirement)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The selection without the cards the security policy or the environment's device types
    /// leave out (on a mobile-only environment with none left, the mobile defaults). The stored
    /// selection is not edited, so a card returns with its control or its devices.
    private var offeredScoreCards: [TrendSeries.Metric] { workspace.shownScoreCards }

    /// Two figures on different definitions (the score's basis, proxy against benchmark
    /// compliance, the patch basis) have no change between them.
    private func scoreCardComparable(_ metric: TrendSeries.Metric) -> Bool {
        workspace.demoMode || trendStore.latestValuesComparable(metric: metric)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// "Aug 20" — short by design; the tile caption has little room and the
    /// year is only ambiguous for comparisons more than a year stale, which
    /// the freshness banner already flags.
    private static var comparisonDateFormatter: DateFormatter {
        {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.setLocalizedDateFormatFromTemplate(L("MMMd"))
            return f
        }()
    }

    private func scoreCard(for metric: TrendSeries.Metric) -> some View {
        // points(), not values(): the delta compares the two most recent
        // samples, and the tile has to name WHICH day the older one is. That
        // date is per-metric, not global — points() compactMaps away days where
        // this metric was unmeasured, so Active Devices can be comparing
        // against a different day than FileVault in the same render.
        let points: [TrendPoint] = workspace.demoMode ? [] : trendStore.currentPoints(metric: metric)
        let values: [Double] = workspace.demoMode ?
            (DemoData.trends(for: workspace.profile)[metric] ?? []) :
            points.map(\.value)
        let comparisonDate: Date? = points.count >= 2 ? points[points.count - 2].date : nil

        let lastValue = values.last
        let current = lastValue ?? 0
        let prev = values.count > 1 ? values[values.count - 2] : current
        let comparable = scoreCardComparable(metric)
        let diff = comparable ? current - prev : 0

        let valueStr: String = {
            guard let val = lastValue else { return "--" }
            if metric.unit == "%" {
                return percentFormat.text(val)
            } else {
                return "\(Int(val))"
            }
        }()

        let deltaStr: String = {
            guard lastValue != nil, values.count >= 2 else { return L("No Data") }
            guard comparable else { return L("Not comparable") }
            let absDiff = abs(diff)
            // A change that rounds to nothing reads "±0", as the Trends pills do.
            if metric.unit == "%" {
                let shown = percentFormat.roundedChange(
                    percentFormat.rounded(current) - percentFormat.rounded(prev))
                guard shown != 0 else { return "±0" }
                return "\(shown > 0 ? "+" : "−")\(percentFormat.changeNumberText(abs(shown)))pp"
            } else {
                guard absDiff.rounded() != 0 else { return "±0" }
                return "\(diff > 0 ? "+" : "−")\(Int(absDiff.rounded()))"
            }
        }()

        let trend = Self.tileTrend(metric: metric, previous: prev, current: current,
                                   comparable: comparable && lastValue != nil,
                                   format: percentFormat)

        // DRAFT — needs visual verification. Two captions share this line:
        // the Active Devices clarification (redefined 2.6 to exclude stale
        // devices, so it is not the same count as Managed Devices), and the
        // delta's comparison date.
        //
        // The date is spelled out rather than described as "week over week"
        // because the comparison is against the previous COLLECT, not a fixed
        // period: a missed run makes the gap days or weeks, and the Trends
        // range the operator picked does not change which day it lands on.
        // Naming the day is both shorter and true.
        //
        // A card with no value says so rather than showing a bare "--".
        let subText: String? = {
            guard lastValue != nil else { return L("Not reported by this profile") }
            var parts: [String] = []
            if metric == .activeDevices {
                parts.append(workspace.configState.staleRule.checkedInLabel(shortUnit: true))
            }
            if values.count >= 2, let comparisonDate {
                parts.append(L("vs \(Self.comparisonDateFormatter.string(from: comparisonDate))"))
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        let title = metricDetailTitle(metric)
        return StatTile(
            label: title,
            value: valueStr,
            sub: subText,
            delta: values.count >= 2 ? deltaStr : nil,
            deltaTrend: trend,
            sparkValues: values,
            sparkColor: Color(hex: metric.colorHex),
            fillsHeight: true,
            // Two lines hold "Security Score (Weighted)" or "CrowdStrike Falcon
            // Installed" at 220 pt and the default text size; the row shares its
            // tallest tile's height, so a wrapped title stays aligned. The compliance
            // title is the operator's baseline label, often one long audit-plist file name
            // with no break to wrap at; it takes one line so its figure stays level with
            // its neighbours, and the tooltip carries the whole name.
            labelLineLimit: Self.scoreCardLabelLineLimit(for: metric),
            // A share or score plots on 0-100, so a small move stays small.
            sparkDomain: metric.unit == "%" ? 0...100 : nil
        )
        .help(title)
        // The label can be an operator-configured string (compliance baseline
        // name, EDR agent name) with no length guarantee — in the field these
        // are sometimes a raw audit-plist filename — so past two lines it elides
        // rather than growing the row. The caption keeps to one line.
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// The tile's good/bad verdict, from the same rule as the Trends hero (`TrendChange`,
    /// `Metric.polarity`): a metric with no good direction, or no comparison, is flat.
    static func tileTrend(
        metric: TrendSeries.Metric, previous: Double, current: Double, comparable: Bool,
        format: PercentFormat
    ) -> StatTile.Trend {
        guard comparable else { return .flat }
        switch TrendChange(metric: metric, first: previous, last: current, format: format).verdict {
        case .better: return .up
        case .worse: return .down
        case .neutral: return .flat
        }
    }

    /// The red chrome around a card follows the tile's verdict (`tileTrend`), so the border
    /// and the delta colour never disagree. Not limited to Stale: a rising Stale count is
    /// as much "worse" as a rising mobile stale or jailbroken count.
    static func tileIsDanger(
        metric: TrendSeries.Metric, values: [Double], comparable: Bool, format: PercentFormat
    ) -> Bool {
        guard let current = values.last else { return false }
        let previous = values.count > 1 ? values[values.count - 2] : current
        return tileTrend(metric: metric, previous: previous, current: current,
                         comparable: comparable, format: format) == .down
    }

    /// Lines a score card's title may take: two for the fixed titles, one for the compliance
    /// card, whose title is whatever the operator named the baseline.
    static func scoreCardLabelLineLimit(for metric: TrendSeries.Metric) -> Int {
        metric == .compliance ? 1 : 2
    }

    // MARK: macOS distribution + Top failing rules

    /// Room a card header leaves at its trailing edge for the hover chevron `drillDownChrome`
    /// draws there (a 26 pt disc 10 pt in, less the card's 18 pt padding).
    private static let drillChevronRoom: CGFloat = 20

    /// Macs per macOS version. Live, from the inventory summary every collect
    /// writes; "current" is judged against the SOFA feed, the same way the On
    /// Current macOS score card is.
    private var osDistributionCard: some View {
        Button {
            drill = .osDistribution
        } label: {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        SectionHeader(title: L("macOS Distribution"))
                        Spacer()
                        Pill(text: L("\(osVersionCount) versions"), tone: .muted)
                    }
                    .padding(.trailing, Self.drillChevronRoom)
                    HStack(alignment: .center, spacing: 18) {
                        donut
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(osCardRows) { o in
                                HStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                                        .fill(Color(hex: o.colorHex))
                                        .frame(width: 8, height: 8)
                                    Text(o.version)
                                        .font(.footnote)
                                        .foregroundStyle(o.current
                                            ? Theme.Colors.fg : Theme.Text.tertiary(contrast))
                                    Spacer(minLength: 0)
                                    Mono(text: "\(o.count)")
                                    Text(percentFormat.text(o.pct))
                                        .font(Theme.Fonts.mono(11, weight: .semibold))
                                        .foregroundStyle(Theme.Colors.fg)
                                        .frame(minWidth: 44, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
                // Fills the height a side-by-side pair offers; stacked, it is its own.
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .drillDownChrome()
        }
        .buttonStyle(.plain)
        .help("Open macOS distribution details")
    }

    /// Rules failing on the most Macs. Live, from Compliance Benchmarks on a
    /// Platform API profile, or from the failures-list extension attribute.
    private var failingRulesCard: some View {
        Button {
            drill = .failingRules
        } label: {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            SectionHeader(title: L("Top Failing Rules"))
                            Text(failingRulesSubtitle(
                                baseline: failingRulesLabel, macsWithResults: failingRulesMacCount))
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        Spacer()
                        Pill(text: L("View all \(failingRuleTotal)"), tone: .gold)
                    }
                    .padding(.trailing, Self.drillChevronRoom)
                    if let concentration = failingRulesConcentration {
                        Text(concentration)
                            .font(.callout)
                            .foregroundStyle(Theme.Colors.fg2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if failingRules.isEmpty {
                        Text("No rule is failing on any Mac that reported results.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else {
                        failingRulesBars
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .drillDownChrome()
        }
        .buttonStyle(.plain)
        .help("Open failing rule details")
    }

    /// Centre label: the share on a current release, or — with no SOFA feed
    /// to judge currency — how many Macs the chart covers.
    private var donut: some View {
        let share = osCurrentShare
        let centre = share.map { percentFormat.text($0) } ?? "\(osDeviceCount)"
        let summary = share.map {
            L("macOS distribution donut chart: \(percentFormat.numberText($0)) percent of Macs are on the newest release of their macOS version")
        } ?? L("macOS distribution donut chart: \(osDeviceCount) Macs")
        return Chart(osCardRows) { o in
            SectorMark(
                angle: .value("Devices", o.pct),
                innerRadius: .ratio(0.62),
                outerRadius: .ratio(0.95),
                angularInset: 1.2
            )
            .foregroundStyle(Color(hex: o.colorHex))
        }
        .chartLegend(.hidden)
        .frame(width: 160, height: 160)
        .accessibilityLabel(summary)
        .overlay(
            VStack(spacing: 2) {
                Text(centre)
                    .font(Theme.Fonts.serif(deviceCountSize, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                Kicker(text: share == nil ? L("Macs") : L("On Current"))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    // The hole is about 99 pt across and narrower below its centre, where this
                    // sits: a long translation wraps instead of crossing the ring.
                    .frame(maxWidth: 84)
            }
            .accessibilityHidden(true)
        )
        .accessibilityChartDescriptor(SectorChartDescriptor(
            title: L("macOS Distribution"),
            unit: "%",
            slices: osRows.map { .init(label: $0.version, value: $0.pct) },
            percentFormat: percentFormat
        ))
    }

    /// Lines a failing rule's ID may take. An ID is one unbroken token, so two lines split it
    /// mid-word; at ordinary sizes it takes one and is cut in the middle (its tooltip has the
    /// whole ID). At accessibility sizes it may wrap, as #118 let this card's labels reflow
    /// rather than clip.
    static func failingRuleLineLimit(for size: DynamicTypeSize) -> Int {
        size.isAccessibilitySize ? 2 : 1
    }

    /// The bars the card draws; the concentration line counts the same rules.
    private static let failingRulesShown = 6

    private var failingRulesBars: some View {
        let rules = failingRules.prefix(Self.failingRulesShown)
        let maxFails = rules.map(\.fails).max() ?? 1
        return VStack(spacing: 8) {
            ForEach(Array(rules)) { r in
                HStack(spacing: 8) {
                    Text(r.ruleID)
                        .font(Theme.Fonts.mono(11.5))
                        .foregroundStyle(Theme.Colors.fg2)
                        .frame(minWidth: 260, alignment: .leading)
                        .lineLimit(Self.failingRuleLineLimit(for: dynamicTypeSize))
                        .truncationMode(.middle)
                        .help(r.ruleID)
                    GeometryReader { geo in
                        let w = CGFloat(r.fails) / CGFloat(maxFails) * geo.size.width
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(nsColor: NSColor.alternatingContentBackgroundColors[1]))
                                .frame(height: 10)
                            Capsule().fill(Theme.Colors.gold).frame(width: w, height: 10)
                        }
                    }
                    .frame(height: 10)
                    Text("\(r.fails)")
                        .font(Theme.Fonts.mono(11.5, weight: .semibold))
                        .foregroundStyle(Theme.Colors.fg)
                        .frame(minWidth: 36, alignment: .trailing)
                }
            }
        }
    }

    // MARK: Security agents

    /// Coverage per agent listed under security_agents. Live, from the
    /// extension-attribute results; the grid wraps instead of squeezing five
    /// cards into a narrow window, and its rows share one height so a card
    /// with a "not installed" line no longer sits taller than the rest.
    private var securityAgents: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Security Agents"))
                    Spacer()
                    Kicker(text: L("\(agents.count) tracked"))
                }
                EqualHeightTileGrid(minTileWidth: 160, spacing: 10) {
                    ForEach(agents) { a in
                        Button {
                            drill = .securityAgent(a.name)
                        } label: {
                            agentCard(a)
                                .drillDownChrome()
                        }
                        .buttonStyle(.plain)
                        .help("Open \(a.name) details")
                    }
                }
                if !workspace.demoMode, !live.agentsWithoutValues.isEmpty {
                    Text("No values collected for \(live.agentsWithoutValues.joined(separator: ", ")). Check that each column matches its extension attribute in Config.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func agentCard(_ a: SecurityAgent) -> some View {
        AgentCardView(agent: a, fleetCount: overviewFleetCount)
    }

    // MARK: Recent activity table

    /// The Macs that checked in most recently. Live, from the device
    /// inventory; a value the inventory does not carry shows "—", not a guess.
    private var recentActivity: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack {
                    SectionHeader(title: L("Recent Activity"))
                    Spacer()
                    Pill(text: recentCountLabel, tone: .muted)
                    Button {
                        drill = .recentActivity
                    } label: {
                        Text("View all")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.Colors.fg)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
                Divider().background(Theme.Colors.hairlineStrong)
                recentTable(minHeight: 260)
            }
        }
    }

    private var recentCountLabel: String {
        let fleet = workspace.demoMode ? DemoData.totalDevices : overviewFleetCount
        return fleet > 0 ? L("\(recentRows.count) of \(fleet)") : (recentRows.count == 1 ? L("\(recentRows.count) Mac") : L("\(recentRows.count) Macs"))
    }

    /// Shared by the card and its drill-down.
    private func recentTable(minHeight: CGFloat) -> some View {
        let rows = recentRows
        return Table(rows, selection: $activitySelection) {
            // Ideals equal the minimums: the table sizes to their sum and shares any spare
            // width out, so a larger ideal only made it scroll sideways in a narrow card.
            TableColumn("Device") { d in
                Text(Self.shownOrDash(d.name)).font(.callout.weight(.semibold)).lineLimit(1)
            }
            .width(min: 90, ideal: 90)
            TableColumn("Serial") { d in Mono(text: Self.shownOrDash(d.serial)) }
                .width(min: 80, ideal: 80)
            TableColumn("macOS") { d in Mono(text: Self.shownOrDash(d.os)) }
                .width(min: 48, ideal: 48)
            TableColumn("User") { d in
                Text(Self.shownOrDash(d.user)).font(.footnote).foregroundStyle(.cellSecondary)
                    .lineLimit(1)
            }
            .width(min: 70, ideal: 70)
            TableColumn("Department") { d in Text(d.department ?? "—").font(.footnote) }
                .width(min: 50, ideal: 50)
            TableColumn("FV") { d in fileVaultMark(d.fileVault) }
                .width(28)
            TableColumn("Failed Rules") { d in failurePill(d.failedRules) }
                .width(min: 40, ideal: 40)
            TableColumn("Last Seen") { d in
                Mono(text: Self.shownOrDash(d.lastSeen),
                     color: d.isStale ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
            }
            .width(min: 60, ideal: 60)
        }
        .frame(minHeight: minHeight)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: RecentDeviceRow.ID.self) { selection in
            if let id = selection.first, let device = rows.first(where: { $0.id == id }) {
                Button("Copy Serial Number") {
                    SystemActions.copyToClipboard(device.serial)
                }
                Button("Copy User") {
                    SystemActions.copyToClipboard(device.user)
                }
                if let jamfID = device.numericJamfID,
                   let url = workspace.consoleURL(forComputerID: jamfID) {
                    Button("Open in Jamf Pro") {
                        SystemActions.open(url)
                    }
                }
            }
        }
    }

    /// A dash for a value the inventory does not carry, so no cell reads blank.
    private static func shownOrDash(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces).isEmpty ? "—" : value
    }

    @ViewBuilder
    private func fileVaultMark(_ enabled: Bool?) -> some View {
        if let enabled {
            Image(systemName: enabled ? "checkmark" : "xmark")
                .foregroundStyle(enabled ? Theme.Colors.ok : Theme.Colors.danger)
                .font(.system(size: 11, weight: .bold))
                .accessibilityLabel(enabled ? L("FileVault on") : L("FileVault off"))
        } else {
            Mono(text: "—")
                .accessibilityLabel("FileVault state unknown")
        }
    }

    @ViewBuilder
    private func failurePill(_ count: Int?) -> some View {
        if let count {
            switch count {
            case 0:        Pill(text: L("PASS"), tone: .teal)
            case 1...10:   Pill(text: "\(count)", tone: .muted)
            case 11...30:  Pill(text: "\(count)", tone: .warn)
            default:       Pill(text: "\(count)", tone: .danger)
            }
        } else {
            Mono(text: "—")
                .accessibilityLabel("Failed rules not reported")
        }
    }

    @ViewBuilder
    private func overviewDetail(_ destination: OverviewDrillDown) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch destination {
                case .metric(let raw):
                    if let metric = TrendSeries.Metric(rawValue: raw) {
                        metricDetail(metric)
                    }
                case .osDistribution:
                    osDistributionDetail
                case .failingRules:
                    failingRulesDetail
                case .securityAgent(let name):
                    if let agent = agents.first(where: { $0.name == name }) {
                        securityAgentDetail(agent)
                    }
                case .recentActivity:
                    recentActivityDetail
                }
            }
            .padding(EdgeInsets(top: Theme.Metrics.pagePadTop,
                                leading: Theme.Metrics.pagePadH,
                                bottom: Theme.Metrics.pagePadBottom,
                                trailing: Theme.Metrics.pagePadH))
        }
        .background(Theme.Colors.winBG)
        // Esc pops the drill-down. Hidden zero-size button with .cancelAction
        // is the canonical SwiftUI pattern — system back-chevron doesn't expose
        // a keyboard-shortcut surface, so we add our own.
        .background {
            Button("", action: popDrillDown)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    private func metricDetail(_ metric: TrendSeries.Metric) -> some View {
        let values = metricValues(metric)
        let dates = workspace.demoMode ? [] : trendStore.currentPoints(metric: metric).map(\.date)
        let current = values.last ?? 0
        let first = values.first ?? current
        // A share's change is taken between the figures as printed, as on the tiles.
        let shown = metric.unit == "%" ? values.map(percentFormat.rounded) : values
        let figures = MetricDetailFigures.make(
            values: shown,
            comparable: (workspace.demoMode ? values : trendStore.comparableValues(metric: metric))
                .map { metric.unit == "%" ? percentFormat.rounded($0) : $0 },
            value: { metricValueLabel($0, metric: metric) },
            delta: { metricDeltaLabel($0, metric: metric) })
        // Same reasoning as the Overview tiles: name the day rather than imply
        // a fixed cadence. "Previous" alone gave no way to tell yesterday from
        // three weeks ago after a run of missed collects.
        let previousLabel = dates.count > 1
            ? Self.comparisonDateFormatter.string(from: dates[dates.count - 2])
            : nil
        return VStack(alignment: .leading, spacing: 16) {
            PageHeader(
                kicker: metricDetailTitle(metric),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: metricDetailTitle(metric),
                subtitle: MetricDetailFigures.summaryCount(
                    values.count,
                    of: workspace.demoMode ? nil : trendStore.filteredSummaries.count)
                    + " · \(workspace.profile)"
            )
            // DRAFT — needs visual verification at PageScaffold.minSupportedWidth; same fix as
            // the security-agent drill-down: one height for the row.
            EqualHeightTileGrid(minTileWidth: 180, spacing: 12) {
                StatTile(label: L("Current"), value: figures.current, fillsHeight: true)
                StatTile(label: L("Previous"), value: figures.previous, sub: previousLabel,
                         fillsHeight: true)
                StatTile(label: L("Change"), value: figures.change,
                         sub: figures.hasChange
                            ? previousLabel.map { L("vs \($0)") } ?? L("vs the previous snapshot")
                            : nil,
                         fillsHeight: true)
            }
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: L("Snapshot Values"))
                    if values.isEmpty {
                        Text("No data yet: no trend summary has a value for this metric.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else {
                        Sparkline(
                            values: values, color: Color(hex: metric.colorHex),
                            domain: metric.unit == "%" ? 0...100 : nil
                        )
                        .frame(height: 90)
                        HStack {
                            Mono(text: L("First \(metricValueLabel(first, metric: metric))"))
                            Spacer()
                            Mono(text: L("Latest \(metricValueLabel(current, metric: metric))"),
                                 color: Theme.Colors.goldBright)
                        }
                    }
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        detailHint(for: metric)
                        Spacer()
                        ForEach(Self.relatedDestinations(for: metric)) { destination in
                            PNPButton(
                                title: destination.title, icon: destination.tab.sfSymbol, size: .sm
                            ) {
                                navigate(to: destination.tab, userInfo: destination.userInfo)
                            }
                            .help(destination.help)
                        }
                    }
                }
            }
        }
    }

    private var osDistributionDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(
                kicker: L("macOS Distribution"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: L("macOS Distribution"),
                subtitle: L("\(osDeviceCount) devices across \(osVersionCount) versions")
            )
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(osRows) { item in
                        detailProgressRow(
                            label: item.version,
                            value: item.pct,
                            trailing: "\(item.count) · \(percentFormat.text(item.pct))",
                            color: Color(hex: item.colorHex)
                        )
                    }
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Text("Computers lists every Mac; its macOS card filters the table by version.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                        Spacer()
                        PNPButton(title: L("Open all Computers"), icon: Tab.devices.sfSymbol, size: .sm) {
                            navigate(to: .devices)
                        }
                    }
                }
            }
        }
    }

    private var failingRulesDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(
                kicker: L("Top Failing Rules"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: L("Top Failing Rules"),
                subtitle: L("\(failingRulesLabel) · highest failure counts")
            )
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(failingRules) { rule in
                        detailProgressRow(
                            label: rule.ruleID,
                            value: Double(rule.fails),
                            maxValue: Double(failingRules.map(\.fails).max() ?? 1),
                            trailing: rule.fails == 1 ? L("\(rule.fails) device") : L("\(rule.fails) devices"),
                            color: Theme.Colors.gold
                        )
                    }
                    if failingRuleTotal > failingRules.count {
                        Text("Showing the \(failingRules.count) rules failing on the most Macs, of \(failingRuleTotal) failing in all.")
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Text("Open Health Audit for finding context and remediation guidance.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                        Spacer()
                        PNPButton(title: L("Open Health Audit"), icon: Tab.audit.sfSymbol, size: .sm) {
                            navigate(to: .audit)
                        }
                    }
                }
            }
        }
    }

    private func securityAgentDetail(_ agent: SecurityAgent) -> some View {
        let fleet = overviewFleetCount
        return VStack(alignment: .leading, spacing: 16) {
            PageHeader(
                kicker: agent.name,
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: agent.name,
                subtitle: L("\(agent.installed) installed · mapped from \(agent.column)")
            )
            // DRAFT — needs visual verification at PageScaffold.minSupportedWidth. An HStack
            // left the tile without a caption shorter than its neighbour; the grid gives
            // the row one height, three across at the minimum width (3 x 180 + 2 x 12).
            EqualHeightTileGrid(minTileWidth: 180, spacing: 12) {
                StatTile(label: L("Coverage"), value: percentFormat.text(agent.pct),
                         fillsHeight: true)
                StatTile(label: L("Installed"), value: "\(agent.installed)",
                         sub: fleet > 0 ? L("of \(fleet) Macs") : L("Macs"),
                         fillsHeight: true)
                if let trend = agent.trend {
                    StatTile(label: L("Trend"), value: LShown(trend.rawValue.capitalized),
                             sub: L("vs the previous snapshot"), fillsHeight: true)
                }
            }
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    detailProgressRow(
                        label: agent.name,
                        value: agent.pct,
                        trailing: percentFormat.text(agent.pct),
                        color: agent.pct > 90 ? Theme.Colors.ok : agent.pct > 80 ? Theme.Colors.gold : Theme.Colors.warn
                    )
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Text("Open Computers for host-level status, or Config to adjust tracked agent columns.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                        Spacer()
                        PNPButton(title: L("Computers"), icon: Tab.devices.sfSymbol, size: .sm) {
                            navigate(to: .devices)
                        }
                        PNPButton(title: L("Config"), icon: Tab.config.sfSymbol, size: .sm) {
                            navigate(to: .config)
                        }
                    }
                }
            }
        }
    }

    private var recentActivityDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(
                kicker: L("Recent Activity"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: L("Recent Activity"),
                subtitle: L("The \(recentRows.count) Macs that checked in most recently")
            )
            Card(padding: 0) {
                recentTable(minHeight: 340)
            }
            HStack {
                Spacer()
                PNPButton(title: L("Open Full Computer Inventory"), icon: Tab.devices.sfSymbol) {
                    navigate(to: .devices)
                }
            }
        }
    }

    private func detailProgressRow(
        label: String,
        value: Double,
        maxValue: Double = 100,
        trailing: String,
        color: Color
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg2)
                .lineLimit(2)
                .frame(minWidth: 260, alignment: .leading)
            GeometryReader { geo in
                let width = maxValue == 0 ? 0 : min(value / maxValue, 1) * geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.06))
                    Capsule().fill(color).frame(width: width)
                }
            }
            .frame(height: 8)
            Mono(text: trailing, color: Theme.Colors.fg)
                .frame(minWidth: 112, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }

    private func detailHint(for metric: TrendSeries.Metric) -> some View {
        let latest = trendStore.filteredSummaries.last
        let text: String = switch metric {
        case .stability:
            // Reflect which components feed the index and whether compliance
            // is proxy-backed (4-control estimate vs. real mSCP EA data).
            TrendSeries.stabilityBasis(
                compliancePct: latest?.compliancePct,
                patchPct: latest?.patchPct,
                complianceIsProxy: latest?.complianceIsProxy,
                staleMeasured: latest?.staleCount != nil
            ) ?? L("Composite of compliance, patch posture, and stale-device pressure.")
        case .activeDevices:
            workspace.configState.staleRule.usesDefaultBasis
                ? L("Excludes devices stale beyond \(workspace.configState.staleRule.days)d. Open Computers to inspect records contributing to this count.")
                : L("Excludes devices stale beyond \(workspace.configState.staleRule.days)d (\(workspace.configState.staleRule.basisPhrase)). Open Computers to inspect records contributing to this count.")
        case .compliance:
            latest?.complianceIsProxy == true
                ? L("Control-gap proxy (FileVault/SIP/Firewall/Gatekeeper). Configure a Compliance EA for true mSCP banding.")
                : L("Open Health Audit for controls, findings, and recommendations.")
        case .fileVault:
            L("Open Computers to inspect FileVault state on individual Macs.")
        case .osCurrent:
            L("Open Computers to inspect macOS versions and filter inventory.")
        case .edrAgent, .agent:
            L("Open Computers or Config to review security-agent tracking.")
        case .stale:
            L("Open Computers to focus on stale inventory records.")
        case .patch:
            L("Open Computers to review computers with patch failures.")
        case .securityScore:
            L("Weighted composite from Security Posture. Open that tab to see the breakdown.")
        case .mscpBandTrend:
            L("Per-baseline mSCP compliance band trends over time. Open Compliance Posture for current distribution.")
        case .managedDevices:
            L("Historical Mac count. Open Computers to inspect current records.")
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken:
            L("Open Mobile Devices to inspect current records.")
        case .protectComputers, .protectMatched, .protectOpenAlerts,
             .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected:
            L("Open Jamf Protect to inspect current records.")
        case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk:
            L("Open Data Sources to see the Jamf Security Cloud collect.")
        case .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending:
            L("Open Health Audit to see the server and admin health card.")
        case .appInstallersAtLevel, .patchPoliciesAtLevel:
            L("Open Health Audit to see the deployments and patch policies card.")
        case .sip, .firewall, .gatekeeper:
            L("Open Security Posture for the per-control breakdown.")
        }
        return Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.Text.tertiary(contrast))
    }

    /// A metric drill-down's buttons: where it leads, and the Computers filter that lists the
    /// Macs behind the metric when there is one.
    struct RelatedDestination: Identifiable, Equatable {
        let tab: Tab
        let filter: DevicesView.DeviceFilter?
        var id: String { "\(tab.rawValue)|\(filter?.rawValue ?? "")" }

        init(_ tab: Tab, filter: DevicesView.DeviceFilter? = nil) {
            self.tab = tab
            self.filter = filter
        }

        /// The `.navigateToTab` post; a filter rides only on a post to Computers.
        var userInfo: [String: String] {
            filter?.navigationUserInfo() ?? ["tab": tab.rawValue]
        }

        var title: String {
            guard let filter, filter != .all else { return tab.label }
            return L("\(tab.label): \(filter.label)")
        }

        var help: String {
            guard let filter, filter != .all else { return L("Opens \(tab.label)") }
            return L("Opens \(tab.label), filtered to \(filter.label)")
        }
    }

    /// Every filter here lists the Macs the metric is about or its complement (Computers has
    /// no filter for Macs that are on a current macOS or have an agent installed), and the
    /// button's title names the filter, so none claims to open the metric's own set.
    nonisolated static func relatedDestinations(
        for metric: TrendSeries.Metric
    ) -> [RelatedDestination] {
        switch metric {
        case .stability:
            [.init(.trends), .init(.audit)]
        case .stale:
            [.init(.devices, filter: .stale)]
        case .patch:
            [.init(.devices, filter: .patch)]
        case .fileVault:
            [.init(.devices, filter: .fileVaultOff)]
        case .activeDevices, .osCurrent, .managedDevices:
            [.init(.devices, filter: .all)]
        case .compliance, .securityScore, .mscpBandTrend:
            [.init(.securityPosture), .init(.compliancePosture)]
        case .edrAgent, .agent:
            [.init(.devices, filter: .all), .init(.config)]
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken:
            [.init(.mobileFleet)]
        case .protectComputers, .protectMatched, .protectOpenAlerts,
             .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected:
            [.init(.protectDashboard)]
        case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk:
            [.init(.sources)]
        case .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending,
             .appInstallersAtLevel, .patchPoliciesAtLevel:
            [.init(.audit)]
        case .sip:
            [.init(.securityPosture), .init(.devices, filter: .sipOff)]
        case .firewall:
            [.init(.securityPosture), .init(.devices, filter: .firewallOff)]
        case .gatekeeper:
            [.init(.securityPosture), .init(.devices, filter: .gatekeeperOff)]
        }
    }

    /// A score card's title, also its drill-down's and the Customize sheet's: the tenant's own
    /// label, or the proxy's name when the newest compliance figure is the four-control proxy.
    private func metricDetailTitle(_ metric: TrendSeries.Metric) -> String {
        metric.displayLabel(
            benchmarkLabel: workspace.complianceBenchmarkLabel,
            edrAgentName: workspace.edrAgentName,
            complianceIsProxy: complianceIsProxy,
            staleDays: workspace.configState.staleRule.days)
    }

    /// The demo fleet's compliance is a benchmark's; a live one reads its newest summary.
    private var complianceIsProxy: Bool {
        !workspace.demoMode && trendStore.latestComplianceIsProxy
    }

    private func metricValues(_ metric: TrendSeries.Metric) -> [Double] {
        if workspace.demoMode {
            return DemoData.trends(for: workspace.profile)[metric] ?? []
        }
        return trendStore.currentPoints(metric: metric).map(\.value)
    }

    private func metricValueLabel(_ value: Double, metric: TrendSeries.Metric) -> String {
        metric.unit == "%"
            ? percentFormat.text(value)
            : "\(Int(value.rounded()))"
    }

    private func metricDeltaLabel(_ value: Double, metric: TrendSeries.Metric) -> String {
        let prefix = value >= 0 ? "+" : "-"
        let absValue = abs(value)
        return metric.unit == "%"
            ? "\(prefix)\(percentFormat.changeNumberText(absValue))pp"
            : "\(prefix)\(Int(absValue.rounded()))"
    }

    private func navigate(to tab: Tab, userInfo: [String: String] = [:]) {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: userInfo.merging(["tab": tab.rawValue]) { $1 }
        )
    }

    // MARK: - Getting started checklist

    /// Derives the five checklist booleans from real artifacts and updates `checklist`.
    /// I/O is done off the main actor; the assignment back runs on MainActor.
    @MainActor
    private func reloadChecklist() async {
        let profile = workspace.profile
        guard ProfileService.isValid(profile) else { return }

        let connected = !workspace.profiles.isEmpty
        // Check disk directly, not the in-memory store: the trend load is now
        // async/off-main and races this checklist task, so filteredSummaries can
        // be transiently empty even when summary files exist (and it's also
        // range-filtered). A summary file on disk = the collect step is done.
        let collected = await Task.detached(priority: .utility) {
            TrendStore.readLatestSnapshotMTime(profile: profile) != nil
        }.value
        // Covered either by a per-profile hand-built schedule, or by managed
        // automation with this profile not excluded — the ticker discovers
        // profiles dynamically, so a managed, non-excluded profile is
        // genuinely scheduled even with no hand-built schedule of its own.
        // (The 2026-07 fix dropped a blanket `isManaged` OR entirely because
        // it ticked EVERY profile under managed automation with no exclusion
        // awareness, including ones the operator had excluded; this restores
        // the disjunct scoped to non-excluded profiles only.)
        let scheduled = await Task.detached(priority: .utility) {
            let hasAgent = ScheduleStore().load()
                .map { $0.toSchedule() }
                .contains { $0.profile == profile }
            let policy = AutomationPolicy.current()
            let excluded = policy.excludedWorkspaces.contains(profile)
            return scheduleCovered(hasAgent: hasAgent, policyIsManaged: policy.isManaged, excluded: excluded)
        }.value

        let customized = await Task.detached(priority: .utility) {
            (try? ConfigService.load(profile: profile))
                .map { loaded in
                    !loaded.state.customEAs.isEmpty || !loaded.state.securityAgents.isEmpty
                } ?? false
        }.value

        let reported = await Task.detached(priority: .utility) {
            !ReportLibrary().list(profile: profile).isEmpty
        }.value

        // A read for a profile the sidebar has left must not become this one's checklist.
        guard !Task.isCancelled, profile == workspace.profile, !workspace.demoMode else { return }
        checklist = .build(
            connected: connected,
            collected: collected,
            customized: customized,
            scheduled: scheduled,
            reported: reported
        )
    }

    /// The active step's CTA. Action-labeled steps perform the action (generate /
    /// collect) like the toolbar buttons rather than dead-ending on an empty tab;
    /// the rest navigate to the screen where the user completes them.
    private func performStepAction(_ step: GettingStartedStep) {
        switch step.kind {
        case .report:
            guard !isRunning else { return }
            Task { await runGenerate() }
        case .collect:
            runFirstCollect()
        default:
            navigate(to: Tab(rawValue: step.destinationTab) ?? .sources)
        }
    }
}

private enum OverviewDrillDown: Hashable {
    case metric(String)
    case osDistribution
    case failingRules
    case securityAgent(String)
    case recentActivity
}

private extension View {
    func drillDownChrome() -> some View {
        modifier(DrillDownChromeModifier())
    }
}

private struct DrillDownChromeModifier: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Colors.goldBright)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
                    .padding(10)
                    .opacity(isHovering ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .strokeBorder(
                        isHovering ? Theme.Colors.gold.opacity(0.4) : Theme.Colors.hairlineStrong,
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
            .onHover { hovering in
                withMotionSafeAnimation(.easeOut(duration: 0.15)) {
                    isHovering = hovering
                }
            }
    }
}

private struct StatTileHealthModifier: ViewModifier {
    let isDanger: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .fill(isDanger ? Theme.Colors.danger.opacity(0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .strokeBorder(
                        isDanger ? Theme.Colors.danger.opacity(0.35) : Color.clear,
                        lineWidth: 0.5
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
    }
}

struct AgentCardView: View {
    @Environment(\.percentFormat) private var percentFormat
    let agent: SecurityAgent
    let fleetCount: Int
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovering = false

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .title) private var summaryKPISize: CGFloat = 22

    var body: some View {
        let pct = agent.pct
        let isAtRisk = pct < 80
        let barColor: Color = pct > 90 ? Theme.Colors.ok :
                              pct > 80 ? Theme.Colors.gold : Theme.Colors.warn
        let trackColor: Color = isAtRisk ? Theme.Colors.warn.opacity(0.15) : Color.white.opacity(0.05)
        let notInstalled = agentNotInstalledLabel(
            installed: agent.installed, fleetCount: fleetCount)

        return VStack(alignment: .leading, spacing: 4) {
            Text(agent.name).font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.Colors.fg)
            Text(percentFormat.text(pct))
                .font(Theme.Fonts.serif(summaryKPISize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
            HStack(spacing: 6) {
                Mono(text: agentInstalledOverTotalLabel(installed: agent.installed, fleetCount: fleetCount), size: 10.5)
                if agent.trend == .up {
                    Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Colors.ok)
                        .accessibilityHidden(true)
                }
            }
            ZStack(alignment: .leading) {
                Capsule().fill(trackColor).frame(height: 4)
                GeometryReader { geo in
                    Capsule().fill(barColor).frame(width: geo.size.width * pct / 100, height: 4)
                }
                .frame(height: 4)
            }
            .padding(.top, 4)
            .accessibilityHidden(true)
            if isAtRisk, let notInstalled {
                Mono(text: notInstalled, size: 10, color: Theme.Text.tertiary(contrast))
                    .padding(.top, 2)
            }
        }
        .padding(12)
        // Fills the row EqualHeightTileGrid offers, so a card without the
        // "not installed" line matches its neighbours.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(isHovering ? 0.25 : 0), radius: isHovering ? 8 : 0, y: isHovering ? 4 : 0)
        .onHover { hovering in
            withMotionSafeAnimation(.easeOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(agentCardAccessibilityLabel(
            agent: agent, fleetCount: fleetCount, format: percentFormat))
    }
}

// MARK: - Pure helpers (testable; M-02 regression guard)
//
// AgentCardView previously hardcoded a fleet size of 502 in its progress
// labels, accessibility text, and the "Top Failing Rules" subtitle. The
// helpers below are the single source of truth for those strings and
// take the fleet count as an explicit parameter — a future hardcode
// would fail `OverviewViewFleetCountTests`.

/// Inline label rendered as "<installed> of <fleetCount> Macs" beside an
/// agent's coverage percentage, so the card says what the share is of: every
/// Mac, as the daily summary counts it. `fleetCount <= 0` signals "fleet total
/// unknown" (e.g. live mode before any trend snapshot lands) — render the
/// count alone rather than nonsensical "47 of 0 Macs".
func agentInstalledOverTotalLabel(installed: Int, fleetCount: Int) -> String {
    guard fleetCount > 0 else {
        return installed == 1 ? L("\(installed) Mac") : L("\(installed) Macs")
    }
    return L("\(installed) of \(fleetCount) Macs")
}

/// Composite accessibility label announcing coverage and gap.
/// `fleetCount <= 0` omits the "of N installed" and gap clauses.
func agentCardAccessibilityLabel(
    agent: SecurityAgent, fleetCount: Int, format: PercentFormat
) -> String {
    var parts: [String] = [
        L("\(agent.name): \(format.numberText(agent.pct))% coverage"),
    ]
    if fleetCount > 0 {
        parts.append(L("\(agent.installed) of \(fleetCount) installed"))
    } else {
        parts.append(L("\(agent.installed) installed"))
    }
    if agent.trend == .up { parts.append(L("trending up")) }
    if let notInstalled = agentNotInstalledLabel(
        installed: agent.installed, fleetCount: fleetCount) {
        parts.append(notInstalled)
    }
    return parts.joined(separator: ", ")
}

/// "<N> not installed" under an at-risk agent card; nil when the denominator is
/// unknown or nothing is missing, where "0 not installed" read as a finding.
func agentNotInstalledLabel(installed: Int, fleetCount: Int) -> String? {
    let gap = fleetCount - installed
    guard fleetCount > 0, gap > 0 else { return nil }
    return L("\(gap) not installed")
}

/// "Top Failing Rules" card subtitle — "<baseline> · across <N> Macs with results".
/// N is the Macs whose results the card read, not the managed or the active count, so it
/// differs from the other tiles. `macsWithResults <= 0` falls back to the baseline alone
/// rather than "across 0 Macs with results".
func failingRulesSubtitle(baseline: String, macsWithResults: Int) -> String {
    guard macsWithResults > 0 else { return baseline }
    let macs = (macsWithResults == 1 ? L("\(macsWithResults) Mac") : L("\(macsWithResults) Macs"))
    return L("\(baseline) · across \(macs) with results")
}

/// Pure "set up a schedule" coverage rule for `reloadChecklist`. A profile is
/// covered by a per-profile agent, or by managed automation (which discovers
/// profiles dynamically) as long as it hasn't been excluded.
func scheduleCovered(hasAgent: Bool, policyIsManaged: Bool, excluded: Bool) -> Bool {
    hasAgent || (policyIsManaged && !excluded)
}


/// The Current, Previous and Change tiles of a metric drill-down. A value that does not exist
/// is not shown as 0: with no values every tile says so, and with one there is a current
/// figure but no previous one and no change.
struct MetricDetailFigures: Equatable {
    let current: String
    let previous: String
    let change: String
    /// Whether `change` is a figure rather than a dash.
    let hasChange: Bool

    static var noData: String { L("No data yet") }

    /// `comparable` is the newest run of `values` measured one way (the whole series when
    /// nil); the previous figure and the change come from it, never across a definition change.
    static func make(
        values: [Double], comparable: [Double]? = nil,
        value: (Double) -> String, delta: (Double) -> String
    ) -> MetricDetailFigures {
        guard let latest = values.last else {
            return MetricDetailFigures(
                current: noData, previous: noData, change: "—", hasChange: false)
        }
        let run = comparable ?? values
        guard run.count > 1 else {
            return MetricDetailFigures(
                current: value(latest), previous: "—",
                change: values.count > 1 ? L("Not comparable") : "—", hasChange: false)
        }
        // Against the previous figure, as the Overview tiles do; the chart shows first and latest.
        let previous = run[run.count - 2]
        return MetricDetailFigures(
            current: value(latest), previous: value(previous),
            change: delta(latest - previous), hasChange: true)
    }

    /// "1 summary", "3 summaries"; "2 of 5 summaries" when some loaded summaries do not
    /// carry the metric, so a metric no summary has does not read as no summaries at all.
    static func summaryCount(_ count: Int, of total: Int? = nil) -> String {
        if let total, total > count {
            return total == 1 ? L("\(count) of 1 summary") : L("\(count) of \(total) summaries")
        }
        return count == 1 ? L("1 summary") : L("\(count) summaries")
    }
}

private struct PeerActivityKey: Equatable {
    let profile: String
    let demoMode: Bool
}
