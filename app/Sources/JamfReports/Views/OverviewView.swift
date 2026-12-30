import SwiftUI
import Charts

struct OverviewView: View {
    @Environment(WorkspaceStore.self) var workspace
    @Environment(\.percentFormat) var percentFormat
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) var differentiate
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
    /// True while the collecting line's "Collect now" first collect runs (#181).
    @State var isRunningFirstCollect = false
    /// When enabled, "Generate Report" runs a Health Audit before generating so
    /// audit-derived workbook content is current. Shared with GenerateSheet.
    @AppStorage("includeAuditInGenerate") var includeAuditInGenerate = false
    @AppStorage(OSVersionName.groupsSmallVersionsKey) var groupsSmallOSVersions = true
    @AppStorage(CardTrendLines.key) var showsCardTrendLines = CardTrendLines.defaultValue
    /// T-13 fingerprints captured from the live generate log so the success
    /// toast can surface the first artifact's 12-char short hash. Cleared
    /// after each run completes. PR-15.
    @State var generatedHashes: [String: String] = [:]
    @State var health: OverviewHealth?
    @State private var collecting = CollectingSignals()
    @State var activitySelection: RecentDeviceRow.ID? = nil
    /// The Customize Overview sheet.
    @State var showCustomize = false
    /// What the data-driven sections show on a live profile (see
    /// `OverviewLiveData`); `liveLoaded` is false until the first read lands.
    @State var live = OverviewLiveData.empty
    @State var liveLoaded = false
    /// Reads of the live sections overlap (the task, a refresh, a banner); the latest paints.
    @State var liveReads = ReadSequence()
    /// The saved fleet scope the live read counted under; nil until it is read.
    @State var savedScope: FleetScope?
    /// State-driven drill-down instead of a NavigationStack — this view is
    /// hosted inside ContentView.shell's own NavigationStack, and nested
    /// stacks are unsupported (the pushed page layers over the outer stack's
    /// root, silently swallowing tab-switch actions fired from inside it).
    @State var drill: OverviewDrillDown?
    @State private var checklist: GettingStartedChecklist?
    /// An older checklist read can resume after a newer one: only the newest assigns.
    @State private var checklistTicket = 0
    @AppStorage("hiddenTabs") var hiddenTabsRaw: String = ""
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

    /// The Macs an agent card divides by: `overviewFleetCount` plus the Macs the scope left out
    /// (`OverviewLiveDataLoader.wholeFleetMacs`), since an agent's installed count is whole fleet.
    var overviewWholeFleetCount: Int {
        workspace.demoMode
            ? DemoData.totalDevices
            : OverviewLiveDataLoader.wholeFleetMacs(
                of: trendStore.filteredSummaries.last,
                overviewUnmanaged: live.overviewUnmanagedMacs)
    }

    private var checklistTaskID: String {
        "\(workspace.demoMode)|\(workspace.profile)|\(workspace.overviewReloadCount)"
    }

    /// The jamf-cli version gates which sources the heavy-tier prompt expects.
    private var heavyTierTaskID: String {
        "\(checklistTaskID)|\(workspace.jamfCLIVersion ?? "")"
    }

    var body: some View {
        observedContent
            .onChange(of: defaultTrendRangeRaw) { _, _ in
                // Range change only re-filters cached data — no disk read.
                if !workspace.demoMode { trendStore.setRange(defaultTrendRange) }
            }
            .task(id: checklistTaskID) {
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

    /// The first part of `body`'s modifiers, in order. As one chain they are more than Swift 6.1
    /// can type-check.
    private var observedContent: some View {
        Group {
            if let drill {
                overviewDetail(drill)
            } else {
                overviewRoot
            }
        }
        .tint(Theme.Colors.goldBright)
        .loadsOverviewHealth(into: $health)
        .tracksCollecting(into: $collecting)
        // A folder mended or refused while the screen is open changes the collect step.
        .onChange(of: collecting.folderRefusal) { _, _ in Task { await reloadChecklist() } }
        // A managed preference can hide Health Audit while this screen is up.
        .onChange(of: hiddenTabsRaw) { _, _ in Task { await reloadChecklist() } }
        .onAppear {
            // Kick the summaries + ea-results scan OFF the main thread so
            // navigating to Overview never freezes; cached data stays on screen
            // and refreshes when the scan completes.
            Task { await loadTrendsOffMain() }
        }
        .onChange(of: workspace.profile) { _, _ in
            // The next tenant's sections show loading, never the last one's data, and its note
            // never says what the last one's saved setting was.
            live = .empty
            liveLoaded = false
            savedScope = nil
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
        // The heavy-tier prompt is judged again whenever what it reads can have changed. The
        // jamf-cli version gates which sources are expected.
        .task(id: heavyTierTaskID) {
            await workspace.checkHeavyTierStaleness()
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
            savedScope = nil
            Task { await loadTrendsOffMain() }
        }
        // A run that ended wrote new totals: the cards divide by the trend store's.
        .onChange(of: workspace.overviewReloadCount) { _, _ in
            Task { await loadTrendsOffMain() }
        }
    }

    private var overviewRoot: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.sectionGap) {
                header
                lensNotShownLine
                if !workspace.demoMode, !workspace.isWorkspaceInitialized {
                    workspaceInitBanner
                }
                if !workspace.demoMode, let cl = checklist, !cl.isComplete {
                    GettingStartedCard(checklist: cl, onAction: performStepAction)
                }
                CollectingLine(
                    health: health, signals: collecting, isCollecting: isRunningFirstCollect,
                    onCollect: { runFirstCollect() }, navigate: { navigate(to: $0) })
                // v2.2.0: heavy-tier (per-device) data missing or older
                // than a week. Never auto-collected — the button is the
                // only trigger. Hidden while the collecting line says
                // nothing is collected yet: its "Collect now" already runs every tier, so a
                // second prompt would be a redundant warn surface.
                if !workspace.demoMode, !workspace.staleHeavyTiers.isEmpty,
                   AutomationHealthModel.shared.dataFolderRefusal == nil,
                   trendStore.cacheSource != .neverFetchedLive {
                    heavyTierStalePrompt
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
    }

    // MARK: - Getting started checklist

    /// Derives the five checklist booleans from real artifacts and updates `checklist`.
    /// I/O is done off the main actor; the assignment back runs on MainActor.
    @MainActor
    func reloadChecklist() async {
        let profile = workspace.profile
        guard ProfileService.isValid(profile) else { return }
        checklistTicket += 1
        let ticket = checklistTicket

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
        let (scheduled, scheduleUnknown) = await Task.detached(priority: .utility) {
            // A list that cannot be read says nothing about hand-built schedules: not "none".
            let stored = ScheduleStore().readLogged()
            let policy = AutomationPolicy.current()
            let excluded = policy.excludedWorkspaces.contains(profile)
            let covered = scheduleCovered(
                hasAgent: hasRunnableSchedule(stored, profile: profile),
                policyIsManaged: policy.isManaged, excluded: excluded)
            return (covered, stored == nil && !covered)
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

        let refusal = await Task.detached(priority: .utility) {
            CollectingSignals.refusal(for: profile)
        }.value

        // A read for a profile the sidebar has left must not become this one's checklist.
        guard !Task.isCancelled, ticket == checklistTicket,
              profile == workspace.profile, !workspace.demoMode else { return }
        let doctor = workspace.tabVisibility(hiddenRaw: hiddenTabsRaw).isVisible(.audit)
        checklist = .build(
            connected: connected,
            collected: collected,
            customized: customized,
            scheduled: scheduled,
            scheduleUnknown: scheduleUnknown,
            reported: reported,
            folderNotUsed: refusal.map {
                SourcesView.dataFolderNotUsedText($0, doctorAvailable: doctor)
            },
            doctorAvailable: doctor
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
        case .collect where !step.blockedByFolder:
            runFirstCollect()
        // Refused: Config Doctor when it is reachable, else `default` goes to Data Sources.
        case .collect where step.destinationTab == Tab.audit.rawValue:
            AutomationHealthModel.shared.openConfigDoctorRequested = true
            navigate(to: .audit)
        default:
            navigate(to: Tab.resolving(step.destinationTab) ?? .sources)
        }
    }
}

#if DEBUG
extension OverviewView {
    /// The Overview already drilled into `destination`, for a preview. In this file because the
    /// property wrapper's storage (`_drill`) is private to it.
    init(previewing destination: OverviewDrillDown) {
        self.init()
        _drill = State(initialValue: destination)
    }
}
#endif
