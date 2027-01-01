import SwiftUI

/// Per-profile state that every screen reads. Owned by the app shell so a profile
/// switch (sidebar bottom chip) re-routes every view to a different workspace's data.
@MainActor
@Observable
final class WorkspaceStore {

    var org: Org
    var profile: String {
        didSet {
            guard profile != oldValue else { return }
            clearPlatformLens()
            // A screen logs a folder it cannot use once; the next workspace gets its own line.
            BoundedFile.resetSizeRefusals()
        }
    }
    var profiles: [JamfCLIProfile]
    /// This Mac's Platform API connections (`ConnectionStore`), loaded at launch and on every
    /// reload from disk. Demo mode never reads them; `activeConnections` is what screens use.
    private(set) var connections: [Connection] = []
    /// The connections file is there and could not be read, so `connections` is empty because
    /// nobody knows what is in it. Set wherever `connections` is.
    private(set) var connectionsUnreadable = false
    @ObservationIgnored let connectionStore: ConnectionStore
    var schedules: [Schedule]
    /// Why the hand-built schedules are missing from `schedules` (`schedules.json` cannot be
    /// read, in the app's language); nil when the list is complete. Set wherever `schedules` is
    /// loaded, so a screen's count and its reason come from the same read.
    var handBuiltUnreadable: String?
    var customEAs: [CustomEA]
    var demoMode: Bool {
        didSet { if demoMode != oldValue { clearPlatformLens() } }
    }
    /// The platform both Overviews are narrowed to, nil for all of them. In memory only: it
    /// starts at nil at launch and is cleared by a workspace switch, the demo flip and
    /// `revalidateLens` when its platform leaves the list.
    var platformLens: DevicePlatform?
    /// The platforms the Overviews' control offers for this workspace, from the Trends platform
    /// list (`TrendPlatforms.lensChoices`); empty until a load reports it.
    private(set) var lensPlatforms: [DevicePlatform] = []
    /// The one visibility rule for the control: a choice needs two platforms to choose between.
    var showsPlatformLens: Bool { lensPlatforms.count >= 2 }
    /// Sidebar device counts by profile, filled by `refreshDeviceCounts()`.
    private(set) var deviceCounts: [String: Int] = [:]

    /// Shared trend store, owned here so it SURVIVES tab navigation. Overview and
    /// Trends are conditional views (recreated on every tab switch), so a per-view
    /// `@State TrendStore` was empty on each entry — forcing a full cold ea-results
    /// scan (and the "Loading fleet data…" overlay) every time. Sharing one instance
    /// keeps the last-loaded data on screen and refreshes it silently in the
    /// background. Both views also share the same loaded snapshot.
    let trendStore = TrendStore()

    /// The workspace's devices for the device list and the counts that open it; cleared on a
    /// profile switch and the demo-mode toggle.
    let fleetDevices = FleetDeviceStore()

    /// The change log reader of the open workspace (`changeLogReader()`), dropped when the
    /// workspace, the demo state or the collected data change.
    @ObservationIgnored var changeLogReaderCache: (key: ChangeLogReaderKey, reader: ChangeLogReader)?

    /// Overview score-card selection. Persisted across launches (UserDefaults) —
    /// before v2.2.0 this reset to the default four metrics on every start.
    var selectedScoreCards: [TrendSeries.Metric] {
        didSet { Self.persistScoreCards(selectedScoreCards) }
    }
    /// Overview section order and visibility, persisted app-wide like the
    /// score cards. See `OverviewLayout`.
    var overviewLayout: OverviewLayout {
        didSet {
            AppSupport.defaults.set(overviewLayout.serialized, forKey: Self.overviewLayoutKey)
        }
    }
    /// Set by the Customize screen's "Customize Overview" button. The Overview
    /// opens its editor when it next appears and clears the flag — a
    /// notification would arrive before the Overview exists to hear it.
    var overviewCustomizeRequested = false
    /// Heavy collection tiers (.inventory / .scan) holding an expected kind
    /// whose newest snapshot is older than its tier's `staleAfter`. Drives the
    /// Overview "data is stale — refresh now?" prompt. Heavy tiers are never
    /// collected automatically (per-device queries can stall on-prem Jamf Pro);
    /// the prompt's button is the only trigger.
    var staleHeavyTiers: [CollectionTier] = []
    /// Subset of `staleHeavyTiers` stale only through kinds with NO snapshot
    /// even though the workspace collected recently — the last collect attempted
    /// them and produced no data (e.g. a tenant with no update plans), as
    /// opposed to data that has simply aged out. Drives honest prompt copy.
    var heavyTiersWithNoData: Set<CollectionTier> = []
    var jamfCLIPath: String?
    var jamfCLIVersion: String?
    var jamfCLIInstallSource: String?
    /// True when the located jamf-cli binary failed the codesign-fingerprint gate.
    /// Surfaced as a distinct warning in Settings separate from the version-floor check.
    var jamfCLIVerificationFailed: Bool = false
    /// The `specProVersion` field from `jamf-cli version -o json` (v1.18.0+).
    /// nil when the probe failed; "unknown" when offline; a version string when connected.
    var jamfCLISpecProVersion: String?
    var jamfCLIUpdateMessage: String?
    var jamfCLIUpdateAvailable: Bool = false
    var isUpdatingJamfCLI: Bool = false
    var isInitializingWorkspace: Bool = false
    /// The setup banner's line, kept with the workspace it was said about.
    private var workspaceInitNote: (workspace: String, message: String)?
    var workspaceInitMessage: String? {
        get { workspaceInitNote?.workspace == profile ? workspaceInitNote?.message : nil }
        set { workspaceInitNote = newValue.map { (profile, $0) } }
    }
    /// Seam for tests; production uses the real SMAppService registrar.
    let tickerRegistrar: any TickerRegistrar
    /// This Mac's workspaces and jamf-cli profiles, and the installed jamf-cli. Both
    /// run jamf-cli; injected so a test can count the calls without one on the host.
    private let discoverProfiles: @MainActor () -> [JamfCLIProfile]
    private let jamfCLIInstallation: @MainActor () -> JamfCLIInstaller.Installation?
    var tickerStatus: TickerStatus = .unavailable
    /// Other copies of the app on this Mac (`refreshOtherCopies`); empty in demo mode.
    var otherCopies: RenameUpgrade.Found = ([], "")
    /// A copy moved to the Trash whose background item is still to be moved to this app.
    var copyAwaitingTickerMove: URL?
    /// Copies moved to the Trash so far: a search that started before one of them says nothing.
    @ObservationIgnored var otherCopyMoves = 0
    /// Searches for other copies started so far: only the newest is listened to.
    @ObservationIgnored var otherCopySearches = 0
    /// The active workspace's collects being continued today (`SplitCollectCard`); refreshed
    /// with automation health, empty in demo mode and until the new profile's pass after a switch.
    var splitCollectRows: [SplitCollectRow] = []
    var globalStatus: String? = nil
    /// The query a link asked the Devices list to open with, held until the list applies it.
    var pendingDeviceQuery: DeviceQuery? = nil
    /// A device page is showing on Devices; Previous Tab (Cmd-[) closes it before leaving the tab.
    /// Set false to close the page.
    var devicePageOpen = false

    /// Holds a Devices link's query for the list, and says so when a carried query is refused.
    func takeDeviceLink(_ userInfo: [AnyHashable: Any]?, destination: Tab) {
        pendingDeviceQuery = DeviceQuery.pending(from: userInfo, destination: destination)
        if DeviceQuery.refusedLink(userInfo, destination: destination) {
            toast = Toast(
                message: L("That link's device list could not be opened"), style: .warning)
        }
    }

    /// The lists behind those counts, per snapshot pair, for the session; emptied on a
    /// profile switch. `changeFilterInFlight` holds one comparison per pair.
    @ObservationIgnored var changeFilterCache: [ChangeFilterCacheKey: [ChangeKind: ChangeFilterResult]] = [:]
    @ObservationIgnored var changeFilterInFlight:
        [ChangeFilterCacheKey: Task<[ChangeKind: ChangeFilterResult]?, Never>] = [:]
    /// The comparison itself. Injectable so a test can hold one in flight.
    @ObservationIgnored var resolveChangeFilters: @Sendable (
        ChangeFilter, URL, StaleRule, SecurityControlPolicy
    ) -> [ChangeKind: ChangeFilterResult] = {
        ChangeFilterResolver.resolveAll($0, dataDir: $1, rule: $2, policy: $3)
    }
    /// The read behind `loadConfig`, run off the main actor. Injectable so a test can see where
    /// it runs and change the workspace while it is in flight.
    @ObservationIgnored var readConfigSources: @Sendable (String) -> WorkspaceConfigRead = {
        WorkspaceConfigRead.read(profile: $0)
    }
    /// Raised by every config load. A load applies only if no newer load started, which then
    /// applies its own read.
    @ObservationIgnored private var configLoadGeneration = 0
    /// Raised each time a write to config.yaml lands (`noteConfigWritten`). A read that began
    /// before it is stale for what was written, so the load repeats it.
    @ObservationIgnored private var configWriteGeneration = 0
    /// How long a manual refresh waits for a scheduled run in another process to stop at its
    /// next source, and how often it looks. 0 refuses at once, as before 2.12 (tests).
    var manualRefreshWait: TimeInterval = WorkspaceStore.defaultManualRefreshWait
    var manualRefreshPoll: TimeInterval = 2
    /// Off under XCTest unless a test turns it on: the coordinator's collect outlives the test
    /// that started it and holds the collect lock under a later one.
    var coordinatorCollects = WorkspaceStore.coordinatorCollectsByDefault(
        underTest: NSClassFromString("XCTestCase") != nil)
    /// Split from the property so a test can reach the branch the app takes.
    static func coordinatorCollectsByDefault(underTest: Bool) -> Bool { !underTest }
    var isWaitingForScheduledRun = false
    static var defaultManualRefreshWait: TimeInterval {
        #if DEBUG
        // A test that holds the lock expects the refusal, not a half-hour wait.
        if NSClassFromString("XCTestCase") != nil { return 0 }
        #endif
        return 1_800
    }
    /// An Audit section to scroll to (`MobileDevicesSection.anchorID`), held the same way.
    var pendingAuditSection: String? = nil
    /// What the running collect is doing, while one runs. Kept apart from `globalStatus`,
    /// which any screen sets and clears for its own work, so another screen finishing cannot
    /// wipe the line a collect still owns.
    private(set) var collectStatus: String? = nil
    /// The line the status bar shows: a screen's own message while it has one, else the
    /// running collect's, else nil ("Ready"). Neither over sample data: it is a workspace's.
    var statusLine: String? { demoMode ? nil : globalStatus ?? collectStatus }
    var toast: Toast? = nil {
        didSet {
            guard let toast else {
                // The notice is gone: the warning or failure it covered returns.
                if var covered = coveredToast {
                    coveredToast = nil
                    covered.isReturn = true
                    self.toast = covered
                }
                return
            }
            if toast.isSevere { coveredToast = nil }  // the newer one is the one that waits
            guard let kept = oldValue, kept.displaySeconds == nil else { return }
            if toast.style == .success {
                // Not over a toast that waits to be dismissed: only told to VoiceOver.
                announceToast(toast.spoken)
                self.toast = kept
            } else if toast.style == .info, kept.isSevere {
                // A refused click has to show something.
                coveredToast = kept
            }
        }
    }
    /// A warning or failure that a notice took the screen from.
    @ObservationIgnored private var coveredToast: Toast?
    /// Tells VoiceOver of a toast that does not take the screen.
    @ObservationIgnored var announceToast: (String) -> Void = {
        AccessibilityNotification.Announcement($0).post()
    }
    /// Config Doctor's Remove account names, waiting for its confirmation: the workspace and
    /// its data folder, which the dialog names. Dropped on a workspace switch or demo change.
    var pendingAccountNameReduce: PendingAccountNameReduce?
    /// That action's pass while it runs; the Doctor row polls it for progress and Stop.
    private(set) var accountNameReduce: ReportEngine.AccountNameReduceRun?
    /// The setup on screen has registered a jamf-cli profile or created a workspace folder and
    /// is not finished; `AddSheetPlan.addRefusal` keeps the Add sheet closed meanwhile.
    var onboardingRunHasWork = false
    /// That setup's flow while its tab is not shown, by `ContentView`'s onboarding run, so
    /// leaving the tab and coming back keeps what Start over has to remove.
    @ObservationIgnored var parkedOnboarding: (run: Int, flow: OnboardingFlow)?

    /// The flow parked for `run`, removed from the store; a flow parked for another run is
    /// dropped, since that run has ended.
    func takeParkedOnboarding(run: Int?) -> OnboardingFlow? {
        defer { parkedOnboarding = nil }
        guard let run, let parked = parkedOnboarding, parked.run == run else { return nil }
        return parked.flow
    }

    /// Parks a run that has saved something or is running a command (which may save a profile
    /// after the tab is gone), and keeps the Add sheet refused while it is parked.
    func leaveOnboarding(run: Int?, flow: OnboardingFlow) {
        if let run, flow.parksWhenLeft {
            parkedOnboarding = (run, flow)
            onboardingRunHasWork = true
        } else {
            onboardingRunHasWork = false
        }
    }
    /// Last known auth probe result for the active profile. `nil` while not yet
    /// checked (e.g. demo mode, or immediately after a profile switch before the
    /// async probe completes). Refreshed by `refreshAuthStatus()`.
    var authStatus: TokenStatus? = nil
    /// Per-profile run-in-progress flags to prevent concurrent collection/generation.
    /// Checked by `generateAll`/`collectThenGenerate` before starting.
    /// Note: these keep two GUI runs for one profile apart; a `--tick` run is kept
    /// apart by the tick lock `CLIBridge.collect` holds for every GUI collect, and two
    /// collects in this app by the same hold.
    private var runInProgressFlags: [String: Bool] = [:]
    /// Profiles with a collect in flight in THIS process — Collect now,
    /// Initialize, Refresh, or an automatic one. Only one runs at a time
    /// (`isAnyCollectInFlight`); a count, not a flag, still keeps one action's
    /// exit from clearing another's mark.
    private var collectsInFlight: [String: Int] = [:]
    /// The profile's jamf-cli auth method, for the freshness re-probes. Injectable
    /// so a test runs no `jamf-cli config list`.
    var resolveAuthMethod: @Sendable (String) -> ProfileAuthMethod.Resolved? = {
        ProfileAuthMethod.resolve(profile: $0)
    }
    /// The one-time legacy-plist import `applyAutomationPolicy` runs off the main actor.
    /// Injectable so a test reads no real `~/Library/LaunchAgents`.
    var importLegacySchedules: @Sendable () -> Void = {
        WorkspaceStore.importLegacySchedulesIfNeeded()
    }
    /// The import in flight, which an overlapping `applyAutomationPolicy` awaits instead of
    /// starting a second one.
    @ObservationIgnored var legacyImportTask: Task<Void, Never>?
    private var didAutoUpdateJamfCLI = false
    /// Dedup guard for `autoRefreshAuditIfStale()` — rapid profile switches or
    /// repeated launch-task firings must not stack concurrent audit runs
    /// alongside each other or a user-triggered Run Audit. Internal (not
    /// `private`) so the `WorkspaceStore+Refresh.swift` extension can set it —
    /// Swift's `private` is file-scoped, not type-scoped, across extensions.
    var autoAuditRefreshInFlight: Bool = false
    /// Count of `refreshDataFreshness` and `refreshAutomationHealth` requests. Each read runs
    /// off the main actor and publishes only if no later request or profile switch overtook it.
    /// Internal for the `WorkspaceStore+Automation.swift` extension.
    var freshnessRequests = 0
    var healthRequests = 0
    /// Registration work between its start and the registration's answer: an
    /// `applyAutomationPolicy` call, or the one a health pass queued. A health pass in that
    /// window reads a Login Items state the work is about to change, so `maybeNotifyOverdue`
    /// sends nothing while it is above 0. A count, not a flag: the work overlaps.
    var policyOperationsInFlight = 0
    /// When the count last left 0. The hold ends `policyOperationHoldLimit` after it: a
    /// registration that never answers is itself "Automation is off", and must not keep the
    /// card back for the rest of the run. The same limit is how long `applyAutomationPolicy`
    /// waits for its own step; it is read when that wait starts.
    var policyOperationsSince: Date?
    var policyOperationHoldLimit: TimeInterval = 60
    /// How long a health pass waits for the Login Items status read before it stops.
    var loginItemsReadLimit: TimeInterval = LoginItemsCall.limit
    /// What the last registration or unregistration of the background item acted on: whether
    /// the policy and the schedule store wanted it. False until one has answered, so a launch,
    /// a policy a screen wrote and has not applied, and leaving demo mode all read "nothing
    /// has acted yet". In memory only: an app update can drop the registration, and a copy
    /// that outlived the process would read as acted on.
    var appliedWantsTicker = false
    /// The last registration step queued; the next one waits for it (`queueRegistration`).
    @ObservationIgnored var tickerQueue: Task<Void, Never>?
    /// UserDefaults key for "user has explicitly chosen demo mode."
    /// Persisted by `setDemoMode(_:)`; consulted by `init` and
    /// `reloadFromDisk` to decide whether to enter demo on no-profiles.
    /// Internal (not private) so tests can pin/clear the value in setUp;
    /// `nonisolated` because it's a constant string with no actor-state
    /// dependency, and tests need to read it from `tearDown` (which
    /// XCTestCase requires to be non-MainActor-isolated).
    nonisolated static let forceDemoModeKey = "com.jamfreports.forceDemoMode"

    // MARK: Score-card selection persistence

    /// UserDefaults key for the Overview score-card selection (comma-separated
    /// `TrendSeries.Metric` raw values — same serialization style as `TabVisibility`).
    nonisolated static let scoreCardsKey = "com.jamfreports.selectedScoreCards"

    /// UserDefaults key for the Overview section layout (JSON, see `OverviewLayout`).
    nonisolated static let overviewLayoutKey = "com.jamfreports.overviewLayout"

    /// Score cards on a first launch, and after Reset in the Overview editor.
    nonisolated static let defaultScoreCards: [TrendSeries.Metric] = [
        .stability, .activeDevices, .fileVault, .compliance,
    ]

    nonisolated static func persistScoreCards(
        _ metrics: [TrendSeries.Metric], defaults: UserDefaults = AppSupport.defaults
    ) {
        defaults.set(
            metrics.map(\.rawValue).joined(separator: ","),
            forKey: scoreCardsKey
        )
    }

    /// nil when nothing was persisted yet (first launch) or the stored value
    /// contains no recognizable metrics — callers fall back to the default set.
    nonisolated static func loadPersistedScoreCards(
        defaults: UserDefaults = AppSupport.defaults
    ) -> [TrendSeries.Metric]? {
        guard let raw = defaults.string(forKey: scoreCardsKey), !raw.isEmpty else {
            return nil
        }
        let metrics = raw.split(separator: ",").compactMap {
            TrendSeries.Metric(rawValue: String($0))
        }
        return metrics.isEmpty ? nil : metrics
    }

    /// Every `security_agents` name in config.yaml's order. Screens number look-alike agent
    /// names from this one list (`MetricLabelInputs.agentLabels`).
    var configuredAgentNames: [String] { configState.securityAgents.map(\.name) }

    /// One metric per configured `security_agents` entry other than the one the score counts
    /// as EDR (that one is `.edrAgent`), in config order, for the Overview's score cards and
    /// the Trends picker. None in demo mode, whose history has no per-agent series.
    var agentMetrics: [TrendSeries.Metric] {
        guard !demoMode else { return [] }
        let names = configState.securityAgents.map(\.name)
        let edr = SecurityScoreInputs.edrAgentIndex(among: names, chosen: securityPolicy.edrAgent)
            .map { SecurityScoreInputs.agentKey(names[$0]).lowercased() }
        var seen = Set<String>()
        return names.map(SecurityScoreInputs.agentKey).compactMap { name in
            let key = name.lowercased()
            guard !name.isEmpty, key != edr, seen.insert(key).inserted else { return nil }
            return .agent(name)
        }
    }

    /// Every metric the Trends picker can show for this workspace; a Jamf School workspace has
    /// only what its summary measures. Trends offers a mobile metric only where a day carries it.
    var availableMetrics: [TrendSeries.Metric] {
        // Built in steps: one long `+` chain is too slow for the Swift 6.1 type checker.
        var metrics: [TrendSeries.Metric] = []
        if isSchoolWorkspace {
            metrics = TrendSeries.Metric.schoolMetrics
        } else if !environmentProducts.isProtectOnly {
            metrics = TrendSeries.Metric.allCases + TrendSeries.Metric.mobileMetrics
        }
        metrics += productMetrics
        if deploymentMetricsOffered { metrics += TrendSeries.Metric.deploymentMetrics }
        if managementMetricsOffered { metrics += TrendSeries.Metric.managementMetrics }
        if !isSchoolWorkspace && !environmentProducts.isProtectOnly { metrics += agentMetrics }
        return metrics
    }

    /// The Protect, Security Cloud and server-health series this workspace offers.
    private var productMetrics: [TrendSeries.Metric] {
        var metrics: [TrendSeries.Metric] = []
        if protectMetricsOffered { metrics += TrendSeries.Metric.protectMetrics }
        if securityCloudMetricsOffered { metrics += TrendSeries.Metric.securityCloudMetrics }
        if serverHealthMetricsOffered { metrics += TrendSeries.Metric.serverHealthMetrics }
        return metrics
    }

    /// Deployment-health series: the server-health rule (Jamf Pro, not School, never demo).
    var deploymentMetricsOffered: Bool { serverHealthMetricsOffered }

    /// Management Health's four shares: a Jamf Pro workspace with Macs (never School), and the
    /// Jamf Pro demo, whose history carries them. Trends offers one only where a day has it.
    var managementMetricsOffered: Bool {
        environmentProducts.has(.jamfPro) && !isSchoolWorkspace
    }

    /// Server-health series: a Jamf Pro workspace, never demo (no demo history carries them).
    var serverHealthMetricsOffered: Bool {
        !demoMode && environmentProducts.has(.jamfPro) && !isSchoolWorkspace
    }

    /// An environment with Protect; each demo one has a Protect series.
    var protectMetricsOffered: Bool { environmentProducts.has(.protect) }

    /// The mobile, Protect and Security Cloud cards the Overview's picker adds to the Mac ones.
    var scoreCardExtraMetrics: [TrendSeries.Metric] {
        TrendSeries.Metric.mobileMetrics + productMetrics
    }

    /// Likewise for Jamf Security Cloud; of the demo workspaces only the largest has it.
    var securityCloudMetricsOffered: Bool { environmentProducts.has(.securityCloud) }

    /// Whether the Overview shows `metric` as a score card: an agent metric needs its agent
    /// configured (and not counted as EDR), a control card needs its control counted by the
    /// security policy. A stored selection naming one that is not offered is kept, and shows
    /// again when it is.
    func isOffered(_ metric: TrendSeries.Metric) -> Bool {
        isOffered(metric, in: environmentComposition)
    }

    /// `isOffered(_:)` over a given composition: Present reads its own load's, because the
    /// shared store behind `environmentComposition` may not be loaded on a School or Protect-only
    /// workspace.
    func isOffered(_ metric: TrendSeries.Metric, in composition: EnvironmentComposition) -> Bool {
        // A demo workspace offers a mobile, platform-line, Protect or Security Cloud card only
        // where its history has a series.
        if demoMode,
           metric.isMobile || metric.isPlatformLine || metric.isProtect || metric.isSecurityCloud,
           DemoData.trends(for: profile, scope: demoFleetScope)[metric] == nil { return false }
        if metric.isProtect, !protectMetricsOffered { return false }
        if metric.isSecurityCloud, !securityCloudMetricsOffered { return false }
        if metric.isServerHealth, !serverHealthMetricsOffered { return false }
        // Trends series only: never an Overview score card.
        if metric.isDeployment || metric.isManagement { return false }
        guard metric.isOffered(under: securityPolicy, in: composition) else {
            return false
        }
        if case .agent = metric { return agentMetrics.contains(metric) }
        return true
    }

    /// The device types the active environment holds, from its newest daily summary; the demo
    /// fleet has both. The Overview's sections and score cards follow it (mobile spec 3.2).
    var environmentComposition: EnvironmentComposition {
        guard !demoMode else { return DemoData.composition(for: profile) }
        let (newest, previous) = trendStore.newestTwoSummaries
        return EnvironmentComposition(summary: newest, previous: previous)
    }

    /// False until the trend store has read this profile's summaries, so a screen can tell
    /// "not loaded yet" from "loaded and empty" before it acts on the composition. It turns
    /// true when `apply` publishes the summaries, before `backfillHistory` fills older days.
    var summariesLoaded: Bool { demoMode || trendStore.currentProfile == profile }

    /// The score cards the Overview draws: the saved selection that is offered here, or on a
    /// mobile-only environment with none of it offered, the mobile defaults.
    var shownScoreCards: [TrendSeries.Metric] {
        OverviewScoreCards.shown(
            selected: selectedScoreCards, composition: environmentComposition,
            isOffered: isOffered)
    }

    /// Turns a card on or off in the saved selection. Where the mobile defaults stand in for a
    /// selection with nothing offered, they become the selection first, so the change edits
    /// the cards on screen instead of a list that was never shown.
    func setScoreCard(_ metric: TrendSeries.Metric, shown: Bool) {
        // Refused before anything is adopted, so a refusal never edits the stored selection.
        if !shown, OverviewScoreCards.isLastOnMobileOnly(
            metric, shown: shownScoreCards, composition: environmentComposition) { return }
        adoptShownScoreCards()
        if shown {
            if !selectedScoreCards.contains(metric) { selectedScoreCards.append(metric) }
        } else {
            selectedScoreCards.removeAll { $0 == metric }
        }
    }

    /// Moves `metric` to where `neighbour` sits among the saved cards.
    func moveScoreCard(_ metric: TrendSeries.Metric, to neighbour: TrendSeries.Metric) {
        adoptShownScoreCards()
        selectedScoreCards = selectedScoreCards.moving(metric, to: neighbour)
    }

    private func adoptShownScoreCards() {
        let adopted = OverviewScoreCards.adopting(
            selected: selectedScoreCards, composition: environmentComposition,
            isOffered: isOffered)
        if adopted != selectedScoreCards { selectedScoreCards = adopted }
    }

    /// The connections screens group by: the demo's own in demo mode, else this Mac's store.
    var activeConnections: [Connection] { demoMode ? DemoData.connections : connections }
    /// `connectionsUnreadable` for a screen: the demo's connections come from no file.
    var activeConnectionsUnreadable: Bool { !demoMode && connectionsUnreadable }

    /// Re-reads this Mac's connections after the Connection card changed them.
    func reloadConnections() {
        let read = demoMode ? ([], false) : connectionStore.read()
        connections = read.0
        connectionsUnreadable = read.1
    }

    /// Workspaces for the sidebar menu, plus the active profile when it has no folder (right
    /// after onboarding), so the menu always holds the current entry. `profiles` stays whole.
    var workspaceMenuProfiles: [JamfCLIProfile] {
        let workspaces = Set(initializedProfiles.map(\.name))
        return profiles.filter { workspaces.contains($0.name) || $0.name == profile }
    }

    /// The workspaces under their connections, for the sidebar menu.
    var connectionGrouping: ConnectionGrouping {
        ProfileService.connectionGrouping(
            profiles: workspaceMenuProfiles, connections: activeConnections)
    }

    /// True when the active profile has a `config.yaml` on disk under
    /// `~/Jamf-Reports/<profile>/`, a link included (one that leads nowhere is refused as a link,
    /// and "Initialize" would not replace it). Demo profiles always report `true` because
    /// they don't have an on-disk workspace to initialize.
    var isWorkspaceInitialized: Bool {
        if demoMode { return true }
        guard let url = ProfileService.workspaceURL(for: profile) else { return false }
        return ConfigLoader.isPresent(url.appendingPathComponent("config.yaml"))
    }

    /// Profiles with a workspace on disk. An `.error` profile is left out even
    /// when a folder answers to it: a case variant finds the owner's folder, and
    /// the sidebar would count that workspace twice.
    var initializedProfiles: [JamfCLIProfile] {
        if demoMode { return profiles }
        return profiles.filter { profile in
            profile.status != .error && ProfileService.hasWorkspace(profile.name)
        }
    }

    // MARK: Config state

    /// Editable config fields. Binds directly to ConfigView inputs.
    var configState: ConfigState = .defaultState
    /// Non-nil after a save or load error; cleared on success.
    var configError: String?
    /// A `notify:` save the file refused, by profile. The Notifications card makes some saves as
    /// it reloads or goes away, so its own state cannot hold the message; the next save for that
    /// profile that lands clears it.
    var notifySaveRefusals: [String: String] = [:]
    /// Keys the YAML parser auto-healed on load (orphaned sequence items re-attached).
    /// Non-empty means the on-disk file is still malformed until the user saves from Config.
    var configRepairedKeys: [String] = []
    /// The active workspace's `security_policy:` as the app applies it, and each value or key
    /// in a hand-typed block it did not use as written. Loaded with the config; the Scoring
    /// cards edit them through `saveSecurityLevel` and its siblings.
    var securityPolicy: SecurityControlPolicy = .default
    var securityPolicyIssues: [SecurityPolicyIssue] = []
    /// `display.percent_decimals` of the active workspace; one decimal in demo mode.
    var percentFormat: PercentFormat = .standard
    /// The format each workspace last read, so a read that fails keeps that workspace's own
    /// format, whichever workspace was shown in between.
    private var goodPercentFormats: [String: PercentFormat] = [:]

    /// What the screens show for `profile` when its file does not load: its last good format,
    /// else the standard one. A demo workspace can carry a real one's name, so demo mode never
    /// reads the format remembered for it; the entry stays for when the demo ends.
    func rememberedPercentFormat(for profile: String) -> PercentFormat {
        demoMode ? .standard : goodPercentFormats[profile] ?? .standard
    }
    /// The `alerts:` rules' `below` and `above` levels, drawn on the matching Trends chart.
    var alertLevels: [AlertLevel] = []
    /// config.yaml exists and does not decode, so `alertLevels` is empty for that reason.
    var alertLevelsUnreadable = false
    /// Raised when a collect, a Refresh, an in-app background run or a config save ends, so
    /// the Overview's issues reload (`overviewHealthLoadKey`). A `--tick` run in another
    /// process is seen only by an Overview's minute poll (`noteBackgroundRunEnded`).
    private(set) var overviewReloadCount = 0
    /// The profile open when demo mode was turned on, restored when it is turned off.
    @ObservationIgnored private var profileBeforeDemo: String?
    /// A background run in another process ended: the Overview's issues and collecting line
    /// read again.
    func noteBackgroundRunEnded(for profile: String) {
        overviewReloadCount += 1
        completedCollects[profile, default: 0] += 1
    }
    /// Collects of each profile that ended with none of its own still running (the parts of
    /// one collect overlap, so they count once), and background runs seen ending. The Health
    /// Audit reloads on its own profile's count, not on another profile's collect.
    private(set) var completedCollects: [String: Int] = [:]
    /// `charts.story` of the active workspace.
    var chartStory: ChartStory = .standard

    /// The active workspace's chart settings: the story level here, the colours for every
    /// chart on screen. Customize calls it after a save.
    func applyChartOptions(_ options: ChartsOptions) {
        chartStory = options.story
        ChartColourState.shared.colourSet = options.colourSet
    }
    /// The products the active workspace's config.yaml names, read with the config and when
    /// Data Sources connects or disconnects one (`refreshEnvironmentProducts`).
    private var environmentProfiles = EnvironmentProfiles.none
    /// config.yaml is missing or does not decode, so `environmentProfiles` is a guess.
    private var environmentConfigUnreadable = false

    // Last parsed document (preserves unknown keys + original text for round-trip).
    private var _loadedDoc: YAMLCodec.YAMLDocument?
    // config.yaml as configState was read from it; a save refuses once the file differs, and
    // while it is nil (nothing read for this workspace).
    private var _loadedStamp: ConfigFileStamp?
    // Snapshot of state at last load/save.
    private var _savedState: ConfigState?
    /// The workspace `configState` belongs to; nil before the first load.
    private var _configProfile: String?

    /// True when configState has been edited since the last save or load.
    var hasUnsavedChanges: Bool { _savedState != nil && configState != _savedState }

    /// The configured compliance benchmark label for display in UI.
    /// Prefers `compliance.baseline_label` when non-empty; falls back to the first
    /// `platform.compliance_benchmarks` entry when set; otherwise nil (caller
    /// should use a generic fallback like "Compliance Benchmark").
    var complianceBenchmarkLabel: String? {
        let label = configState.baselineLabel.trimmingCharacters(in: .whitespaces)
        if !label.isEmpty { return ConfigSchema.displayText(label) }
        return configState.complianceBenchmarks.first(where: { !$0.isEmpty })
            .map(ConfigSchema.displayText)
    }

    /// The name of the security agent the score counts as EDR (e.g. "CrowdStrike Falcon"),
    /// used to label the EDR metric across the UI: `security_policy.edr_agent` when it names a
    /// configured agent, else the first. Nil when no security_agents are configured —
    /// surfaces fall back to the generic "EDR Agent" label.
    var edrAgentName: String? {
        let names = configState.securityAgents.map(\.name)
        return SecurityScoreInputs.edrAgentIndex(among: names, chosen: securityPolicy.edrAgent)
            .map { names[$0] }
    }

    // MARK: Init

    init(
        demoMode: Bool? = nil,
        tickerRegistrar: any TickerRegistrar = SMAppServiceRegistrar(),
        discoverProfiles: @escaping @MainActor () -> [JamfCLIProfile]
            = { ProfileService.discoverLocal() },
        jamfCLIInstallation: @escaping @MainActor () -> JamfCLIInstaller.Installation?
            = { JamfCLIInstaller.currentInstallation() },
        connectionStore: ConnectionStore = ConnectionStore()
    ) {
        self.connectionStore = connectionStore
        self.tickerRegistrar = tickerRegistrar
        self.discoverProfiles = discoverProfiles
        self.jamfCLIInstallation = jamfCLIInstallation
        // First-launch chooser: an empty real-profile list no longer implies
        // demo mode. Only an explicit `demoMode:` override (tests) or the
        // persisted `forceDemoModeKey` (user previously chose demo) enables
        // it here. `ContentView` routes to `FirstLaunchChooserView` while
        // both `profiles` is empty and `demoMode` is false so the user can
        // make the call before any synthetic data is bound to the app state.
        let userForcedDemo = AppSupport.defaults.bool(forKey: Self.forceDemoModeKey)
        let isDemo = demoMode ?? userForcedDemo
        // Demo mode runs no jamf-cli, and shows neither answer.
        let realProfiles = isDemo ? [] : discoverProfiles()

        self.demoMode = isDemo
        let start = Self.initialProfile(
            in: realProfiles, hasWorkspace: { ProfileService.hasWorkspace($0) })
        self.org = isDemo ? DemoData.org : Self.org(for: start)
        self.profile = isDemo ? DemoData.org.profile : (start?.name ?? DemoData.org.profile)
        self.profiles = isDemo ? DemoData.cliProfiles : realProfiles
        let storedConnections = isDemo ? ([], false) : connectionStore.read()
        self.connections = storedConnections.0
        self.connectionsUnreadable = storedConnections.1
        let list: (schedules: [Schedule], handBuiltUnreadable: String?) = isDemo
            ? (DemoData.scheduledRuns, nil)
            : Self.loadScheduleList(baseProfile: ManagedAutomation.managedBaseProfile(
                profiles: realProfiles, policy: AutomationPolicy.current()))
        self.schedules = list.schedules
        self.handBuiltUnreadable = list.handBuiltUnreadable
        self.customEAs = DemoData.customEAs
        self.selectedScoreCards = Self.loadPersistedScoreCards() ?? Self.defaultScoreCards
        self.overviewLayout = OverviewLayout.parse(
            AppSupport.defaults.string(forKey: Self.overviewLayoutKey))
        let jamfCLI = isDemo ? nil : jamfCLIInstallation()
        self.jamfCLIPath = jamfCLI?.path
        self.jamfCLIVersion = jamfCLI?.version
        self.jamfCLIInstallSource = jamfCLI?.source.label
        self.jamfCLIVerificationFailed = jamfCLI?.codesignVerified == false
        self.jamfCLISpecProVersion = jamfCLI?.specProVersion
        if isDemo { applyDemoConfig() } else { refreshEnvironmentProducts() }
        fleetDevices.resolveChange = { [weak self] filter, rule, policy in
            await self?.resolveChangeFilter(filter, rule: rule, policy: policy)
                ?? ChangeFilterResult(outcome: .cancelled)
        }
        fleetDevices.resolveChangeLog = { [weak self] window, fact in
            await self?.resolveChangeLog(window, fact) ?? ChangeLogMatch()
        }
    }

    /// Managed schedules come from the policy; hand-built from the store.
    nonisolated static func loadSchedules(
        policy: AutomationPolicy = AutomationPolicy.current(),
        store: ScheduleStore = ScheduleStore(),
        baseProfile: String?
    ) -> [Schedule] {
        loadScheduleList(policy: policy, store: store, baseProfile: baseProfile).schedules
    }

    /// `loadSchedules` and why the hand-built part is missing when `schedules.json` cannot be
    /// read: the managed schedules still list, and a screen says the rest are unknown instead of
    /// counting none. The two come from one read, so a list and its reason never disagree.
    nonisolated static func loadScheduleList(
        policy: AutomationPolicy = AutomationPolicy.current(),
        store: ScheduleStore = ScheduleStore(),
        baseProfile: String?
    ) -> (schedules: [Schedule], handBuiltUnreadable: String?) {
        let managed = ManagedAutomation.desiredSchedules(for: policy, baseProfile: baseProfile)
        let read = store.loadWithReason()
        let handBuilt = read.records.map { $0.toSchedule() }
            .sorted { ($0.launchAgentLabel ?? "") < ($1.launchAgentLabel ?? "") }
        return (managed + handBuilt, read.unreadable)
    }

    // MARK: Profile switching

    /// What a screen holds for one workspace: its device rows and verdicts, the change-filter
    /// results and any list or reduce a screen queued for it. Every path that changes the
    /// workspace or the demo state drops it, so the new one never shows the old one's.
    private func clearWorkspaceState() {
        // The screens show this workspace's own format until its load lands, not the last one's.
        percentFormat = rememberedPercentFormat(for: profile)
        pendingAccountNameReduce = nil
        pendingDeviceQuery = nil
        changeFilterCache = [:]
        fleetDevices.clear()
        dropChangeLogReader()
        dropAnotherWorkspacesHeavyTiers()
    }

    private func clearPlatformLens() {
        platformLens = nil
        lensPlatforms = []
    }

    /// Sets the control's list from a load of `loadedProfile`. A load that finished after a
    /// switch carries another workspace's platforms and is ignored.
    func revalidateLens(platforms: [DevicePlatform], for loadedProfile: String) {
        guard loadedProfile == profile else { return }
        lensPlatforms = platforms
        // With fewer than two platforms the control is hidden, so a lens left set could not be
        // cleared by the person who set it.
        if let lens = platformLens, !platforms.contains(lens) || !showsPlatformLens {
            platformLens = nil
        }
    }

    func setProfile(_ id: String) {
        pendingAccountNameReduce = nil
        pendingDeviceQuery = nil
        // An `.error` profile never becomes active: a case variant's paths reach
        // another profile's folder, and Audit and Refresh write there unchecked.
        if profiles.first(where: { $0.name == id })?.status == .error {
            let reason = ProfileService.unusableProfiles(in: profiles.map(\.name))[id]
            toast = Toast(
                message: reason.map { L("\(id) can't be used. \($0.explanation)") }
                    ?? L("\(id) can't be used."),
                style: .danger
            )
            return
        }
        guard ProfileService.isValid(id) else { return }
        let switched = id != profile
        profile = id
        authStatus = nil
        if switched {
            dropToasts()
            refreshWorkspaceHealth()
        }
        clearWorkspaceState()
        if !demoMode {
            org = Self.org(for: profiles.first(where: { $0.name == id }))
            // PR-24: a profile switch backfills the new profile's Refresh-tier
            // data if it's overdue. Debounced in the coordinator so rapid chip
            // cycling doesn't spawn a refresh per intermediate selection.
            observeProfileSwitchRefresh(for: id)
        }
        if !demoMode {
            splitCollectRows = []
            let list = Self.loadScheduleList(baseProfile: id)
            schedules = list.schedules.filter { $0.isMulti || $0.profile == id }
            handBuiltUnreadable = list.handBuiltUnreadable
            Task {
                await loadConfigReportingError()
                await refreshAuthStatus()
            }
        }
    }

    /// The banner's state described the last workspace until the next refresh pass: empty it
    /// now and evaluate the new one (demo mode empties it in the passes themselves).
    private func refreshWorkspaceHealth() {
        AutomationHealthModel.shared.clearWorkspaceState()
        Task {
            await refreshAutomationHealth()
            await refreshDataFreshness()
        }
    }

    /// `loadConfig`, with a failure shown on the Config screen. Launch, a profile switch and
    /// a reload that lands on another profile all need the names, decimals and policy the
    /// screens read; without it they show the defaults until Config is opened.
    func loadConfigReportingError() async {
        do { try await loadConfig() } catch {
            configError = ConfigLoader.screenText(for: error)
        }
    }

    /// Probes `pro auth token` for the active profile and updates `authStatus`.
    /// No-ops in demo mode. Called on profile switch and app launch.
    func refreshAuthStatus() async {
        guard !demoMode else { authStatus = nil; return }
        authStatus = await CLIBridge().tokenStatus(for: profile)
    }

    /// Reload from disk — called from the sidebar refresh and after onboarding.
    /// Respects an explicit user demo-mode preference set via `setDemoMode(_:)`.
    ///
    /// Each outcome starts a health pass that dates the schedule rows and the banner again.
    /// `refreshesHealth: false` is for a caller that awaits its own pass right after
    /// (`applyAutomationPolicy`): a second one is a second scan, and the older of the two
    /// publishes nothing.
    func reloadFromDisk(refreshesHealth: Bool = true) {
        let wasDemo = demoMode
        let userForcedDemo = AppSupport.defaults.bool(forKey: Self.forceDemoModeKey)
        // A demo the operator chose stays one whatever jamf-cli lists, so it is not asked.
        let real = userForcedDemo ? [] : discoverProfiles()
        if real.isEmpty || userForcedDemo {
            demoMode = true
            org = DemoData.org
            profile = DemoData.org.profile
            profiles = DemoData.cliProfiles
            schedules = DemoData.scheduledRuns
            handBuiltUnreadable = nil
            if !wasDemo {
                // As `setDemoMode(true)`: the live workspace's rows, config and health strip
                // would otherwise label the demo until the next load.
                dropToasts()
                clearWorkspaceState()
                AutomationHealthModel.shared.clearWorkspaceState()
                applyDemoConfig()
            }
        } else {
            demoMode = false
            refreshToolStatus()
            profiles = real
            reloadConnections()
            let list = Self.loadScheduleList(baseProfile: ManagedAutomation.managedBaseProfile(
                profiles: real, policy: AutomationPolicy.current()))
            schedules = list.schedules
            handBuiltUnreadable = list.handBuiltUnreadable
            var switched = false
            if let next = Self.activeProfile(keeping: profile, in: real), next != profile {
                profile = next
                switched = true
            }
            if wasDemo || switched {
                clearWorkspaceState()
                dropToasts()
            }
            org = Self.org(for: real.first(where: { $0.name == profile }))
            refreshEnvironmentProducts()
            Task { await refreshAuthStatus() }
            if wasDemo {
                restoreLiveStateAfterDemo(refreshesHealth: refreshesHealth)
            } else if switched {
                // Only on a switch: a reload on the same profile must keep unsaved Config edits.
                Task { await loadConfigReportingError() }
                if refreshesHealth {
                    refreshWorkspaceHealth()
                } else {
                    AutomationHealthModel.shared.clearWorkspaceState()
                }
            } else if refreshesHealth {
                // Same workspace: the rows above come from the policy and the schedule file,
                // which know no next or last run. Only the health pass dates them again, so
                // Refresh, a toggle and a finished Run each start one rather than leave dashes.
                Task { await refreshAutomationHealth() }
            }
        }
    }

    /// Entering demo mode swaps in the demo's config and empties the health strip. Leaving it
    /// once reloaded neither. Until Config opened or the profile changed, the demo's benchmark
    /// and agent labelled the live screens, and Devices scored real Macs against the demo
    /// agent's connected_value. The demo values are dropped first, so a failed load cannot keep
    /// them.
    private func restoreLiveStateAfterDemo(refreshesHealth: Bool) {
        dropLoadedConfig()
        Task {
            await loadConfigReportingError()
            guard refreshesHealth else { return }
            await refreshAutomationHealth()
            await refreshDataFreshness()
        }
    }

    func setDemoMode(_ enabled: Bool) {
        dropToasts()
        clearWorkspaceState()
        AppSupport.defaults.set(enabled, forKey: Self.forceDemoModeKey)
        if enabled {
            if !demoMode { profileBeforeDemo = profile }
            demoMode = true
            org = DemoData.org
            profile = DemoData.org.profile
            profiles = DemoData.cliProfiles
            schedules = DemoData.scheduledRuns
            handBuiltUnreadable = nil
            // The health strip reads a shared model that only the refresh
            // passes reset. Without this, the live tenant's failing kinds and
            // overdue schedules stayed on screen through the whole demo.
            AutomationHealthModel.shared.clearWorkspaceState()
            // The live config stayed loaded: its agent name and benchmark labelled
            // demo screens, and Config's Save reused the real YAML document.
            applyDemoConfig()
        } else {
            // Back to the workspace open before the demo; the reload keeps it if it still exists.
            // A demo the app started in has none, so the reload picks as a launch does.
            profile = profileBeforeDemo ?? ""
            profileBeforeDemo = nil
            reloadFromDisk()
        }
    }

    /// Writes the default config.yaml; false, and nothing written, when one is there by then.
    static func writeDefaultConfig(profile: String) async throws -> Bool {
        try await CLIBridge().ensureWorkspace(
            profile: profile, leavingExistingAsIs: true, onLine: CLIBridge.noOpOnLine)
    }

    /// Move an unparseable `config.yaml` aside and reseed the default from the
    /// bundled example — the "start from scratch" recovery for a config the
    /// engine cannot read (#181). The broken file is never deleted: it is kept
    /// beside the new one as `config.yaml.broken-<timestamp>` for diffing.
    /// When no default could be written the broken file goes back to `config.yaml`, unless
    /// something is at that name by then. `reseed` writes the default and says whether it did
    /// (false for a file another Mac put there first); a test passes one that fails. Returns a
    /// user-facing error message, or nil when the workspace has a config.yaml again.
    func restoreDefaultConfig(
        reseed: @MainActor (_ profile: String) async throws -> Bool
            = WorkspaceStore.writeDefaultConfig
    ) async -> String? {
        guard !demoMode else { return nil }
        guard let workspaceURL = ProfileService.workspaceURL(for: profile) else {
            return L("Invalid profile name.")
        }
        let config = workspaceURL.appendingPathComponent("config.yaml")
        let stamp = Self.backupStampFormatter.string(from: Date())
        let backupName = "config.yaml.broken-\(stamp)"
        // Summarize what the user is about to lose, read from the currently
        // loaded state (the GUI's lenient parse populates it even when the
        // engine can't), so the result toast says what to rebuild.
        let priorSummary = clearedConfigSummary()
        var movedAside = false
        let wrote: Bool
        do {
            // Before the file is moved: a workspaces folder that is a link is judged first.
            try ConfigService.rejectLinkedWorkspacesFolder(for: "restore default config")
            // Present, so a dangling link is moved aside too, and the reseed has a clear name.
            if ConfigLoader.isPresent(config) {
                try FileManager.default.moveItem(
                    at: config, to: workspaceURL.appendingPathComponent(backupName)
                )
                movedAside = true
            }
            wrote = try await reseed(profile)
            guard FileManager.default.fileExists(atPath: config.path) else {
                return Self.resetFailed(
                    L("Could not write the default config."), putBack: movedAside,
                    config: config, backupName: backupName)
            }
        } catch {
            return Self.resetFailed(
                error.localizedDescription, putBack: movedAside, config: config,
                backupName: backupName)
        }
        configError = nil
        await loadConfigReportingError()
        reloadFromDisk()
        guard wrote else {
            toast = Toast(
                message: movedAside
                    ? L("Another config.yaml was already in the workspace, so it was kept and no default was written. Your old file is kept as \(backupName).")
                    : L("Another config.yaml was already in the workspace, so it was kept and no default was written."),
                style: .warning)
            return nil
        }
        toast = Toast(
            message: priorSummary.isEmpty
                ? L("Default config restored — old file kept as \(backupName)")
                : L("Default config restored. Previous config (\(priorSummary)) saved as \(backupName); re-run the CSV → EA guide and Columns scaffold to rebuild from your CSV."),
            style: .success
        )
        return nil
    }

    /// What a failed reset says. The user's file is put back under its own name only while that
    /// name is free, in one step that never replaces what is there; on a share without that step
    /// it stays where it is. The message always says where the file is.
    private static func resetFailed(
        _ reason: String, putBack: Bool, config: URL, backupName: String
    ) -> String {
        guard putBack else { return reason }
        let backup = config.deletingLastPathComponent().appendingPathComponent(backupName)
        do {
            try AtomicInstall.installExclusive(backup, at: config, strict: true)
            return L("\(reason) Your old config.yaml was put back.")
        } catch let error as POSIXError where error.code == .EEXIST {
            return L("\(reason) A config.yaml is there now, so your old one stays as \(backupName).")
        } catch {
            AppLogger.ui.error(
                """
                config reset: the old file could not be put back: \
                \(error.englishDescription, privacy: .private)
                """)
            return L("\(reason) Your old config.yaml was moved aside as \(backupName) and could not be put back.")
        }
    }

    /// Human-readable summary of the customizations the current config carries,
    /// e.g. "1 security agent, 16 custom EAs". Empty when the
    /// loaded state has nothing customized (so callers can omit the clause).
    func clearedConfigSummary() -> String {
        var parts: [String] = []
        let agents = configState.securityAgents.count
        if agents > 0 { parts.append((agents == 1 ? L("\(agents) security agent") : L("\(agents) security agents"))) }
        let eas = configState.customEAs.count
        if eas > 0 { parts.append((eas == 1 ? L("\(eas) custom EA") : L("\(eas) custom EAs"))) }
        let benches = configState.complianceBenchmarks.count
        if benches > 0 { parts.append((benches == 1 ? L("\(benches) benchmark") : L("\(benches) benchmarks"))) }
        return parts.joined(separator: ", ")
    }

    private static let backupStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    /// Call `ScaffoldService.writeMinimalConfig` first so the user gets a workspace
    /// even without jamf-cli auth, then optionally chain a `collect` call when
    /// jamf-cli is available. The two failure modes are reported separately so a
    /// collect failure doesn't masquerade as a workspace-init failure.
    func initializeWorkspace() async {
        guard !demoMode, !isWorkspaceInitialized, !isInitializingWorkspace else { return }
        isInitializingWorkspace = true
        defer { isInitializingWorkspace = false }
        let asked = profile
        workspaceInitMessage = L("Initializing workspace…")
        globalStatus = "initializing workspace · \(asked)"
        let bridge = CLIBridge()
        do {
            let exit = try await bridge.initializeWorkspace(
                profile: asked, onLine: CLIBridge.bufferingOnLine
            )
            guard exit == 0 else {
                workspaceInitFailed(L("Workspace init failed · exit \(exit)"), of: asked)
                return
            }
        } catch {
            workspaceInitFailed(
                L("Workspace init failed · \(error.localizedDescription)"), of: asked)
            return
        }
        globalStatus = nil
        workspaceInitMessage = nil
        reloadFromDisk()
        // Setup suspends, and the collect it chains takes the workspace then shown.
        guard profile == asked, !demoMode else {
            AppLogger.collect.notice(
                "First collect skipped, workspace changed: \(asked, privacy: .private)")
            // No workspace name over demo screens.
            let message = demoMode
                ? L("""
                    The workspace changed before this collect could start, so it did not run.
                    """)
                : L("""
                    Initialized \(asked). The workspace changed, so its data was not collected.
                    """)
            toast = Toast(message: message, style: .info)
            return
        }
        guard bridge.isJamfCLIAvailable else {
            toast = Toast(message: L("Workspace initialized · jamf-cli not installed"), style: .info)
            return
        }
        // The banner that carried this method's progress text disappears the
        // moment init succeeds, so the collect it chains used to run invisibly
        // for minutes on a large tenant. runFirstCollect owns the status-bar
        // line, the Run History record, and the completion toast.
        await runFirstCollect()
    }

    private func workspaceInitFailed(_ message: String, of asked: String) {
        globalStatus = nil
        workspaceInitNote = (asked, message)
        // The banner keeps it for that workspace; a toast would sit over demo screens.
        if !demoMode { toast = Toast(message: message, style: .danger) }
    }

    /// Point the app at a folder that already holds workspaces. Returns nil when
    /// a configured profile has a workspace there, otherwise the message to show.
    /// The root changes either way — it is what the operator asked for.
    func adoptExistingRoot(_ url: URL) -> String? {
        do {
            _ = try WorkspaceRootStore.set(url)
        } catch {
            return L("Couldn't use that folder: \(error.localizedDescription)")
        }
        reloadFromDisk()
        guard !initializedProfiles.isEmpty else {
            return ExistingCLISetupFlow.missingWorkspaceMessage(
                root: WorkspaceRootStore.displayRoot, profiles: profiles.map(\.name)
            )
        }
        Task { await applyAutomationPolicy() }
        return nil
    }

    /// Demo mode runs no jamf-cli; leaving it through `reloadFromDisk` reads the tool.
    func refreshToolStatus() {
        guard !demoMode else { return }
        let jamfCLI = jamfCLIInstallation()
        jamfCLIPath = jamfCLI?.path
        jamfCLIVersion = jamfCLI?.version
        jamfCLIInstallSource = jamfCLI?.source.label
        jamfCLIVerificationFailed = jamfCLI?.codesignVerified == false
        jamfCLISpecProVersion = jamfCLI?.specProVersion
    }

    func checkJamfCLIUpdate() async {
        guard !isUpdatingJamfCLI else { return }
        isUpdatingJamfCLI = true
        jamfCLIUpdateMessage = L("Checking jamf-cli updates...")
        let result = await JamfCLIInstaller().checkForUpdate()
        jamfCLIUpdateMessage = result.message
        jamfCLIUpdateAvailable = result.updateAvailable
        isUpdatingJamfCLI = false
        refreshToolStatus()
    }

    func updateJamfCLI() async {
        guard !isUpdatingJamfCLI else { return }
        isUpdatingJamfCLI = true
        jamfCLIUpdateMessage = L("Updating jamf-cli...")
        let result = await JamfCLIInstaller().update()
        jamfCLIUpdateMessage = result.message
        if !result.refused { jamfCLIUpdateAvailable = false }
        isUpdatingJamfCLI = false
        refreshToolStatus()
    }

    func autoUpdateJamfCLIIfNeeded() async {
        // Demo mode runs no jamf-cli, and Settings disables the update controls there.
        guard !didAutoUpdateJamfCLI, !demoMode else { return }
        didAutoUpdateJamfCLI = true
        guard AppSupport.defaults.bool(forKey: "autoUpdateJamfCLI") else { return }
        await updateJamfCLI()
    }

    // MARK: Config I/O

    /// Load config.yaml for the current profile. Falls back to defaults if the
    /// file doesn't exist yet (new workspace). Other errors are rethrown. The file is read off
    /// the main actor. A profile switch, a demo flip or a newer load while it is read drops the
    /// result (returning normally, with nothing applied): the new state starts its own load or
    /// already holds the file. A write that lands during the read does not drop it; the read is
    /// repeated after the write, so the written values and the rest both come from the file.
    func loadConfig() async throws {
        configRepairedKeys = []
        // A config.yaml under the demo profile's name is not the demo's, and
        // reading it would put real values on demo screens.
        if demoMode {
            refreshEnvironmentProducts()
            applyDemoConfig()
            return
        }
        let started = profile
        // Before the read, which can fail: only the same workspace's last good settings stay.
        if _configProfile != started {
            dropLoadedConfig()
            configError = nil
            _configProfile = started
        }
        configLoadGeneration += 1
        let generation = configLoadGeneration
        let reader = readConfigSources
        var read: WorkspaceConfigRead
        while true {
            let writes = configWriteGeneration
            read = await Task.detached { reader(started) }.value
            guard profile == started, !demoMode, generation == configLoadGeneration
            else { return }
            if writes == configWriteGeneration { break }
        }
        applyEnvironment(read.environment)
        // Applied before the config decode below, which can throw: the loaders never do, and a
        // workspace with no policy (or a profile switch) has to drop the previous one.
        securityPolicy = read.securityPolicy
        securityPolicyIssues = read.securityPolicyIssues
        if let format = read.percentFormat {
            percentFormat = format
            goodPercentFormats[started] = format
        } else {
            // Another workspace's format is not this one's; this one's last good format stays.
            percentFormat = rememberedPercentFormat(for: started)
        }
        alertLevels = read.alertLevels
        alertLevelsUnreadable = read.alertLevelsUnreadable
        applyChartOptions(read.charts)
        do {
            let loaded = try read.loaded.get()
            _loadedDoc = loaded.document
            _loadedStamp = loaded.stamp
            _savedState = loaded.state
            configState = loaded.state
            configError = nil
            configRepairedKeys = loaded.document.repairedKeys.sorted()
            rebuildCustomEAs()
        } catch ConfigService.ConfigError.missingConfig {
            dropLoadedConfig()
            _loadedStamp = .absent
            configError = nil
            configRepairedKeys = []
        }
    }

    /// The defaults in place of a loaded config.yaml. With no stamp, `saveConfig` refuses to
    /// write them until a load says what the workspace holds.
    private func dropLoadedConfig() {
        configState = .defaultState
        _loadedDoc = nil
        _loadedStamp = nil
        _savedState = nil
        rebuildCustomEAs()
    }

    /// Flush current configState to disk atomically. Returns what
    /// the save left as typed, for the Config screen to say. `replacing` writes that one held
    /// block and nothing else (`ConfigService.save`).
    @discardableResult
    func saveConfig(replacing block: String? = nil) async throws -> ConfigSaveReport {
        // Demo edits stay in memory. Writing would create the fictional profile's
        // config.yaml in the real workspaces root, where profile discovery and the
        // background item's all-profiles runs treat it as a real workspace.
        guard !demoMode else { return ConfigSaveReport() }
        guard _configProfile == profile else { throw ConfigService.ConfigError.changedOnDisk }
        guard let stamp = _loadedStamp else {
            // No error yet means the load is still running: the notice offers Reload.
            throw configError.map { ConfigService.ConfigError.doesNotLoad($0) } ?? .changedOnDisk
        }
        let changedFolders = SharedConfigPin.changedFolderKeys(
            before: _savedState.map { ($0.outputDir, $0.archiveDir) },
            after: (configState.outputDir, configState.archiveDir))
        let changedBranding = SharedConfigPin.changedBrandingKeys(
            before: _savedState?.logoPath, after: configState.logoPath)
        let changedPrefix = SharedConfigPin.changedFilePrefixKeys(
            before: _savedState?.filePrefix, after: configState.filePrefix)
        let writtenState = configState
        let saved = try ConfigService.save(
            profile: profile,
            state: writtenState,
            existingDocument: _loadedDoc,
            ifUnchangedSince: stamp,
            replacing: block
        )
        // After the write: a save that throws (changed on disk, a refused value) wrote nothing.
        noteConfigWritten()
        _loadedDoc = saved.document
        _loadedStamp = saved.stamp
        // A folder this save changed was typed on this Mac; one it left alone is not confirmed.
        // Each is confirmed as the file now holds it: the save leaves out a default it never had,
        // so the typed text would not match what the pin compares against.
        // Nor is one in a block left as typed, or written by a Replace, whose confirmation is
        // about the block and names no folder.
        if block == nil,
           let onDisk = SharedConfigPin.current(fromYAML: saved.encoded, profile: profile) {
            let kept = Set(saved.report.keptBlocks)
            let changed = (kept.contains("output") ? [] : changedFolders.union(changedPrefix))
                .union(kept.contains("branding") ? [] : changedBranding)
            confirmSharedConfig(
                changed, written: [
                    .outputDir: onDisk.outputDir, .archiveDir: onDisk.archiveDir,
                    .brandingLogoPath: onDisk.brandingLogoPath, .filePrefix: onDisk.filePrefix,
                ])
        }
        let report = noteSavedBlocks(saved.report, replacing: block)
        configError = nil
        // Re-saving drops the orphaned sequence items, so the healed-keys note clears.
        configRepairedKeys = saved.document.repairedKeys.sorted()
        overviewReloadCount += 1
        return report
    }

    /// The sections other screens write that hold something the app could not read, as the file
    /// is now: a save on another card moves the lines a name can give.
    func heldSections() -> [ConfigHeldBlock] {
        guard !demoMode, _loadedDoc != nil else { return [] }
        // The screen's own cards say why a file does not read.
        guard let file = (try? ConfigService.load(profile: profile).document) ?? _loadedDoc
        else { return [] }
        return ConfigService.heldSections(in: file).map { held in
            var held = notingEdits(held)
            guard !held.isBlocked,
                  let text = try? ConfigService.keptText(of: held.block, in: file),
                  let kept = try? YAMLCodec.decode(text) else { return held }
            held.editsLost = changedSections(from: file, to: kept).filter(hasEdits)
            return held
        }
    }

    private func notingEdits(_ held: ConfigHeldBlock) -> ConfigHeldBlock {
        var held = held
        held.edited = hasEdits(in: held.block)
        return held
    }

    private func hasEdits(in block: String) -> Bool {
        let before = _savedState ?? .defaultState
        var typed = before
        typed.take([block], from: configState)
        return typed != before
    }

    /// The sections on the screen that read differently in `kept`, the file after a Keep.
    private func changedSections(
        from file: YAMLCodec.YAMLDocument, to kept: YAMLCodec.YAMLDocument
    ) -> [String] {
        let (before, after) = (
            ConfigService.readableRoot(of: file), ConfigService.readableRoot(of: kept))
        return ConfigService.screenBlocks.filter { before.value(for: $0) != after.value(for: $0) }
    }

    /// Cuts one of `heldSections` down to what the app read (`ConfigService.keepReadable`). The
    /// file is read again, since these sections feed other screens; the edits on the Config
    /// screen are not written and stay on it, but for a section the Keep makes the file read
    /// differently: the next save would write the old values over that.
    func keepReadable(in block: String) async throws -> ConfigSaveReport {
        guard !demoMode else { return ConfigSaveReport() }
        guard _configProfile == profile, let stamp = _loadedStamp else {
            throw ConfigService.ConfigError.changedOnDisk
        }
        let (started, edits, file) = (profile, configState, _loadedDoc)
        let saved = try ConfigService.keepReadable(
            in: block, profile: started, ifUnchangedSince: stamp)
        noteConfigWritten()
        try await loadConfig()
        guard profile == started, !demoMode else { return ConfigSaveReport() }
        // The edits go back over what this Keep wrote: a file that changed since is refused.
        _loadedStamp = saved.stamp
        configState = edits
        if let file {
            configState.take(changedSections(from: file, to: saved.document), from: saved.state)
        }
        rebuildCustomEAs()
        overviewReloadCount += 1
        return noteSavedBlocks(saved.report, replacing: block)
    }

    /// Only the blocks the save wrote read as saved. What the screen holds for the others stays on
    /// it, unsaved, for a Replace to write, and the report says so.
    private func noteSavedBlocks(
        _ report: ConfigSaveReport, replacing block: String?
    ) -> ConfigSaveReport {
        let before = _savedState ?? .defaultState
        var saved = before
        saved.take(
            // A Keep wrote no value of the screen's.
            block.map { report.keptReadable == nil ? [$0] : [] }
                ?? ConfigService.screenBlocks.filter { !report.keptBlocks.contains($0) },
            from: configState)
        _savedState = saved
        var report = report
        report.savedEdits = saved != before
        report.held = report.held.map(notingEdits)
        if block != nil {
            var others = saved
            others.take(
                ConfigService.screenBlocks.filter { !report.keptBlocks.contains($0) },
                from: configState)
            report.otherEdits = others != saved
        }
        return report
    }

    /// A save on this Mac confirms the shared-config keys it wrote, and only those, each to the
    /// value it wrote.
    private func confirmSharedConfig(
        _ keys: Set<SharedConfigPin.Key>, written: [SharedConfigPin.Key: String]
    ) {
        SharedConfigPin.confirmWritten(written.filter { keys.contains($0.key) }, profile: profile)
    }

    /// Config Doctor's Remove account names: only asks for the confirmation, naming the data
    /// folder (`jamf_cli.data_dir` can lie outside the workspace), read off the main actor.
    func requestAccountNameReduce(profile: String) async {
        // Demo mode reads no workspace; the running check follows the lookup.
        guard !demoMode else { return }
        let (folder, listed) = await Task.detached {
            let merged = SavedCopyFolders.find(
                root: ProfileService.workspacesRoot(), appSupport: AppSupport.directory(),
                dataDirOf: { try? WorkspacePaths.dataDir(workspace: $0) })
            return ((try? WorkspacePaths.dataDir(for: profile))?.path,
                    Set(merged.ready.filter { !$0.keepsNames }.map(\.name)))
        }.value
        guard !demoMode, accountNameReduce == nil else { return }
        pendingAccountNameReduce = PendingAccountNameReduce(
            profile: profile, dataFolder: folder ?? "", merged: listed)
    }

    /// The pass the confirmation dialog's button starts, its one caller, for the workspace the
    /// row named (W9 PR 8). Of the merged folders it changes only `confirmedMerged`, those the
    /// dialog listed. Returns the toast; nil in demo mode or while one runs.
    func runConfirmedAccountNameReduce(
        profile: String, confirmedMerged: Set<String>?,
        deps: ReportEngine.OperatorReduceDependencies = .live
    ) async -> Toast? {
        pendingAccountNameReduce = nil
        guard !demoMode, accountNameReduce == nil,
              let workspace = try? WorkspaceID(validating: profile) else { return nil }
        let run = ReportEngine.AccountNameReduceRun(profile: profile)
        accountNameReduce = run
        defer { accountNameReduce = nil }
        do {
            let outcome = try await ReportEngine.reduceAccountNamesForOperator(
                workspace: workspace, confirmedMerged: confirmedMerged, run: run, deps: deps,
                onLine: { AppLogger.event(.collect, $0.level == .warn ? .error : .notice, $0.text) })
            var waits: [SavedCopyFolders.Wait] = []
            if case .ran(let record) = outcome, record.onlyWaits {
                let appSupport = deps.appSupport
                waits = await Task.detached {
                    SavedCopyFolders.find(
                        root: ProfileService.workspacesRoot(), appSupport: appSupport,
                        dataDirOf: { try? WorkspacePaths.dataDir(workspace: $0) }).waits
                }.value
            }
            return Self.accountNameReduceToast(outcome, waits: waits)
        } catch {
            return Self.collectFailureToast(error, operation: L("Removing account names"))
        }
    }

    func stopAccountNameReduce() { accountNameReduce?.requestStop() }

    /// `waits` is why merged folders are left, read after a run that left nothing else.
    nonisolated static func accountNameReduceToast(
        _ outcome: ReportEngine.OperatorReduceOutcome, waits: [SavedCopyFolders.Wait] = []
    ) -> Toast {
        let wait = ConfigDoctorService.mergedWaitText(waits)
        switch outcome {
        case .ran(let record) where record.complete:
            return Toast(message: record.reduced == 1
                ? L("Account names removed from 1 saved snapshot")
                : L("Account names removed from \(record.reduced) saved snapshots"),
                style: .success)
        case .ran(let record) where record.onlyWaits && wait != nil:
            let removed = record.reduced == 1
                ? L("Account names were removed from 1 saved snapshot.")
                : L("Account names were removed from \(record.reduced) saved snapshots.")
            return Toast(
                message: [removed, wait?.detail].compactMap { $0 }.joined(separator: " "),
                style: .warning)
        case .ran(let record):
            return Toast(
                message: L("Removing account names did not finish (\(record.reduced) reduced, \(record.left) left, \(record.retries) not checked). Choose Remove account names again to continue."),
                style: .warning)
        case .refused(let refusal):
            return Toast(message: accountNameRefusalText(refusal), style: .warning)
        case .lockNotHeld:
            return Toast(
                message: L("Nothing was changed: this Mac could not hold its lock while removing names."),
                style: .warning)
        case .peerClaim(let host):
            return Toast(
                message: L("\(ConfigSchema.displayText(host)) is working in this workspace — try again when it finishes."),
                style: .info)
        }
    }

    nonisolated private static func accountNameRefusalText(
        _ refusal: ReportEngine.AccountNameReduceRefusal
    ) -> String {
        switch refusal {
        case .noDataFolder:
            L("Nothing was changed: this workspace has no data folder yet.")
        case .configUnreadable:
            L("Nothing was changed: config.yaml cannot be read.")
        case .kept:
            L("Nothing was changed: keep_account_names is true in config.yaml.")
        case .notBoolean:
            L("Nothing was changed: keep_account_names is set to something other than true or false, or a line with it could not be read.")
        case .sharedFolderKeeps:
            L("""
                Nothing was changed: another workspace is set to keep account names and \
                shares a snapshot folder with this workspace, or the app could not check all \
                other workspaces (for example, a config.yaml cannot be read).
                """)
        case .storageShared:
            L("Nothing was changed: this workspace is on storage other Macs can reach.")
        }
    }

    /// Each of these writes one setting to config.yaml, then adopts it and re-reads the file's
    /// issues: a saved level clears its own issue and nothing else's. The write is built from
    /// the file, not from `securityPolicy`, so a stale or fallen-back copy cannot overwrite
    /// another key. A failed write throws and leaves the loaded policy as it was. Demo mode
    /// returns without writing; the cards' controls are disabled there too. Each returns what
    /// the write did not keep, for the card's status line.
    @discardableResult
    func saveSecurityLevel(
        _ level: SecurityControlLevel, for control: SecurityControl
    ) throws -> ConfigSaveReport {
        try saveSecuritySetting(.level(level, for: control)) {
            $0 = $0.setting(level, for: control)
        }
    }

    /// Nil removes the key, so FileVault's own level applies.
    @discardableResult
    func saveHardwareLevel(_ level: SecurityControlLevel?) throws -> ConfigSaveReport {
        try saveSecuritySetting(.hardwareLevel(level)) { $0.fileVaultOffHardwareEncrypted = level }
    }

    /// Nil removes the list, so the default factors apply.
    @discardableResult
    func saveScoreFactors(_ factors: [SecurityScoreFactor]?) throws -> ConfigSaveReport {
        try saveSecuritySetting(
            .scoreFactors(factors), requireLoadable: true,
            held: .init(list: securityPolicy.scoreFactors)
        ) {
            // The file's list, not the card's: a name with a line separator is written with a
            // space, and the next save compares the list it holds with the file's.
            $0.scoreFactors = SecurityPolicyConfigLoader.load(profile: profile).scoreFactors
        }
    }

    /// The agent the EDR card describes; nil removes the key, so the first agent counts.
    @discardableResult
    func saveEDRAgent(_ name: String?) throws -> ConfigSaveReport {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = trimmed?.isEmpty == false ? trimmed : nil
        return try saveSecuritySetting(.edrAgent(chosen), requireLoadable: true) {
            $0.edrAgent = chosen
        }
    }

    /// `requireLoadable` is for the two Scoring card writes (the list and the EDR agent): they
    /// refuse a config.yaml that does not load, as the card's own controls are off for one. The
    /// level pickers write one key and are not built from a read, so they are not asked.
    private func saveSecuritySetting(
        _ setting: SecurityPolicyConfigWriter.Setting, requireLoadable: Bool = false,
        held: SecurityPolicyConfigWriter.HeldScoreFactors? = nil,
        adopt: (inout SecurityControlPolicy) -> Void
    ) throws -> ConfigSaveReport {
        guard !demoMode else { return ConfigSaveReport() }
        // The Scoring tab is on the Config screen, whose Save compares config.yaml with the
        // stamp it loaded: this write is the screen's own, so the stamp moves with it. A file
        // that had already changed on disk keeps the old stamp, so that Save still refuses.
        let loadedWasCurrent = (try? ConfigService.configURL(for: profile))
            .map { _loadedStamp?.matches($0) ?? false } ?? false
        let written: (stamp: ConfigFileStamp, report: ConfigSaveReport)
        do {
            written = try SecurityPolicyConfigWriter.save(
                setting, profile: profile, requireLoadable: requireLoadable,
                ifFactorsUnchangedFrom: held)
        } catch ConfigService.ConfigError.changedOnDisk {
            // The list changed since this store read it: take the file's, so the card shows it.
            securityPolicy = SecurityPolicyConfigLoader.load(profile: profile)
            securityPolicyIssues = SecurityPolicyConfigLoader.issues(profile: profile)
            throw ConfigService.ConfigError.changedOnDisk
        }
        noteConfigWritten()
        if loadedWasCurrent { _loadedStamp = written.stamp }
        adopt(&securityPolicy)
        securityPolicyIssues = SecurityPolicyConfigLoader.issues(profile: profile)
        return written.report
    }

    /// The demo workspace's config in place of whatever was loaded before, with
    /// no document to write back to.
    private func applyDemoConfig() {
        configState = DemoData.configState
        _loadedDoc = nil
        _savedState = DemoData.configState
        configError = nil
        configRepairedKeys = []
        securityPolicy = .default
        securityPolicyIssues = []
        percentFormat = .standard
        alertLevels = []
        alertLevelsUnreadable = false
        applyChartOptions(.defaults)
        rebuildCustomEAs()
    }

    /// A write to config.yaml landed and the store took its values: a load whose read began
    /// earlier repeats it rather than applying values older than the write.
    private func noteConfigWritten() { configWriteGeneration += 1 }

    /// After Customize writes `display:`, without reloading the rest of the config. It calls
    /// `applyChartOptions` right after, with nothing suspended between the two.
    func reloadPercentFormat() {
        noteConfigWritten()
        guard !demoMode else { percentFormat = .standard; return }
        // A file that does not load holds no format to adopt: this workspace's last good one stays.
        if let format = DisplayConfigLoader.readPercentFormat(profile: profile) {
            percentFormat = format
            goodPercentFormats[profile] = format
        } else {
            percentFormat = rememberedPercentFormat(for: profile)
        }
    }

    // MARK: Mutations

    func addSecurityAgent() {
        configState.securityAgents.append(ConfigSecurityAgent(name: "New Agent", column: "", connectedValue: ""))
    }

    func removeSecurityAgent(at index: Int) {
        guard configState.securityAgents.indices.contains(index) else { return }
        configState.securityAgents.remove(at: index)
    }

    func addCustomEA() {
        configState.customEAs.append(ConfigCustomEA(
            name: "New EA Sheet",
            column: "",
            type: "text",
            trueValue: "",
            warningThreshold: "80",
            criticalThreshold: "90",
            currentVersions: [],
            warningDays: "30"
        ))
        rebuildCustomEAs()
    }

    func removeCustomEA(at index: Int) {
        guard configState.customEAs.indices.contains(index) else { return }
        configState.customEAs.remove(at: index)
        rebuildCustomEAs()
    }

    func addComplianceBenchmark() {
        configState.benchmarkRowIDs.append(rowCount: configState.complianceBenchmarks.count)
        configState.complianceBenchmarks.append("New Benchmark")
    }

    func removeComplianceBenchmark(at index: Int) {
        guard configState.complianceBenchmarks.indices.contains(index) else { return }
        configState.benchmarkRowIDs.remove(at: index, rowCount: configState.complianceBenchmarks.count)
        configState.complianceBenchmarks.remove(at: index)
    }

    // MARK: Private helpers

    /// Rebuild [CustomEA] display models from configState.customEAs.
    private func rebuildCustomEAs() {
        customEAs = configState.customEAs.map { ea in
            CustomEA(
                name: ea.name,
                column: ea.column,
                type: CustomEA.EAType(rawValue: ea.type) ?? .text,
                warn: Int(ea.warningThreshold),
                crit: Int(ea.criticalThreshold),
                currentVersions: ea.currentVersions.isEmpty ? nil : ea.currentVersions,
                warningDays: Int(ea.warningDays),
                trueValue: ea.trueValue.isEmpty ? nil : ea.trueValue
            )
        }
    }

    // MARK: Sidebar badge helpers

    /// Devices in `profile`'s newest daily summary, from the cache `refreshDeviceCounts()` fills;
    /// nil when there is none. Never touches the disk, so a view body may call it.
    func deviceCount(for profile: String) -> Int? {
        if demoMode {
            guard let index = DemoData.cliProfiles.firstIndex(where: { $0.name == profile })
            else { return nil }
            return DemoData.deviceCount(forProfileAt: index, scope: demoFleetScope)
        }
        return deviceCounts[profile]
    }

    /// Re-reads every listed profile's count off the main actor. The sidebar calls it when the
    /// profile list, the active profile, demo mode or a collect's in-flight state changes.
    func refreshDeviceCounts() async {
        guard !demoMode else { return }
        let names = profiles.map(\.name)
        let counts = await Task.detached(priority: .utility) {
            names.reduce(into: [String: Int]()) {
                $0[$1] = SummaryJSONParser.newestDeviceCount(profile: $1)
            }
        }.value
        guard !demoMode else { return }
        deviceCounts = counts
    }

    /// The mtime of the most recently modified file in the profile's data directory, nil when
    /// there is none. Scans the folder: call it off the main actor.
    nonisolated static func newestSyncDate(profile: String) -> Date? {
        guard let dir = try? WorkspacePaths.dataDir(for: profile),
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else { return nil }
        // `state` is written by every attempt, a failed one included: it is not data.
        return files.filter { $0.lastPathComponent != "state" }.compactMap { url -> Date? in
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }.max()
    }

    /// What the sidebar's "last synced" line is made from. Scans the folder: call it off the
    /// main actor.
    nonisolated static func lastSync(profile: String) -> (newest: Date?, refused: Bool) {
        (newestSyncDate(profile: profile), CollectingSignals.refusal(for: profile) != nil)
    }

    /// The sidebar's relative "last synced" label for `newest` (nil: nothing collected). A
    /// refused data folder was not looked at, so it is not "never synced".
    static func syncLabel(newest: Date?, refused: Bool = false, now: Date = Date()) -> String {
        if refused { return L("Data folder not read") }
        guard let date = newest else { return L("Never synced") }
        let components = Calendar.current.dateComponents([.minute, .hour, .day], from: date, to: now)
        if let days = components.day, days > 0 { return L("Synced \(days)d ago") }
        if let hours = components.hour, hours > 0 { return L("Synced \(hours)h ago") }
        if let minutes = components.minute, minutes > 0 { return L("Synced \(minutes)m ago") }
        return L("Synced just now")
    }

    // MARK: Console deep-links

    /// Returns the Jamf Pro console URL for a computer, or nil if the active
    /// profile has no server URL or the URL is malformed.
    ///
    /// Pattern mirrors JamfDash: `<server>/computers.html?id=<id>&o=r`
    func consoleURL(forComputerID id: Int) -> URL? {
        consoleURL(path: "computers.html", id: id)
    }

    /// Returns the Jamf Pro console URL for a mobile device, or nil if the active
    /// profile has no server URL or the URL is malformed.
    ///
    /// Pattern: `<server>/mobileDevices.html?id=<id>&o=r`
    func consoleURL(forMobileDeviceID id: Int) -> URL? {
        consoleURL(path: "mobileDevices.html", id: id)
    }

    /// Returns the Jamf Pro console URL for a computer group. `isStatic` selects
    /// `staticComputerGroups.html`; otherwise `smartComputerGroups.html`.
    func consoleURL(forComputerGroupID id: Int, isStatic: Bool) -> URL? {
        consoleURL(path: isStatic ? "staticComputerGroups.html" : "smartComputerGroups.html", id: id)
    }

    /// Returns the Jamf Pro console URL for a policy.
    /// Pattern: `<server>/policies.html?id=<id>&o=r`
    func consoleURL(forPolicyID id: Int) -> URL? {
        consoleURL(path: "policies.html", id: id)
    }

    /// Returns the Jamf Pro console URL for a computer configuration profile.
    /// Pattern: `<server>/OSXConfigurationProfiles.html?id=<id>&o=r`
    func consoleURL(forComputerConfigProfileID id: Int) -> URL? {
        consoleURL(path: "OSXConfigurationProfiles.html", id: id)
    }

    /// Returns the Jamf Pro console URL for a mobile-device configuration profile.
    /// Pattern: `<server>/mobileDeviceConfigurationProfiles.html?id=<id>&o=r`
    func consoleURL(forMobileConfigProfileID id: Int) -> URL? {
        consoleURL(path: "mobileDeviceConfigurationProfiles.html", id: id)
    }

    /// String-id convenience: wraps the numeric Int helper. Returns nil if the
    /// string isn't a positive integer.
    func consoleURL(forComputerID id: String) -> URL? {
        Int(id).flatMap { consoleURL(forComputerID: $0) }
    }

    func consoleURL(forMobileDeviceID id: String) -> URL? {
        Int(id).flatMap { consoleURL(forMobileDeviceID: $0) }
    }

    private func consoleURL(path: String, id: Int) -> URL? {
        let rawServer = activeProfileURL()
        guard !rawServer.isEmpty,
              rawServer != "(jamf-cli profile)" else { return nil }
        // `ProfileService.displayURL` stores the profile URL as a bare host
        // (e.g. `acme.jamfcloud.com`) for sidebar display. URLComponents on
        // that yields no scheme, which used to silently fail and break every
        // "Open in Jamf Pro" button. Default to https:// when no scheme is
        // present — Jamf Pro is HTTPS-only.
        let normalized = rawServer.contains("://")
            ? rawServer
            : "https://\(rawServer)"
        guard var components = URLComponents(string: normalized),
              components.scheme?.isEmpty == false,
              components.host?.isEmpty == false else { return nil }
        let separator = components.path.hasSuffix("/") ? "" : "/"
        components.path = components.path + separator + path
        components.queryItems = [
            URLQueryItem(name: "id", value: String(id)),
            URLQueryItem(name: "o", value: "r"),
        ]
        return components.url
    }

    /// The active profile as profile discovery read it from jamf-cli; nil in demo mode. Screens
    /// read its `auth` and `platformLevel` here rather than asking jamf-cli again.
    var activeCLIProfile: JamfCLIProfile? {
        demoMode ? nil : profiles.first { $0.name == profile }
    }

    /// The active workspace is a Jamf School one: its profile logs in to Jamf School
    /// (`school setup`, discovered as `JamfCLIProduct.school`), which is also the profile
    /// `ProfileProductType.detect` routes to School collect.
    var isSchoolWorkspace: Bool { environmentProducts.isSchool }

    /// The sidebar's visibility for the active workspace: the user's hidden tabs, and the tabs
    /// its product cannot fill.
    func tabVisibility(hiddenRaw: String) -> TabVisibility {
        TabVisibility.parse(hiddenRaw).limited(to: environmentProducts)
    }

    /// Whether a count may open the device list. Devices is a core tab, so only the product
    /// decides: a Jamf Protect-only workspace has none.
    var opensDeviceList: Bool { Self.opensDeviceList(environmentProducts) }

    nonisolated static func opensDeviceList(_ products: EnvironmentProducts) -> Bool {
        TabVisibility.parse("").limited(to: products).navigationRefusal(to: .devices) == nil
    }

    /// The products and device types of the active environment; the demo workspace's own in demo
    /// mode (`DemoData.environmentProducts(for:)`). A School
    /// profile whose config.yaml cannot be read is still School, and the Platform API login of a
    /// workspace without `profiles:` is read live from discovery, which fills `auth` late.
    var environmentProducts: EnvironmentProducts {
        if demoMode { return DemoData.environmentProducts(for: profile) }
        var products = EnvironmentProducts.from(
            environmentProfiles, composition: environmentComposition,
            legacyPlatformAuth: activeCLIProfile?.auth?.isPlatform == true)
        if activeCLIProfile?.product == .school && !products.isSchool {
            products.products.remove(.jamfPro)
            products.products.insert(.jamfSchool)
        }
        // The Protect-only twin: a Protect login owns this folder, so there is no Jamf Pro.
        if activeCLIProfile?.product == .protect, environmentConfigUnreadable {
            products.products = [.protect]
        }
        return products
    }

    /// Re-reads which products the active workspace names (`EnvironmentProfiles`).
    func refreshEnvironmentProducts() {
        noteConfigWritten()
        guard !demoMode else {
            environmentProfiles = .none
            environmentConfigUnreadable = false
            return
        }
        applyEnvironment(WorkspaceConfigRead.readEnvironment(profile: profile))
    }

    private func applyEnvironment(_ read: WorkspaceConfigRead.EnvironmentRead) {
        environmentProfiles = read.profiles
        environmentConfigUnreadable = read.configUnreadable
    }

    /// After credentials are saved: a profile's auth method or scope level may have changed, so
    /// the headless cache (`ProfileAuthMethod`) is cleared and the profile list read again.
    func credentialsChanged() {
        ProfileAuthMethod.invalidateCache()
        PlatformTwin.invalidateCache()
        reloadFromDisk()
    }

    /// Server URL for the currently active profile; empty for a Platform API profile, whose URL
    /// is the gateway, not a Jamf Pro console.
    private func activeProfileURL() -> String {
        if demoMode { return org.jamfURL }
        guard let active = profiles.first(where: { $0.name == profile }) else { return "" }
        return Self.consoleServer(
            forProfileURL: active.url, authMethod: active.auth?.rawValue ?? "",
            learnedJamfProURL: connections.lazy.flatMap(\.members)
                .first { $0.profile == active.name }?.jamfProURL)
    }

    /// The host a console link may be built from. A Platform profile (auth method `platform`, or a
    /// Platform gateway host whatever the method says) has none: `*.api.jamfcloud.com` serves
    /// APIs only, so a link there would open nothing.
    /// A platform profile has the Jamf Pro URL its connection learned (`pro
    /// jamf-pro-server-url get`), when it did.
    nonisolated static func consoleServer(
        forProfileURL url: String, authMethod: String, learnedJamfProURL: String? = nil
    ) -> String {
        if JamfCLIAuthMethod(raw: authMethod)?.isPlatform == true {
            return learnedJamfProURL.flatMap { learned in
                let host = URL(string: learned)?.host?.lowercased() ?? ""
                return host.isEmpty || host.hasSuffix(".api.jamfcloud.com")
                    || host.hasSuffix(".apigw.jamf.com") ? nil : learned
            } ?? ""
        }
        let host = url.contains("://") ? (URL(string: url)?.host ?? url) : url
        let lowered = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if lowered.hasSuffix(".api.jamfcloud.com") || lowered.hasSuffix(".apigw.jamf.com") {
            return ""
        }
        return url
    }

    /// The profile a launch or reload opens on: the first one the app can use that has a
    /// workspace, else the first usable one, else the first, so an `.error` profile is active
    /// only when nothing else is.
    nonisolated static func initialProfile(
        in profiles: [JamfCLIProfile], hasWorkspace: (String) -> Bool
    ) -> JamfCLIProfile? {
        profiles.first { $0.status != .error && hasWorkspace($0.name) }
            ?? profiles.first { $0.status != .error } ?? profiles.first
    }

    /// The profile a reload keeps active: the current one while it is still listed and usable.
    /// When it is gone because another workspace holds it as a Platform API, Protect or Security
    /// Cloud login (discovery no longer lists one), that workspace; else `initialProfile`.
    nonisolated static func activeProfile(
        keeping current: String, in profiles: [JamfCLIProfile],
        hasWorkspace: (String) -> Bool = { ProfileService.hasWorkspace($0) },
        connectedProfiles: (String) -> [String] = {
            EnvironmentProfiles.read(workspace: $0).connectedProfiles
        }
    ) -> String? {
        if profiles.contains(where: { $0.name == current && $0.status != .error }) {
            return current
        }
        let owner = profiles.first {
            $0.status != .error && connectedProfiles($0.name).contains(current)
        }
        return (owner ?? initialProfile(in: profiles, hasWorkspace: hasWorkspace))?.name
    }

    private static func org(for profile: JamfCLIProfile?) -> Org {
        let name = profile?.name ?? "jamf-cli"
        let url = profile?.url ?? "(jamf-cli profile)"
        return Org(
            name: name,
            short: String(name.prefix(2)).uppercased(),
            jamfURL: url,
            profile: name,
            apiClient: profile?.authMethod ?? ""
        )
    }

    // MARK: - Concurrent run guard

    /// Check if a generate/collect run is already in progress for the given profile.
    /// Returns true if another run is active, false if it's safe to proceed.
    func isRunInProgress(for profile: String) -> Bool {
        return runInProgressFlags[profile] == true
    }

    /// Mark a profile as having a run in progress. Should be called before starting
    /// any generate/collect operation. Returns true if the flag was successfully set,
    /// false if another run was already in progress.
    func setRunInProgress(for profile: String) -> Bool {
        guard !isRunInProgress(for: profile) else { return false }
        runInProgressFlags[profile] = true
        return true
    }

    /// Clear the run-in-progress flag for a profile. Should be called when a run
    /// completes, regardless of success or failure.
    func clearRunInProgress(for profile: String) {
        runInProgressFlags[profile] = false
    }

    // MARK: - Collect overlap guard

    /// True while a collect — or a generate run, which may collect first — is
    /// in flight for `profile` in this process. The automatic paths stand down.
    func isCollectInFlight(for profile: String) -> Bool {
        (collectsInFlight[profile] ?? 0) > 0 || isRunInProgress(for: profile)
            || coordinatorIsCollecting(for: profile)
    }

    /// True while any collect runs in this process, for any profile: one this store marked
    /// (`beginCollect`, including the automatic ones) or one holding the bridge's lock, as a
    /// jamf-cli update and a report run do too. A manual collect does not start while it is
    /// true.
    var isAnyCollectInFlight: Bool {
        collectsInFlight.values.contains { $0 > 0 } || CLIBridge.holdPurpose != nil
    }

    /// Marks a collect for `profile` as running; `status` is what the status bar shows for it
    /// until the last mark ends.
    func beginCollect(for profile: String, status: String? = nil) {
        collectsInFlight[profile, default: 0] += 1
        if let status { collectStatus = status }
    }

    func endCollect(for profile: String) {
        collectsInFlight[profile] = max(0, (collectsInFlight[profile] ?? 0) - 1)
        if !collectsInFlight.values.contains(where: { $0 > 0 }) { collectStatus = nil }
        // Once per completed collect, as the Health Audit counts: each part of a split collect
        // ending would restart the Overview's live read beside the one the next part starts.
        if collectsInFlight[profile] == 0 {
            completedCollects[profile, default: 0] += 1
            // Screens keyed on this show the open workspace only; a switch moves their keys.
            if profile == self.profile { overviewReloadCount += 1 }
        }
    }
}

// MARK: - Tab routing

/// Routes the active screen. `Tab` is the source of truth for which detail view
/// the `NavigationSplitView` renders, and the title shown in the toolbar.
enum Tab: String, CaseIterable, Identifiable, Hashable {
    case overview, fleet, devices, trends, audit, reports, schedules, runs
    case config, customize, sources, backups, settings, onboarding
    case securityPosture, compliancePosture, complianceBenchmarks
    case patch, updates, ddmBlueprints
    case policyProfile, extensionAttributes
    case outreach, protectDashboard, groupInventory
    case securityCloud
    /// A sidebar row that stands for several parts: Security (Posture, Jamf Protect, Jamf
    /// Security Cloud), Compliance, Patch & OS Updates and Report History. A host is never the
    /// selected tab: a part is (see `landing`).
    case security, compliance, patchUpdates, reportHistory

    var id: String { rawValue }

    /// A stored or posted tab name, with the names of the device screens 2.13 folded into
    /// Devices (Device Lookup, Mobile Devices, Jamf School Devices) read as Devices.
    static func resolving(_ raw: String) -> Tab? {
        switch raw {
        case "deviceLookup", "mobileFleet", "schoolDevices": .devices
        default: Tab(rawValue: raw)
        }
    }

    var label: String {
        switch self {
        case .overview:          L("Overview")
        case .fleet:             L("Fleet")
        case .devices:           L("Devices")
        case .trends:            L("Trends")
        case .audit:             L("Health Audit")
        case .reports:           L("Generated")
        case .schedules:         L("Automation")
        case .runs:              L("Run History")
        case .config:            L("Config")
        case .customize:         L("Customize")
        case .sources:           L("Data Sources")
        case .backups:           L("Backups")
        case .settings:          L("Settings")
        case .onboarding:        L("Onboarding")
        case .securityPosture:   L("Security Posture")
        case .compliancePosture: L("Compliance Posture")
        case .complianceBenchmarks: L("Compliance Benchmarks")
        case .patch:             L("Patch Compliance")
        case .updates:           L("OS Updates")
        case .ddmBlueprints:     L("DDM Blueprints")
        case .policyProfile:     L("Policies & Profiles")
        case .extensionAttributes: L("Extension Attributes")
        case .outreach:          L("Offline Outreach")
        case .protectDashboard:  L("Jamf Protect")
        case .securityCloud:     L("Jamf Security Cloud")
        case .security:          L("Security")
        case .compliance:        L("Compliance")
        case .patchUpdates:      L("Patch & OS Updates")
        case .reportHistory:     L("Report History")
        case .groupInventory:    L("Groups & Searches")
        }
    }

    var sfSymbol: String {
        switch self {
        case .overview:          "house"
        case .fleet:             "rectangle.grid.2x2"
        case .devices:           "laptopcomputer"
        case .trends:            "chart.line.uptrend.xyaxis"
        case .audit:             "shield.checkered"
        case .reports:           "doc.text"
        case .schedules:         "gearshape.2"
        case .runs:              "terminal"
        case .config:            "wrench.and.screwdriver"
        case .customize:         "sparkles"
        case .sources:           "externaldrive"
        case .backups:           "externaldrive.badge.timemachine"
        case .settings:          "gear"
        case .onboarding:        "wand.and.stars"
        case .securityPosture:   "lock.shield"
        case .compliancePosture: "checkmark.shield"
        case .complianceBenchmarks: "list.bullet.clipboard"
        case .patch:             "shippingbox"
        case .updates:           "arrow.down.circle"
        case .ddmBlueprints:     "doc.badge.gearshape.fill"
        case .policyProfile:     "doc.badge.gearshape"
        case .extensionAttributes: "tag.fill"
        case .outreach:          "envelope.badge"
        case .protectDashboard:  "shield.lefthalf.filled"
        case .securityCloud:     "cloud"
        case .security:          "checkmark.shield"
        case .compliance:        "checklist"
        case .patchUpdates:      "arrow.triangle.2.circlepath"
        case .reportHistory:     "clock.arrow.circlepath"
        case .groupInventory:    "rectangle.3.group"
        }
    }

    var badgeIsGold: Bool { self == .trends }

    /// The tabs a Jamf School workspace keeps (2.10): it collects only School data, which no
    /// Jamf Pro screen reads, so it keeps its own Overview and Devices and the screens about the
    /// workspace, its reports and its automation, and Trends, which charts the School daily
    /// summary (`ReportEngine.writeSchoolSummary`), and Fleet, whose platform section builds
    /// from that summary. Applied by `TabVisibility.limited(to:)`, never stored.
    static let schoolTabs: Set<Tab> = [
        .overview, .fleet, .devices, .trends, .reports, .schedules, .runs,
        .config, .sources, .settings, .onboarding,
    ]

    /// Tabs the user cannot hide. These are the bones of the app — hiding
    /// them would break navigation or leave the user without a way back to
    /// configuration. Everything else is toggleable via `TabVisibility`.
    var isCoreTab: Bool {
        switch self {
        case .overview, .devices, .sources, .settings, .onboarding:
            return true
        case .fleet, .trends, .audit, .reports,
             .schedules, .runs, .config, .customize, .backups,
             .securityPosture, .compliancePosture, .complianceBenchmarks,
             .patch, .updates, .ddmBlueprints,
             .policyProfile, .extensionAttributes,
             .outreach, .protectDashboard, .groupInventory, .securityCloud, .security,
             .compliance, .patchUpdates, .reportHistory:
            return false
        }
    }

    /// The part cases a host's sidebar row stands for, in switcher order; empty for any tab
    /// that is not a host.
    var parts: [Tab] {
        switch self {
        case .security: [.securityPosture, .protectDashboard, .securityCloud]
        case .compliance: [.compliancePosture, .complianceBenchmarks]
        case .patchUpdates: [.patch, .updates]
        case .reportHistory: [.reports, .runs]
        default: []
        }
    }

    /// The sidebar row this tab sits under: the host for a part, the tab itself otherwise.
    var host: Tab { Tab.allCases.first { $0.parts.contains(self) } ?? self }

    /// The part a host opens on: the first visible part in switcher order, Jamf Security Cloud
    /// when the fleet is mobile only and it is visible; nil when no part is visible. While the
    /// composition is still `.unknown` it is the first visible part.
    static func defaultPart(
        of host: Tab, visibility: TabVisibility, composition: EnvironmentComposition
    ) -> Tab? {
        let visible = host.parts.filter { visibility.isVisible($0) }
        if composition == .mobileOnly, visible.contains(.securityCloud) { return .securityCloud }
        return visible.first
    }

    /// Where a request to open `target` ends up. The one resolver every writer of the selected
    /// tab goes through, so a host is never selected: a target with no parts is itself; a host
    /// keeps `current` when `current` is one of its visible parts (clicking Security while Jamf
    /// Protect is open keeps Jamf Protect), else its default part, else Overview.
    static func landing(
        _ target: Tab, current: Tab, visibility: TabVisibility, composition: EnvironmentComposition
    ) -> Tab {
        guard !target.parts.isEmpty else { return target }
        if current.host == target, current != target, visibility.isVisible(current) {
            return current
        }
        return defaultPart(of: target, visibility: visibility, composition: composition)
            ?? .overview
    }

    /// The tab to show after the products or the sidebar choices changed: `current` while it
    /// is visible; a hidden part moves to its host's default part; any other hidden tab goes
    /// to Overview. `requested`, a tab asked for by name, stays where the products hide it.
    static func afterVisibilityChange(
        current: Tab, visibility: TabVisibility, composition: EnvironmentComposition,
        requested: Tab? = nil
    ) -> Tab {
        if current == requested || visibility.isVisible(current) { return current }
        guard current.host != current else { return .overview }
        return landing(current.host, current: current, visibility: visibility,
                       composition: composition)
    }

    /// Review's request for Config Doctor, kept while that workspace stays on Audit.
    struct ConfigDoctorHold: Equatable {
        private var workspace: String?

        mutating func ask(for profile: String) { workspace = profile }

        /// Leaving Audit ends the request.
        mutating func landed(on target: Tab) {
            if target != .audit { workspace = nil }
        }

        /// The tab to keep when `profile` settles. Another workspace ends the request, so a
        /// later visit to the one asked about does not bring Audit back.
        mutating func requested(settling profile: String) -> Tab? {
            if workspace != profile { workspace = nil }
            return workspace == nil ? nil : .audit
        }
    }

    /// A labeled group of tabs as they appear in the sidebar. The id, not the translated
    /// label, is its identity: a caseless language can give a heading and a row one string.
    /// Shared by `Sidebar` (rendering) and keyboard-nav helpers (ordering).
    struct NavGroup: Sendable, Identifiable {
        enum ID: String, Sendable, CaseIterable {
            case today, security, operations, reports, configuration
        }

        let id: ID
        let label: String
        let items: [Tab]
    }

    /// Canonical sidebar navigation groups. `Sidebar` renders these directly;
    /// `sidebarOrder` is derived from them so the two cannot diverge. The order and the
    /// grouping are the same in every workspace: a row that its product lacks is absent, never
    /// moved. `.onboarding` is intentionally absent: the sidebar never lists it.
    static var navGroups: [NavGroup] {
        [
            .init(id: .today, label: L("TODAY"),
                  items: [.overview, .fleet, .devices, .trends, .audit]),
            .init(id: .security, label: L("SECURITY"),
                  items: [.security, .compliance]),
            .init(id: .operations, label: L("OPERATIONS"),
                  items: [.patchUpdates, .ddmBlueprints, .policyProfile, .extensionAttributes,
                          .groupInventory, .outreach]),
            .init(id: .reports, label: L("REPORTS"),
                  items: [.reportHistory, .schedules]),
            .init(id: .configuration, label: L("CONFIGURATION"),
                  items: [.config, .customize, .sources, .backups, .settings]),
        ]
    }

    /// Flat ordered list of tabs for Cmd-[ / Cmd-] navigation.
    /// Derived from `navGroups` so sidebar rendering and nav order stay in sync.
    static let sidebarOrder: [Tab] = navGroups.flatMap(\.items)
}

// MARK: - Tab visibility

/// Per-user sidebar visibility preferences. Backed by `@AppStorage("hiddenTabs")`
/// as a comma-separated string of `Tab.rawValue` slugs. Core tabs (see
/// `Tab.isCoreTab`) are never hidden even if their slug appears in storage.
///
/// Lives outside `WorkspaceStore` because visibility is a per-user UX
/// preference, not workspace-bound state — switching profiles shouldn't
/// re-show tabs the user has hidden.
struct TabVisibility: Sendable, Equatable {
    private var hidden: Set<Tab>
    /// Tabs the workspace's product cannot fill (a Jamf School workspace's Jamf Pro tabs).
    /// Not the user's choice: never serialized, and it overrides the core-tab rule.
    private var unavailable: Set<Tab> = []

    init(hidden: Set<Tab> = []) {
        // Core tabs can never be hidden, and a host follows its parts instead of keeping a
        // bit of its own — strip both on construction so downstream code does not check twice.
        self.hidden = hidden.filter { !$0.isCoreTab && $0.parts.isEmpty }
    }

    /// False for a tab the workspace's product cannot fill, whatever the user chose. A host is
    /// available while any of its parts is.
    func isAvailable(_ tab: Tab) -> Bool {
        tab.parts.isEmpty ? !unavailable.contains(tab) : tab.parts.contains(where: isAvailable)
    }

    /// True when this tab should appear in the sidebar. A host shows while any of its parts
    /// does.
    func isVisible(_ tab: Tab) -> Bool {
        guard tab.parts.isEmpty else { return tab.parts.contains(where: isVisible) }
        return !unavailable.contains(tab) && (tab.isCoreTab || !hidden.contains(tab))
    }

    /// Why a jump to `tab` cannot land, or nil when it can. A tile, banner or toast that posts
    /// `.navigateToTab` never moves the window onto a screen the sidebar does not show.
    func navigationRefusal(to tab: Tab) -> String? {
        if !isAvailable(tab) { return L("\(tab.label) is not available for this workspace") }
        if !isVisible(tab) {
            return L("\(tab.label) is hidden; show it in Settings › Sidebar Visibility")
        }
        return nil
    }

    /// The tabs the environment's products can fill, never stored (R5, R6, R8).
    func limited(to environment: EnvironmentProducts) -> TabVisibility {
        var copy = self
        let keep: Set<Tab>
        if environment.isSchool {
            // With Protect, the Backups screen backs Protect up alone (2.12).
            var school = environment.has(.protect)
                ? Tab.schoolTabs.union([.protectDashboard, .backups]) : Tab.schoolTabs
            if environment.has(.securityCloud) { school.insert(.securityCloud) }
            keep = school
        } else if environment.isProtectOnly {
            var protectOnly: Set<Tab> = [
                .overview, .protectDashboard, .trends, .reports, .schedules, .runs, .config,
                .sources, .settings, .onboarding,
            ]
            if environment.has(.securityCloud) { protectOnly.insert(.securityCloud) }
            keep = protectOnly
        } else {
            var out: Set<Tab> = []
            if !environment.has(.platform) { out.insert(.complianceBenchmarks) }
            if !environment.has(.protect) { out.insert(.protectDashboard) }
            if !environment.has(.securityCloud) { out.insert(.securityCloud) }
            // Posture reads the Jamf Pro security report: nothing fills it without Jamf Pro.
            if !environment.has(.jamfPro) { out.insert(.securityPosture) }
            copy.unavailable = out
            return copy
        }
        copy.unavailable = Set(Tab.allCases).subtracting(keep)
        return copy
    }

    /// Toggle a tab's visibility. Core tabs are no-ops.
    mutating func toggle(_ tab: Tab) {
        guard !tab.isCoreTab, tab.parts.isEmpty else { return }
        if hidden.contains(tab) { hidden.remove(tab) }
        else { hidden.insert(tab) }
    }

    /// Show every tab again (used by "Reset to defaults" button).
    mutating func showAll() {
        hidden.removeAll()
    }

    /// Parse from `@AppStorage` string: comma-separated raw values.
    /// Unknown slugs (e.g. tabs removed in a future version) are silently
    /// dropped. Core-tab slugs are stripped via the `init` filter.
    static func parse(_ raw: String) -> TabVisibility {
        let parts = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let tabs = parts.compactMap { Tab.resolving($0) }
        return TabVisibility(hidden: Set(tabs))
    }

    /// Serialize back to `@AppStorage` string. Sorted for stability across
    /// edits so persisted state diffs cleanly.
    func serialize() -> String {
        hidden.map(\.rawValue).sorted().joined(separator: ",")
    }
}

// MARK: - Keyboard navigation helpers

/// Returns the next visible tab after `current` in `Tab.sidebarOrder`, filtered
/// by `visibility`, wrapping at the end of the list.
///
/// - If `current` is not in the ordered list (e.g. `.onboarding`), returns the
///   first visible tab in sidebar order.
/// - Returns `nil` when `visibility` hides every tab in the ordered list
///   (impossible via the public API since core tabs cannot be hidden).
func nextVisibleTab(from current: Tab, in visibility: TabVisibility) -> Tab? {
    let ordered = Tab.sidebarOrder.filter { visibility.isVisible($0) }
    guard !ordered.isEmpty else { return nil }
    guard let idx = ordered.firstIndex(of: current.host) else { return ordered.first }
    return ordered[(idx + 1) % ordered.count]
}

/// Returns the previous visible tab before `current` in `Tab.sidebarOrder`,
/// filtered by `visibility`, wrapping at the start of the list.
///
/// - If `current` is not in the ordered list, returns the first visible tab.
/// - Returns `nil` when `visibility` hides every tab in the ordered list.
/// What Previous Tab (Cmd-[) does: on an open device page it goes back to the list, its one
/// owner of Cmd-[; anywhere else it moves to the previous visible tab.
enum PreviousTabStep: Equatable {
    case closeDevicePage
    case tab(Tab)
    case none
}

func previousTabStep(
    from current: Tab, in visibility: TabVisibility, devicePageOpen: Bool
) -> PreviousTabStep {
    if current == .devices && devicePageOpen { return .closeDevicePage }
    return previousVisibleTab(from: current, in: visibility).map(PreviousTabStep.tab) ?? .none
}

func previousVisibleTab(from current: Tab, in visibility: TabVisibility) -> Tab? {
    let ordered = Tab.sidebarOrder.filter { visibility.isVisible($0) }
    guard !ordered.isEmpty else { return nil }
    guard let idx = ordered.firstIndex(of: current.host) else { return ordered.first }
    return ordered[(idx + ordered.count - 1) % ordered.count]
}

/// Returns the profile at the given zero-based index, or `nil` when out of range.
func profileAt(index: Int, in profiles: [JamfCLIProfile]) -> JamfCLIProfile? {
    guard profiles.indices.contains(index) else { return nil }
    return profiles[index]
}

/// Sidebar collapse state. Persisted via `@AppStorage`. Standard macOS shortcut
/// `⌘0` cycles through the three states.
enum SidebarMode: String, CaseIterable {
    case expanded, compact, hidden

    func next() -> SidebarMode {
        switch self {
        case .expanded: .compact
        case .compact:  .hidden
        case .hidden:   .expanded
        }
    }
}

// MARK: - Toast Model

/// Config Doctor's Remove account names waiting for its confirmation.
struct PendingAccountNameReduce: Equatable, Sendable {
    let profile: String
    /// The data folder's path, empty when it cannot be resolved.
    let dataFolder: String
    /// The ready merged folders whose names are not kept: the only ones the run changes.
    var merged: Set<String> = []
    /// The pass changes files beyond this workspace's.
    var changesMerged: Bool { !merged.isEmpty }
}

struct Toast: Identifiable, Sendable {
    enum Style: Sendable { case info, success, warning, danger }
    /// How long a toast stays up before it clears itself.
    static let displaySeconds: Double = 4
    let id: UUID = UUID()
    let message: String
    let style: Style
    var action: ToastAction? = nil
    /// Shown again after a notice took its place, so VoiceOver has already heard it.
    var isReturn = false

    /// Nil: the toast stays until it is dismissed. A warning, a failure or a button must not be
    /// gone before it is read or reached.
    var displaySeconds: Double? {
        action != nil || style == .warning || style == .danger ? nil : Self.displaySeconds
    }

    /// "Warning" or "Error", for the icon that says it by shape and colour; nil otherwise.
    var severityWord: String? {
        switch style {
        case .warning: StatusMark.word(for: .warn)
        case .danger: StatusMark.word(for: .danger)
        case .info, .success: nil
        }
    }

    var isSevere: Bool { style == .warning || style == .danger }

    /// What VoiceOver is told when the toast appears.
    var spoken: String { [severityWord, message].compactMap(\.self).joined(separator: ", ") }
}

extension Toast {
    /// The toast a `.systemActionDenied` post asks for: an error unless it says otherwise.
    static func denied(_ userInfo: [AnyHashable: Any]?) -> Toast? {
        (userInfo?["message"] as? String).map {
            Toast(message: $0, style: userInfo?["style"] as? Style ?? .danger)
        }
    }

    /// The toast for a report or archive run that wrote its files: green for a clean run, amber
    /// for exit 7 (written without some sheets). `CLIBridge.reportWasWritten` decides whether
    /// there is a toast of this kind at all.
    static func reportWritten(exit: Int32, success: String, withoutSomeSheets: String) -> Toast {
        exit == 0
            ? Toast(message: success, style: .success)
            : Toast(message: withoutSomeSheets, style: .warning)
    }
}

/// A toast's button: a screen to open, posted through `.navigateToTab` like every other jump.
struct ToastAction: Sendable, Equatable {
    let label: String
    let navigation: [String: String]

    static func open(_ tab: Tab, label: String) -> ToastAction {
        ToastAction(label: label, navigation: ["tab": tab.rawValue])
    }

    static var runHistory: ToastAction { .open(.runs, label: L("Open Run History")) }
    static var settings: ToastAction { .open(.settings, label: L("Open Settings")) }
}

extension WorkspaceStore {
    /// Takes down the toast and the one it covers: they spoke of the workspace left.
    func dropToasts() {
        coveredToast = nil
        toast = nil
    }

    /// Waits out a toast's time, then takes it down. A warning, a failure and a toast with a
    /// button have none: they stay until dismissed.
    func expireToast(
        _ shown: Toast,
        sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard let seconds = shown.displaySeconds else { return }
        try? await sleep(.seconds(seconds))
        guard !Task.isCancelled else { return }
        dismissToast(ifShowing: shown.id)
    }

    /// Clears the toast only if it is still the one that was shown, so a timer that outlives
    /// its toast never takes down the toast that replaced it.
    func dismissToast(ifShowing id: UUID) {
        if toast?.id == id { toast = nil }
    }
}
