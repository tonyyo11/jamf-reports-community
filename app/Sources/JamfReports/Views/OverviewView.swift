import SwiftUI
import Charts

struct OverviewView: View {
    @Environment(WorkspaceStore.self) var workspace
    @Environment(\.percentFormat) var percentFormat
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @AppStorage("defaultTrendRange") private var defaultTrendRangeRaw: String = TrendRange.w4.rawValue

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .title) var summaryKPISize: CGFloat = 22
    @ScaledMetric(relativeTo: .title) var deviceCountSize: CGFloat = 26
    @State var bridge = CLIBridge()
    /// Shared, navigation-surviving instance (see WorkspaceStore.trendStore) so
    /// re-entering Overview shows cached data instantly instead of a cold scan.
    var trendStore: TrendStore { workspace.trendStore }
    @State var isRunning = false
    /// True while the heavy-tier "Refresh now" prompt's collection is running.
    @State var isRefreshingHeavyTiers = false
    /// True while the never-fetched banner's "Collect now" first collect runs (#181).
    @State var isRunningFirstCollect = false
    /// When enabled, "Generate Report" runs a Health Audit before generating so
    /// audit-derived workbook content is current. Shared with GenerateSheet.
    @AppStorage("includeAuditInGenerate") var includeAuditInGenerate = false
    @AppStorage(OSVersionName.groupsSmallVersionsKey) var groupsSmallOSVersions = true
    /// T-13 fingerprints captured from the live generate log so the success
    /// toast can surface the first artifact's 12-char short hash. Cleared
    /// after each run completes. PR-15.
    @State var generatedHashes: [String: String] = [:]
    /// Another Mac's live claim on this workspace, phrased for the banner; see `peerActivityText`.
    @State private var peerActivity: String?
    @State private var health: OverviewHealth?
    @State var activitySelection: RecentDeviceRow.ID? = nil
    /// The Customize Overview sheet.
    @State var showCustomize = false
    /// What the data-driven sections show on a live profile (see
    /// `OverviewLiveData`); `liveLoaded` is false until the first read lands.
    @State var live = OverviewLiveData.empty
    @State var liveLoaded = false
    /// State-driven drill-down instead of a NavigationStack — this view is
    /// hosted inside ContentView.shell's own NavigationStack, and nested
    /// stacks are unsupported (the pushed page layers over the outer stack's
    /// root, silently swallowing tab-switch actions fired from inside it).
    @State var drill: OverviewDrillDown?
    @State private var checklist: GettingStartedChecklist?
    @State var pendingSharedRoot: URL?
    var defaultTrendRange: TrendRange {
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
    var overviewFleetCount: Int {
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
        .loadsOverviewHealth(into: $health)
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
            VStack(alignment: .leading, spacing: Theme.Metrics.sectionGap) {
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
                OverviewIssuesBlock(health: health) { navigate(to: $0) }
                // DRAFT — needs visual verification at PageScaffold.minSupportedWidth.
                // Everything below the banners is the person's own layout
                // (Customize Overview). A section this profile cannot fill shows
                // a one-line notice saying what it needs, in its own slot.
                ForEach(sectionRows, id: \.self) { row in
                    sectionRow(row)
                }
                notShownList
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

    // MARK: - Getting started checklist

    /// Derives the five checklist booleans from real artifacts and updates `checklist`.
    /// I/O is done off the main actor; the assignment back runs on MainActor.
    @MainActor
    func reloadChecklist() async {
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
