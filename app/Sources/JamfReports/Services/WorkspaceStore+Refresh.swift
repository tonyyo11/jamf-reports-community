import AppKit
import Foundation

// MARK: - RefreshCoordinator wiring

/// Owns the `RefreshCoordinator` singleton and all call sites that fire into it.
///
/// Keeps `WorkspaceStore.swift` minimally edited: the store exposes `coordinator`
/// for the sidebar UI and calls `triggerRefresh()` from its two mutation points
/// (profile switch and app-foreground notification).
extension WorkspaceStore {

    // MARK: Coordinator accessor

    /// Shared coordinator for the process lifetime.
    ///
    /// Stored as an associated-object on self to avoid adding a stored property to
    /// the `@Observable` class (which would require modifying the primary file's
    /// observation tracking). The coordinator is created once and reused.
    var coordinator: RefreshCoordinator {
        if let existing = objc_getAssociatedObject(self, &WorkspaceStore.coordinatorKey)
            as? RefreshCoordinator
        {
            return existing
        }
        let new = RefreshCoordinator { [weak self] profile, tier in
            guard let self else { throw CancellationError() }
            guard self.coordinatorCollects else { return 0 }
            return try await self.runBackgroundRefresh(profile: profile, tier: tier)
        }
        objc_setAssociatedObject(
            self,
            &WorkspaceStore.coordinatorKey,
            new,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return new
    }

    /// Unforced, like self-repair and catch-up: the coordinator starts it only once the probe
    /// snapshot is past its cadence, so the due check skips only what is fresh, and a source that
    /// keeps timing out keeps its hold (on a 5,900-Mac server a forced run waited on the patch
    /// request each time the app came forward). Collect now still forces.
    nonisolated static let backgroundRefreshForces = false

    /// The coordinator's collect, shown and recorded like every other GUI collect. It holds the
    /// lock that makes Generate refuse, so it must not run unseen (#368). A refusal comes first:
    /// `beginCollect` would replace the status line of the collect that is running.
    func runBackgroundRefresh(profile: String, tier: CollectionTier) async throws -> Int32 {
        if let refusal = generateRefusal() { throw refusal }
        // Exit 0 with the data still stale reads as a failure, so the coordinator backs off.
        let refused = await Task.detached(priority: .utility) { () -> Bool in
            // An undecodable config.yaml would route a School profile as Jamf Pro: no collect.
            let config: ReportConfig?
            do { config = try routingConfig(profile: profile) } catch {
                AppLogger.collect.warning(
                    """
                    Background refresh skipped for \(profile, privacy: .private): \
                    config.yaml does not decode
                    """)
                return true
            }
            return WorkspaceStore.refusedBeforeAutomaticCollect(profile: profile, config: config)
        }.value
        if refused { return 0 }
        beginCollect(for: profile, status: "refreshing data in the background · \(profile)")
        defer { endCollect(for: profile) }
        Self.automaticCollectsRunning.withLock { $0 += 1 }
        defer { Self.automaticCollectsRunning.withLock { $0 -= 1 } }
        let (exit, _) = try await Self.recordingCollect(
            profile: profile, label: Self.appRefreshRunLabel, keep: Self.keptAppRefreshRuns,
            honesty: CollectHonestyWatcher()
        ) { onLine in
            try await ReportEngine.stoppingBetweenSources(profile: profile) {
                try await CLIBridge().collect(
                    profile: profile, tiers: [tier], force: Self.backgroundRefreshForces,
                    onLine: onLine)
            }
        }
        await refreshDataFreshness()
        return exit
    }

    private static var coordinatorKey: UInt8 = 0
    private static var foregroundObserverKey: UInt8 = 0
    private static var periodicRecheckKey: UInt8 = 0

    /// True while the coordinator's own refresh collect runs for `profile`. Reads the
    /// existing coordinator only, so asking never creates one.
    func coordinatorIsCollecting(for profile: String) -> Bool {
        guard let existing = objc_getAssociatedObject(self, &WorkspaceStore.coordinatorKey)
            as? RefreshCoordinator else { return false }
        return CollectionTier.allCases.contains {
            existing.isRefreshing(profile: profile, tier: $0)
        }
    }

    // MARK: Refresh gate

    /// Whether a background refresh may run for `profileSlug`.
    ///
    /// False in demo mode — the demo workspace has no real Jamf data to
    /// fetch — and false for slugs that fail the profile-name validator.
    /// `RefreshCoordinator` has no demo concept, so this gate lives at the
    /// `WorkspaceStore` boundary and both refresh entry points consult it.
    ///
    /// (There is deliberately no `profileSlug != "demo"` check: the demo
    /// profile is `DemoData.org.profile` ("meridian-prod"), not "demo", so
    /// such a literal never matched. `demoMode` is the real gate.)
    func canRefresh(profileSlug: String) -> Bool {
        !demoMode && ProfileService.isValid(profileSlug)
    }

    /// `canRefresh` plus a workspace on disk: an automatic collect never creates the folder of a
    /// profile that has none (D24). A person's own Refresh, Collect now and first collect use
    /// `canRefresh` alone and may initialize one.
    func canRefreshAutomatically(profileSlug: String) -> Bool {
        canRefresh(profileSlug: profileSlug) && ProfileService.hasWorkspace(profileSlug)
    }

    // MARK: Public trigger

    /// Fire a `.refresh`-tier refresh for `profile`, subject to coordinator
    /// backoff/coalescing. No-ops when `canRefreshAutomatically` is false.
    func triggerRefresh(for profileSlug: String) {
        guard canRefreshAutomatically(profileSlug: profileSlug) else { return }
        coordinator.refreshIfStale(profile: profileSlug, tier: .refresh)
    }

    /// Fire a debounced `.refresh`-tier check after a profile switch.
    ///
    /// Routed through `RefreshCoordinator.observeProfileSwitch` (500 ms
    /// debounce) so cycling the sidebar chip through several profiles
    /// doesn't spawn a refresh per intermediate selection. No-ops when
    /// `canRefresh` is false.
    func observeProfileSwitchRefresh(for profileSlug: String) {
        guard canRefreshAutomatically(profileSlug: profileSlug) else { return }
        coordinator.observeProfileSwitch(profileSlug)
    }

    // MARK: Heavy-tier staleness (launch prompt)

    /// Age threshold (days) past which audit data auto-refreshes on launch. The Overview's
    /// heavy-tier prompt judges each tier by its own cadence (`CollectionTier.staleAfter`).
    nonisolated static let heavyTierStaleDays = 2

    /// Populate `staleHeavyTiers` with the .inventory / .scan tiers holding an
    /// expected kind whose newest snapshot is older than its tier's `staleAfter`.
    ///
    /// Heavy tiers are never auto-collected — per-device queries can stall
    /// on-prem Jamf Pro for minutes. The Overview prompt's button is the only
    /// trigger (`runHeavyTierRefresh`).
    func checkHeavyTierStaleness(
        probe: HeavyTierProbe = WorkspaceStore.probeHeavyTiers
    ) async {
        // Counted before the guard: a probe that began earlier must not land after this answer.
        Self.heavyTierRequests += 1
        let request = Self.heavyTierRequests
        guard canRefresh(profileSlug: profile) else {
            staleHeavyTiers = []
            heavyTiersWithNoData = []
            return
        }
        let activeProfile = profile
        let (stale, noData) = await probe(activeProfile, jamfCLIVersion, resolveAuthMethod)
        // A newer check, another workspace or demo mode may have taken over while it ran.
        guard request == Self.heavyTierRequests, profile == activeProfile, !demoMode else { return }
        Self.heavyTierProfile = activeProfile
        staleHeavyTiers = stale
        heavyTiersWithNoData = noData
    }

    private static var heavyTierRequests = 0
    /// The workspace the prompt's answer is for.
    private static var heavyTierProfile: String?

    /// Another workspace's prompt goes at once: its button collects the tiers it names for
    /// whichever workspace is open. Choosing the open one again keeps it.
    func dropAnotherWorkspacesHeavyTiers() {
        guard Self.heavyTierProfile != profile else { return }
        staleHeavyTiers = []
        heavyTiersWithNoData = []
    }

    /// Reads the prompt's answer from disk. Tests inject one to order two answers.
    typealias HeavyTierProbe = @Sendable (
        _ profile: String, _ jamfCLIVersion: String?,
        _ resolveAuth: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved?
    ) async -> (stale: [CollectionTier], noData: Set<CollectionTier>)

    nonisolated static let probeHeavyTiers: HeavyTierProbe = { profile, version, resolveAuth in
        await Task.detached(priority: .utility) {
            let expected = expectedKinds(
                profile: profile, jamfCLIVersion: version, auth: resolveAuth(profile))
            let stale = staleTiers(profile: profile, expectedKinds: expected)
            return (stale, tiersWithNoData(profile: profile, among: stale, expectedKinds: expected))
        }.value
    }

    /// Collect the currently-stale heavy tiers, then re-probe the prompt from
    /// disk. Surfaces progress through `globalStatus` and a completion toast.
    /// `collect` is injectable for tests, like `runTierRefresh`'s.
    func runHeavyTierRefresh(
        collect: @Sendable (String, Set<CollectionTier>,
                            @escaping @Sendable (CLIBridge.LogLine) -> Void)
            async throws -> Int32 = { profile, tiers, onLine in
            try await CLIBridge().collect(
                profile: profile, tiers: tiers, force: true, onLine: onLine
            )
        }
    ) async {
        let tiers = staleHeavyTiers
        guard !tiers.isEmpty, canRefresh(profileSlug: profile) else { return }
        guard let activeProfile = await workspaceToRefresh(
            full: Set(tiers) == Set(CollectionTier.allCases)) else { return }
        let labels = tiers.map(\.displayName).joined(separator: " + ")
        beginCollect(
            for: activeProfile, status: "refreshing \(labels) data · \(activeProfile)")
        defer { endCollect(for: activeProfile) }
        let honesty = CollectHonestyWatcher()
        let outcome: Toast
        do {
            let (exit, recorded) = try await Self.recordingCollect(
                profile: activeProfile, honesty: honesty
            ) { onLine in
                try await collect(activeProfile, Set(tiers), onLine)
            }
            AppLogger.event(.collect, exit == 0 ? .notice : .error,
                            "heavy-tier refresh \(exit == 0 ? "completed" : "exited \(exit)"): \(activeProfile)")
            outcome = Self.refreshToast(
                L("\(labels) data refreshed"), exit: exit, incomplete: honesty.incomplete,
                recorded: recorded)
        } catch {
            outcome = Self.collectFailureToast(error, operation: L("Refresh"))
        }
        // Re-probe rather than clear: exit 0 means the run finished, not that each
        // tier's probe kind landed, so clearing on exit 0 hid the prompt for a tier
        // whose probe kind failed while other kinds landed.
        await checkHeavyTierStaleness()
        // Success or failure, the health strip must describe the run that just
        // happened — before 2.7.0 it kept its launch-time verdict until the app
        // was backgrounded, so a manual refresh appeared to change nothing.
        await refreshDataFreshness()
        // Same ordering as `runTierRefresh`: the caller's button reads "Refreshing…"
        // until this returns.
        toast = outcome
    }

    /// Force-collect the given `tiers` and surface progress through `globalStatus`
    /// and a completion/failure toast. No-ops when `tiers` is empty or `canRefresh`
    /// is false. Modelled on `runHeavyTierRefresh`.
    func runTierRefresh(
        _ tiers: Set<CollectionTier>,
        collect: @Sendable (String, Set<CollectionTier>,
                            @escaping @Sendable (CLIBridge.LogLine) -> Void)
            async throws -> Int32 = { profile, tiers, onLine in
            try await CLIBridge().collect(
                profile: profile, tiers: tiers, force: true, onLine: onLine
            )
        }
    ) async {
        guard !tiers.isEmpty, canRefresh(profileSlug: profile) else { return }
        guard let activeProfile = await workspaceToRefresh(
            full: tiers == Set(CollectionTier.allCases)) else { return }
        beginCollect(for: activeProfile, status: "refreshing data · \(activeProfile)")
        defer { endCollect(for: activeProfile) }
        let honesty = CollectHonestyWatcher()
        let outcome: Toast
        do {
            let (exit, recorded) = try await Self.recordingCollect(
                profile: activeProfile, honesty: honesty
            ) { onLine in
                try await collect(activeProfile, tiers, onLine)
            }
            AppLogger.event(.collect, exit == 0 ? .notice : .error,
                            "refresh \(exit == 0 ? "completed" : "exited \(exit)"): \(activeProfile)")
            outcome = Self.refreshToast(
                L("Data refreshed"), exit: exit, incomplete: honesty.incomplete, recorded: recorded)
        } catch {
            outcome = Self.collectFailureToast(error, operation: L("Refresh"))
        }
        // The Overview scan prompt reads `staleHeavyTiers`, which only the prompt's
        // own button cleared — so a toolbar refresh that collected every tier left
        // it on its launch-time verdict (2.8.0 field pass). Re-probe from disk.
        await checkHeavyTierStaleness()
        await refreshDataFreshness()
        // Callers show "Collecting…" until this returns; a toast posted before the
        // re-probes read "Data refreshed" beside a button still collecting.
        toast = outcome
    }

    /// First full collect for a never-fetched workspace (#181) — the
    /// StaleDataBanner "Collect now" action. Runs every tier so the user gets
    /// a complete starting point (dashboards + the first trend data point)
    /// from one click, then re-probes heavy-tier staleness so the prompt
    /// clears honestly. Failures surface as a toast instead of the silent
    /// RefreshCoordinator backoff that left issue #181's reporter stranded.
    func runFirstCollect(
        collect: @Sendable (String, @escaping @Sendable (CLIBridge.LogLine) -> Void)
            async throws -> Int32 = { profile, onLine in
            try await CLIBridge().collect(
                profile: profile, tiers: Set(CollectionTier.allCases), force: true,
                onLine: onLine
            )
        }
    ) async {
        guard canRefresh(profileSlug: profile) else {
            // Practically unreachable (the banner is suppressed in demo mode),
            // but a button click must never be a silent no-op.
            toast = Toast(message: L("Collect is unavailable for this profile."), style: .info)
            return
        }
        // Every tier, forced, of the active workspace: a full refresh.
        guard let activeProfile = await workspaceToRefresh(full: true) else { return }
        beginCollect(
            for: activeProfile, status: "collecting jamf-cli data · \(activeProfile)")
        defer { endCollect(for: activeProfile) }
        let honesty = CollectHonestyWatcher()
        let outcome: Toast
        do {
            let (exit, recorded) = try await Self.recordingCollect(
                profile: activeProfile, honesty: honesty
            ) { onLine in
                try await collect(activeProfile, onLine)
            }
            outcome = Self.firstCollectToast(
                exitCode: exit, runRecorded: recorded, incomplete: honesty.incomplete)
        } catch {
            outcome = Self.collectFailureToast(error, operation: L("Collect"))
        }
        await checkHeavyTierStaleness()
        await refreshDataFreshness()
        // Same ordering as `runTierRefresh`: the banner reads "Collecting…" until this returns.
        toast = outcome
    }

    // MARK: One collect at a time for manual collects

    /// The workspace a person asked to refresh, once a run in progress lets it start, or nil.
    /// The wait can be long, so a workspace switch or a switch to demo mode ends it. A
    /// scheduled run of that workspace which already stopped for a dropped full request is not
    /// continued (`SplitCollect.continuableStop`), so what it left waits for a later run.
    private func workspaceToRefresh(full: Bool) async -> String? {
        let asked = profile
        let mayStart = await manualCollectMayStart(
            full: full, stillWanted: { self.profile == asked && !self.demoMode })
        guard profile == asked, !demoMode else {
            AppLogger.collect.notice(
                "Manual collect dropped, workspace changed: \(asked, privacy: .private)")
            toast = Toast(
                message: L("""
                    The workspace changed before this collect could start, so it did not run.
                    """),
                style: .info)
            return nil
        }
        return mayStart ? asked : nil
    }

    /// True, after posting the toast, when a manual collect must not start: another live
    /// process — the bundled `--tick` agent — holds the tick lock (#226 5c), or a collect is
    /// already running in this app, for any profile. `CLIBridge.collect` would refuse the
    /// collect anyway; asking first keeps a refused button from touching any state.
    /// `manualCollectMustWait`, except that an automatic collect (a scheduled run in another
    /// process, or this app's own background refresh, self-repair or catch-up) is asked to
    /// stop at its next source (`ManualRefreshRequest`) and waited for, up to
    /// `manualRefreshWait`. True when the collect may start.
    /// `workspace` (the active one when nil) and `full` go into the request, so a run stopped for
    /// a refresh that does not collect everything due in its workspace is continued by the tick.
    /// `full` has no default: only a forced collect of every tier of that workspace is full.
    /// `stillWanted` is asked after each poll; false ends the wait, for the caller to word.
    func manualCollectMayStart(
        workspace: String? = nil, full: Bool, stillWanted: () -> Bool = { true }
    ) async -> Bool {
        let scheduledElsewhere = CLIBridge.collectRefusal() == .tickLockHeld
        let automaticHere = Self.automaticCollectsRunning.withLock { $0 > 0 }
        guard scheduledElsewhere || automaticHere, manualRefreshWait > 0,
              !isWaitingForScheduledRun else {
            return !manualCollectMustWait()
        }
        isWaitingForScheduledRun = true
        ManualRefreshRequest.post(workspace: workspace ?? profile, full: full)
        globalStatus = L("Waiting for the run in progress to finish or reach a stopping point…")
        defer {
            isWaitingForScheduledRun = false
            ManualRefreshRequest.clear()
            globalStatus = nil
        }
        let deadline = Date().addingTimeInterval(manualRefreshWait)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(manualRefreshPoll))
            guard stillWanted() else { return false }
            guard await CLIBridge.collectRefusalOffMain() != nil || isAnyCollectInFlight
                    || Self.automaticCollectsRunning.withLock({ $0 > 0 }) else {
                toast = Toast(
                    message: L("""
                        The run that was in progress has ended, so this refresh can start.
                        """),
                    style: .info)
                return true
            }
        }
        toast = Toast(
            message: L("""
                Another run is still working, here or in another workspace. Look for it in that \
                workspace's Run History, and try again when it finishes.
                """),
            style: .info)
        return false
    }

    func manualCollectMustWait() -> Bool {
        let refusal = CLIBridge.collectRefusal()
            ?? (isAnyCollectInFlight ? CLIBridgeError.collectInProgress : nil)
        guard let refusal else { return false }
        AppLogger.collect.notice(
            "Manual collect refused: \(refusal.englishDescription, privacy: .private)")
        toast = Self.collectFailureToast(refusal, operation: L("Refresh"))
        return true
    }

    /// Why a report must not start now, or nil: a collect or another report running in this
    /// process, for any profile, or a scheduled run holding the lock. A report made during a
    /// collect reads the day's summary beside snapshots the collect has already replaced, so
    /// its figures disagree with each other. A report holds the lock itself
    /// (`CLIBridge.holdingGenerate`), which is what keeps the next collect out.
    func generateRefusal() -> CLIBridgeError? {
        CLIBridge.collectRefusal()
            ?? (isAnyCollectInFlight ? CLIBridgeError.collectInProgress : nil)
    }

    /// `generateRefusal` with its lock probe off the main actor.
    func generateRefusalOffMain() async -> CLIBridgeError? {
        await CLIBridge.collectRefusalOffMain()
            ?? (isAnyCollectInFlight ? CLIBridgeError.collectInProgress : nil)
    }

    /// What Generate says when `generateRefusal` stops it.
    nonisolated static func generateRefusalMessage(_ refusal: CLIBridgeError) -> String {
        let reason = CLIBridge.explainOperationError(refusal, operation: L("Generate"))
        guard refusal != .generateInProgress else { return reason }
        return L("\(reason). A report made while data is collected would mix old and new figures.")
    }

    /// True, after posting why as information, when a report must not start now
    /// (`generateRefusal`). Asked before a save panel opens, so nobody names a file for a run
    /// that is then refused.
    func reportMustWait() -> Bool {
        guard let refusal = generateRefusal() else { return false }
        toast = Toast(message: Self.generateRefusalMessage(refusal), style: .info)
        return true
    }

    /// Starts a report run for `profile`: false, after posting why, when `reportMustWait` or
    /// when the profile already has a run going. The caller ends it with `clearRunInProgress`
    /// and takes the lock itself (`CLIBridge.holdingGenerate`).
    func beginReportRun(for profile: String) -> Bool {
        guard !reportMustWait() else { return false }
        guard setRunInProgress(for: profile) else {
            toast = Toast(
                message: L("Another run is already in progress for profile '\(profile)' — skipped"),
                style: .danger)
            return false
        }
        return true
    }

    /// The toast for a single-format export (PDF, inventory CSV) that threw: a refusal is
    /// information, anything else a failure.
    nonisolated static func exportFailureToast(_ error: Error, operation: String) -> Toast {
        guard CLIBridgeError.isCollectRefusal(error) else {
            return Toast(
                message: L("\(operation) failed · \(error.localizedDescription)"), style: .danger)
        }
        return collectFailureToast(error, operation: operation)
    }

    /// The toast for a GUI collect that threw. A refusal — a tick holding the lock, or another
    /// collect running here — is not a failure, so it is not shown as one.
    nonisolated static func collectFailureToast(_ error: Error, operation: String) -> Toast {
        let refused = CLIBridgeError.isCollectRefusal(error)
        return Toast(message: CLIBridge.explainOperationError(error, operation: operation),
                     style: refused ? .info : .danger)
    }

    /// Where a GUI collect's warning lines can be read: Run History only for a run a
    /// `ScheduledRunRecorder` wrote, otherwise the in-app log (`CLIBridge.bufferingOnLine`).
    enum WarningsDestination: Sendable {
        case runHistory, settingsLogging

        var pointer: String {
            switch self {
            case .runHistory: L("see Run History")
            case .settingsLogging: L("see Settings › Logging")
            }
        }

        var action: ToastAction {
            switch self {
            case .runHistory: .runHistory
            case .settingsLogging: .settings
            }
        }
    }

    /// The toast for a GUI collect that exited 0, which does not mean every source landed:
    /// `incomplete` (`CollectHonestyWatcher`) is what Run History reads as Partial.
    nonisolated static func collectCompletedToast(
        _ message: String, incomplete: Bool, warningsAt: WarningsDestination
    ) -> Toast {
        guard incomplete else { return Toast(message: message, style: .success) }
        return Toast(
            message: L("Refresh finished with warnings — \(warningsAt.pointer)"), style: .warning,
            action: warningsAt.action)
    }

    /// `sink`, after feeding each run line to `honesty`.
    nonisolated static func observing(
        _ honesty: CollectHonestyWatcher,
        then sink: @escaping @Sendable (CLIBridge.LogLine) -> Void
    ) -> @Sendable (CLIBridge.LogLine) -> Void {
        { line in
            honesty.observe(line.text)
            sink(line)
        }
    }

    /// Run History label for every collect the app starts itself: the first collect, a Refresh
    /// button, a heavy-tier prompt and the banner's Collect now. One reserved label with no
    /// profile part, so it can never be a schedule's (`LaunchAgentWriter.label(for:)` always
    /// writes `<prefix>.<profile>.<slug>` and `ManagedAutomation` `<prefix>.multi.<slug>`), and
    /// no schedule's "Last Run", overdue check or retry reads its `_status.json`. Must carry the
    /// LaunchAgent label prefix or `ScheduledRunRecorder.init` rejects it and the run goes
    /// unrecorded.
    nonisolated static var appCollectRunLabel: String {
        "\(LaunchAgentWriter.labelPrefix).manual-collect"
    }

    /// App-started collect records kept per workspace. Like `TickFailureLog.keptRecords`, a cap
    /// so a button pressed often cannot push schedule runs out of the recorder's window.
    nonisolated static let keptAppCollectRuns = 20

    /// The label of the background refresh's record; Run History names it "Background refresh".
    nonisolated static var appRefreshRunLabel: String {
        "\(LaunchAgentWriter.labelPrefix).background-refresh"
    }

    /// Fewer than a person's collects: it can run on each return to the app, and schedule runs
    /// must stay inside the recorder's 50 logs per workspace.
    nonisolated static let keptAppRefreshRuns = 10

    /// Runs a GUI collect with its lines fed to the in-app log, `honesty` and a Run History
    /// record under `appCollectRunLabel`, which `runFirstCollect` has always written.
    /// `recorded` is false when the record could not be opened: the run still goes ahead and
    /// the toast then names the in-app log. A collect that is refused ends no record,
    /// since nothing ran. Main-actor like its callers, so their non-`Sendable` collect closures
    /// stay in one isolation domain.
    @MainActor
    static func recordingCollect(
        profile: String,
        label: String = appCollectRunLabel,
        keep: Int = keptAppCollectRuns,
        honesty: CollectHonestyWatcher,
        _ run: (@escaping @Sendable (CLIBridge.LogLine) -> Void) async throws -> Int32
    ) async throws -> (exit: Int32, recorded: Bool) {
        let recorder: ScheduledRunRecorder?
        if let workspace = ProfileService.workspaceURL(for: profile) {
            recorder = await ScheduledRunRecorder.opened(workspace: workspace, label: label)
        } else {
            recorder = nil
        }
        // After the record is open, sparing it: a workspace the recorder refused loses no log.
        if let recorder, let logs = try? WorkspacePaths.runHistoryDir(for: profile) {
            ScheduledRunRecorder.pruneRunLogs(
                in: logs, keep: keep - 1, label: label, sparing: recorder.logURL)
        }
        if recorder == nil {
            AppLogger.cli.warning(
                "Collect run recorder unavailable — this run will not appear in Run History"
            )
        }
        // The collect's attention items name this run, so Run History can open on it.
        return try await AttentionLog.recording(profile: profile) {
            if let recorder {
                AttentionLog.current?.record(
                    into: recorder.statusURL, runLog: recorder.logURL.lastPathComponent)
            }
            do {
                let exit = try await run(observing(honesty, then: { line in
                    CLIBridge.bufferingOnLine(line)
                    recorder?.record(line.text)
                }))
                recorder?.finish(
                    outcome: honesty.reportOutcome(exitCode: exit),
                    exitCode: exit)
                return (exit, recorder != nil)
            } catch {
                if CLIBridgeError.isCollectRefusal(error) {
                    recorder?.discard()
                } else {
                    recorder?.record("[error] \(ConfigLoader.unreadableText(for: error))")
                    recorder?.finish(
                        outcome: .failed, exitCode: 1,
                        failureCause: RunFailureCause(error: error))
                }
                throw error
            }
        }
    }

    /// The toast for a finished Refresh: the success or warnings text on exit 0, otherwise the
    /// exit code and where the run's lines can be read.
    nonisolated static func refreshToast(
        _ message: String, exit: Int32, incomplete: Bool, recorded: Bool
    ) -> Toast {
        let destination: WarningsDestination = recorded ? .runHistory : .settingsLogging
        guard exit == 0 else {
            return Toast(
                message: L("Refresh finished with exit \(exit) — \(destination.pointer)"),
                style: .danger)
        }
        return collectCompletedToast(message, incomplete: incomplete, warningsAt: destination)
    }

    /// Exit-code triage for the first-collect toast. Only exit 3 blames
    /// credentials — exit 1 is usually partial per-kind failures, and blaming
    /// auth sent the #181 field tester to the wrong page.
    nonisolated static func firstCollectToast(
        exitCode: Int32, runRecorded: Bool = true, incomplete: Bool = false
    ) -> Toast {
        if exitCode == 0 {
            // Context-neutral: this path also serves CollectNowBanner on every
            // collect-fed screen, not just the first-run flow.
            return collectCompletedToast(
                L("Collection complete"), incomplete: incomplete,
                warningsAt: runRecorded ? .runHistory : .settingsLogging)
        }
        if exitCode == CLIBridge.exitCodeUnauthorized {
            return Toast(
                message: L("Collect failed — jamf-cli credentials expired; re-authenticate from Settings → Connections"),
                style: .danger, action: .settings
            )
        }
        // Only point at Run History when this run was actually recorded;
        // otherwise the failing commands live in the app log, not a run log.
        let tail = runRecorded
            ? L("see Run History for the failing commands")
            : L("check the app log")
        return Toast(
            message: L("Collect finished with errors (exit \(exitCode)) — \(tail)"),
            style: .danger, action: runRecorded ? .runHistory : nil
        )
    }

    /// Run a Health Audit in the background when the cached audit snapshot is
    /// older than `heavyTierStaleDays`. Part of the launch-time freshness
    /// sweep — audit is a configuration-analysis call (no per-device
    /// enumeration), so unlike the heavy tiers it is safe to run unprompted.
    ///
    /// `autoAuditRefreshInFlight` dedups re-entry: rapid profile switches or
    /// repeated launch-task firings must not stack concurrent audit runs. The
    /// whole function is `@MainActor` and the flag is checked-then-set with no
    /// `await` between, so the guard is race-free. `audit` is injectable so
    /// tests can control timing without spawning a real subprocess.
    func autoRefreshAuditIfStale(
        audit: @Sendable (String) async throws -> Int32 = { profile in
            try await CLIBridge().audit(profile: profile, category: nil, onLine: CLIBridge.noOpOnLine)
        }
    ) async {
        guard !autoAuditRefreshInFlight else { return }
        guard canRefreshAutomatically(profileSlug: profile) else { return }
        // `pro audit` is Jamf Pro's; a School workspace has none to refresh (2.10).
        guard !isSchoolWorkspace else { return }
        autoAuditRefreshInFlight = true
        defer { autoAuditRefreshInFlight = false }

        let activeProfile = profile
        let threshold = TimeInterval(Self.heavyTierStaleDays) * 86_400
        // Reads config.yaml, so off the main actor; a Protect-only workspace has no `pro audit`.
        let staleReason = await Task.detached(priority: .utility) { () -> String? in
            guard !EnvironmentProfiles.read(workspace: activeProfile)
                .showsProtectOnly(workspace: activeProfile, persist: true)
            else {
                return nil
            }
            // `audit` turned off in this workspace: the sweep must not run it behind the switch.
            // A display read: an unreadable file lists none, and `audit` then refuses it.
            let typed = ProfileService.workspaceURL(for: activeProfile).flatMap {
                try? ConfigLoader.load(from: $0.appendingPathComponent("config.yaml"))
            }?.jamfCli?.collectSkip
            // A refused data folder saves no audit, and would read as one never run.
            guard !SharedConfigPin.collectSkip(configured: typed, profile: activeProfile)
                .contains("audit"),
                let dataDir = WorkspacePaths.dataDirOrLog(for: activeProfile, category: .collect)
            else { return nil }
            // A newest audit that cannot be read is not fresh whatever its date: the screen and
            // the report say "not read", and only a replacement ends that.
            if FileManager.newestSnapshotIsNotAList(kinds: ["audit"], in: dataDir) {
                return "cannot be read"
            }
            let old = Self.newestSnapshotAge(profile: activeProfile, kind: "audit")
                .map { $0 >= threshold } ?? true
            return old ? "older than \(Self.heavyTierStaleDays) days" : nil
        }.value
        guard let staleReason, profile == activeProfile else { return }

        AppLogger.cli.info("Launch freshness sweep: audit data \(staleReason) — refreshing")
        do {
            _ = try await audit(activeProfile)
        } catch {
            AppLogger.cli.warning(
                "Launch audit refresh failed: \(error.englishDescription, privacy: .private)"
            )
        }
    }

    /// Heavy tiers holding an expected kind whose newest snapshot is older than
    /// `threshold` (nil: its tier's `staleAfter`), or that never landed (#181: once the workspace directory
    /// exists, the prompt is the only heavy-collect affordance a fresh workspace
    /// has; a missing workspace is the Overview init banner's job). Only
    /// `expectedKinds` count, and not one whose last failure repeats on retry,
    /// so neither a kind the profile never collects nor one it cannot collect
    /// holds the prompt up. A tier with none is never stale.
    nonisolated static func staleTiers(
        profile: String,
        olderThan threshold: TimeInterval? = nil,
        expectedKinds: [String],
        now: Date = Date()
    ) -> [CollectionTier] {
        // A refused data folder is not missing data: the refresh this prompts would refuse the
        // same folder, and the collecting line names it.
        guard WorkspacePaths.dataDirOrLog(for: profile, category: .collect) != nil else {
            return []
        }
        let exists = workspaceExists(profile: profile)
        return [CollectionTier.inventory, .scan].filter { tier in
            let stale = staleKinds(profile: profile, tier: tier, expectedKinds: expectedKinds,
                                   olderThan: threshold, now: now)
            return !stale.aged.isEmpty || (exists && !stale.neverLanded.isEmpty)
        }
    }

    /// Among `tiers`, those stale only through kinds that failed and never landed, in a
    /// workspace that collected recently, as opposed to never-attempted or aged-out data.
    /// Lets the prompt say "couldn't be collected" instead of the contradictory "missing"
    /// right after a successful first collect.
    nonisolated static func tiersWithNoData(
        profile: String, among tiers: [CollectionTier],
        expectedKinds: [String], olderThan threshold: TimeInterval? = nil, now: Date = Date()
    ) -> Set<CollectionTier> {
        guard workspaceCollectedRecently(profile: profile, now: now) else { return [] }
        return Set(tiers.filter { tier in
            let stale = staleKinds(profile: profile, tier: tier, expectedKinds: expectedKinds,
                                   olderThan: threshold, now: now)
            return !stale.neverLanded.isEmpty && stale.aged.isEmpty
                && stale.failed.isSuperset(of: stale.neverLanded)
        })
    }

    /// A tier's stale kinds by why; `failed` is the never-landed ones with a recorded failure.
    private struct StaleKinds {
        var neverLanded: [String] = []
        var aged: [String] = []
        var failed: Set<String> = []
    }

    /// `tier`'s expected kinds that are stale. A kind whose last failure cannot succeed on
    /// retry is left out: the health banner names it with its cause, and this prompt's button
    /// would only force the tier again. A kind no collect has tried counts only when none of
    /// its tier's has been: a source added since the last collect is not a failed one.
    private nonisolated static func staleKinds(
        profile: String, tier: CollectionTier, expectedKinds: [String],
        olderThan threshold: TimeInterval?, now: Date
    ) -> StaleKinds {
        let state = (try? WorkspacePaths.stateDir(for: profile)).map(StateFileStore.init)
        var found = StaleKinds()
        var untried: [String] = []
        var anyTried = false
        for kind in expectedKinds where CollectionTier.tier(forReport: kind) == tier {
            if let state, lastFailureRepeatsOnRetry(kind, in: state) {
                anyTried = true
            } else if let age = newestSnapshotAge(profile: profile, kind: kind, now: now) {
                anyTried = true
                if age >= threshold ?? tier.staleAfter { found.aged.append(kind) }
            } else if let state, state.wasAttempted(report: kind) {
                anyTried = true
                found.neverLanded.append(kind)
                if state.lastRun(report: kind) == nil, state.failures(report: kind) != nil {
                    found.failed.insert(kind)
                }
            } else {
                untried.append(kind)
            }
        }
        if !anyTried { found.neverLanded = untried }
        return found
    }

    /// The kinds `profile` is expected to collect, from the inputs the health
    /// strip reads: the skip-expensive toggle, `jamf_cli.collect_skip`, the
    /// profile's auth method and the jamf-cli version (for gated sources). The Protect kinds are
    /// expected only where `collect` would run Protect: the pin allows `protect.profile` and
    /// that login is not another product. Off the main actor: resolving can run `config list`.
    nonisolated static func expectedKinds(
        profile: String, jamfCLIVersion: String?, auth: ProfileAuthMethod.Resolved?,
        protectResolved: (String) -> ProfileAuthMethod.Resolved? = { ProfileAuthMethod.resolve(profile: $0) },
        securityCloudResolved: (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        },
        protectPinAllows: (_ profile: String, _ name: String) -> Bool = {
            SharedConfigPin.protectAllowed(profile: $0, name: $1)
        },
        securityCloudPinAllows: (_ profile: String, _ name: String) -> Bool = {
            SharedConfigPin.securityCloudAllowed(profile: $0, name: $1)
        }
    ) -> [String] {
        // A display read, for the health strip: the nil case below already drops the Jamf Pro
        // kinds for a School or Protect login. Collects route on `routingConfig`, which throws.
        let config = ProfileService.workspaceURL(for: profile).flatMap {
            try? ConfigLoader.load(from: $0.appendingPathComponent("config.yaml"))
        }
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        let protectCollected = environment.protect.map {
            protectPinAllows(profile, $0) && protectResolved($0)?.protectRefusal(profile: $0) == nil
        } ?? false
        // Jamf Pro's fleet sides; School, Protect and Security Cloud are not affected.
        let isSchool = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        let fleet = environment.isProtectOnly || isSchool
            ? FleetState.unknown
            : FleetState.load(dataDir: try? WorkspacePaths.dataDir(for: profile))
        let collectSkip = SharedConfigPin.collectSkip(
            configured: config?.jamfCli?.collectSkip, profile: profile,
            protectOnly: environment.isConfirmedProtectOnly(workspace: profile), fleet: fleet)
        let protectKinds = DataFreshnessHealth.protectKinds.filter {
            !collectSkip.contains($0) && ReportEngine.jamfCLIAllows($0, installed: jamfCLIVersion)
        }
        // Security Cloud follows an MDM collect where `CollectRouter` would run it.
        let securityCloudCollected = environment.securityCloud.map {
            securityCloudPinAllows(profile, $0)
                && securityCloudResolved($0)?.securityCloudRefusal(profile: $0) == nil
        } ?? false
        let securityKinds = securityCloudCollected
            && !collectSkip.contains(ReportEngine.securityRiskKind)
            ? DataFreshnessHealth.securityCloudKinds : []
        // A Protect-only environment collects Protect alone (P8); unconfirmed on this Mac (a
        // peer's edit, which `protectCollected` checks), it expects nothing.
        if environment.isProtectOnly {
            return protectCollected ? protectKinds : []
        }
        // config.yaml unreadable and the login known to be School or Protect: no Jamf Pro kinds.
        if config == nil, let product = auth?.product, !product.canBeProWorkspace { return [] }
        // A Jamf School workspace runs `schoolCollect`, which lands none of the Jamf Pro kinds,
        // so judging it by them only raised alarms (2.10). Protect follows a School collect as
        // it follows a Pro one (2.11), so its kinds still count, and so does `sofa`, which a
        // School collect fetches as a Pro one does unless `collect_skip` lists it. Its own kinds count
        // too (#207), less `school-blueprints`, which needs Platform fields.
        if isSchool {
            // A jamf-cli below a source's floor does not run it, so the strip does not expect it.
            let schoolKinds = DataFreshnessHealth.schoolKinds.filter {
                !collectSkip.contains($0) && ReportEngine.jamfCLIAllows($0, installed: jamfCLIVersion)
            }
            return schoolKinds
                + (collectSkip.contains(ReportEngine.sofaKind) ? [] : [ReportEngine.sofaKind])
                + (protectCollected ? protectKinds : []) + securityKinds
        }
        // The Platform kinds follow the same route `collect` takes, so the strip never expects
        // what collect will not run, nor judges them by the workspace login's auth method.
        let route = WorkspaceID(profile).map {
            ReportEngine.platformRoute(config: config, workspace: $0)
        } ?? .workspaceProfile
        let platform = EnvironmentProfiles.platformInputs(
            route: route, workspace: profile, workspaceAuth: auth,
            resolve: { ProfileAuthMethod.resolve(profile: $0) })
        return expectedKinds(
            skipExpensive: AppSupport.defaults.bool(forKey: "skipExpensiveCollections"),
            authMethod: platform.auth?.authMethod,
            tenantLevel: platform.auth?.isTenantLevel == true,
            collectSkip: collectSkip,
            jamfCLIVersion: jamfCLIVersion,
            protectConnected: protectCollected,
            securityCloudConnected: !securityKinds.isEmpty,
            platformUnavailable: platform.unavailable != nil,
            skippedSides: fleet.skipped,
            workspaceAuthIsPlatform: JamfCLIAuthMethod(raw: auth?.authMethod)?.isPlatform == true,
            advisory: Set(StateFileStore.advisoryCauses(profile: profile).keys),
            optIn: SharedConfigPin.collectOptIn(
                configured: config?.jamfCli?.collectOptIn, profile: profile),
            platformRunsSeparately: route.runsSeparately(from: profile)
        )
    }

    /// True when any snapshot kind has a file newer than `interval` —
    /// evidence that a collect ran recently.
    nonisolated static func workspaceCollectedRecently(
        profile: String, within interval: TimeInterval = 86_400, now: Date = Date()
    ) -> Bool {
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: dataDir, includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else { return false }
        return entries.contains { entry in
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            else { return false }
            guard let age = newestSnapshotAge(
                profile: profile, kind: entry.lastPathComponent, now: now)
            else { return false }
            return age <= interval
        }
    }

    /// True when the profile's workspace directory exists on disk.
    nonisolated static func workspaceExists(profile: String) -> Bool {
        guard let root = ProfileService.workspaceURL(for: profile) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Age in seconds of the newest snapshot under
    /// `<workspace>/jamf-cli-data/<kind>/`, or nil when none exist. JSON, except
    /// jamf-cli's dashboard, the one kind saved as a page. Only a regular file counts (`lstat`,
    /// so a link a peer planted does not make a kind look fresh), chosen and dated the way the
    /// pickers do: the stamp in the name, mtime only for a file with none. A file dated more than
    /// `SharedWorkspace.clockSkewTolerance` ahead of `now` is left out: a peer can name one
    /// `..._29991231T000000.json`, which would read as fresh forever.
    nonisolated static func newestSnapshotAge(
        profile: String, kind: String, now: Date = Date()
    ) -> TimeInterval? {
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile),
              let dir = try? WorkspacePaths.confinedFolder([kind], under: dataDir),
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return nil }
        let fileExtension = kind == ReportEngine.dashboardKind ? "html" : "json"
        let candidates = entries.filter { $0.pathExtension.lowercased() == fileExtension }
        guard let date = FileManager.newestSnapshotDate(among: candidates, now: now) else {
            return nil
        }
        return max(0, now.timeIntervalSince(date))
    }

    // MARK: App-foreground registration

    /// Register for `NSApplication.willBecomeActiveNotification` so the
    /// active profile's Refresh-tier data is re-checked when the app comes
    /// back to the foreground.
    ///
    /// Called once from the root view's `.task`. Genuinely idempotent: the
    /// observer token is stashed as an associated object and a second call
    /// returns early, so a shell re-mount cannot stack duplicate observers.
    /// Also starts the periodic re-check loop, which has its own guard.
    func registerForegroundRefresh() {
        startPeriodicRecheck()
        if objc_getAssociatedObject(self, &WorkspaceStore.foregroundObserverKey) != nil {
            return
        }
        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.willBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.triggerRefresh(for: self.profile)
                // Catch-up-on-wake: if the Mac slept through the scheduled
                // freshness run, collect today's snapshot now. Once-per-day
                // guarded; no-op unless managed freshness is on.
                await self.catchUpCollectIfNeeded()
                // Re-evaluate the dead-man switch on wake so a schedule that
                // went overdue while the app was open/asleep surfaces without
                // a relaunch. Self-guards on demo mode. This also re-evaluates
                // per-kind data freshness.
                await self.refreshAutomationHealth()
                // Then try to fix what it found. Hour-rate-limited internally,
                // so repeated app focus does not repeatedly hit the server.
                await self.remediateStaleDataIfNeeded()
            }
        }
        objc_setAssociatedObject(
            self,
            &WorkspaceStore.foregroundObserverKey,
            token,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    // MARK: Periodic re-check

    /// How often the open app re-runs the wake chain (catch-up, dead-man
    /// switch, self-remediation) without a foreground event. Each callee is
    /// day- or hour-guarded, so a shorter interval would buy nothing.
    nonisolated static let periodicRecheckInterval: TimeInterval = 30 * 60

    /// Start the periodic re-check loop, at most once per store; returns false
    /// when one already exists. The first pass waits a full interval — launch
    /// already runs the same chain, and a test that registers must not collect.
    @discardableResult
    func startPeriodicRecheck() -> Bool {
        if objc_getAssociatedObject(self, &WorkspaceStore.periodicRecheckKey) != nil {
            return false
        }
        let loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.periodicRecheckInterval))
                guard let self, !Task.isCancelled else { return }
                // The app update check is about the app, not a tenant, so it runs in demo mode
                // too; `checkIfDue` keeps it to one request a day, and its own task keeps a slow
                // GitHub answer from delaying the checks below.
                Task { await AppUpdateModel.shared.checkIfDue() }
                // The callees guard demo mode too; skipping here keeps a demo
                // session from touching the disk at all.
                guard !self.demoMode else { continue }
                await self.catchUpCollectIfNeeded()
                await self.refreshAutomationHealth()
                await self.remediateStaleDataIfNeeded()
            }
        }
        objc_setAssociatedObject(
            self,
            &WorkspaceStore.periodicRecheckKey,
            loop,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return true
    }
}
