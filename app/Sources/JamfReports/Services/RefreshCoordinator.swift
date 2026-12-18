import Foundation

/// Coordinates per-profile, per-tier snapshot refreshes.
///
/// Checks snapshot staleness on the filesystem (mtime of the newest file in
/// `jamf-cli-data/<tier-probe-kind>/`) and triggers a `.refresh`-tier collect
/// when the data is older than the active preset's cadence × 1.5 (ADR Q1).
/// Coalesces concurrent requests so a `.refresh` already in flight is never
/// double-queued.
///
/// Keyed on `CollectionTier`. Only `.refresh` is wired today — it's the
/// cheap, frequent tier that feeds the Overview KPIs. `.inventory`/`.scan`
/// requests log and no-op; they'd slot into the same machinery if a future
/// "catch up" affordance needs them.
///
/// `observeProfileSwitch` is the entry point for the sidebar profile chip:
/// switching profiles triggers a debounced `.refresh` check so the Overview
/// screen loads fresh data promptly without hammering the server.
///
/// The collect is the caller's (`WorkspaceStore.runBackgroundRefresh`), so it holds the lock in
/// the open: the status bar names it and Run History records it.
@MainActor
@Observable
final class RefreshCoordinator {

    // MARK: - State

    /// Failure counters per profile+tier. Reset to 0 on success.
    private var failureCounts: [TierKey: Int] = [:]

    /// Timestamp of the last attempt (success or failure) per profile+tier.
    private var lastAttempts: [TierKey: Date] = [:]

    /// Timestamp of the last *successful* refresh per profile. Used for sidebar display.
    var lastSuccessfulRefresh: [String: Date] = [:]

    /// In-flight refresh tasks per profile+tier. Used for coalescing.
    private var activeTasks: [TierKey: Task<Void, Never>] = [:]

    /// Debounce task for profile-switch refresh.
    private var profileSwitchDebounce: Task<Void, Never>?

    private let policy: RefreshPolicy
    private let collect: @MainActor (String, CollectionTier) async throws -> Int32
    private let isStale: @MainActor (String, CollectionTier) async -> Bool

    // MARK: - Init

    init(
        policy: RefreshPolicy = .default,
        isStale: @escaping @MainActor (String, CollectionTier) async -> Bool = {
            await RefreshCoordinator.dataIsStale(profile: $0, tier: $1)
        },
        collect: @escaping @MainActor (String, CollectionTier) async throws -> Int32
    ) {
        self.policy = policy
        self.isStale = isStale
        self.collect = collect
    }

    // MARK: - Public API

    /// Check whether `tier` data for `profile` is stale; if so, trigger a refresh.
    ///
    /// No-ops when:
    /// - Profile is invalid.
    /// - `tier` is not `.refresh` (only the refresh tier is wired — see type doc).
    /// - A refresh for this profile+tier is already in progress.
    /// - Backoff is active due to consecutive failures.
    /// - Data is fresh (newest snapshot mtime is within the staleness threshold).
    @discardableResult
    func refreshIfStale(profile: String, tier: CollectionTier) -> Task<Void, Never>? {
        guard ProfileService.isValid(profile) else { return nil }
        guard tier == .refresh else {
            AppLogger.collect.info(
                "RefreshCoordinator: tier \(tier.rawValue, privacy: .public) not wired; only .refresh is handled"
            )
            return nil
        }
        let key = TierKey(profile: profile, tier: tier)

        // Coalesce: don't queue the same tier twice.
        guard activeTasks[key] == nil else { return nil }

        // Backoff check.
        let failures = failureCounts[key, default: 0]
        if let last = lastAttempts[key],
           policy.shouldBackOff(tier: tier, failureCount: failures, lastAttempt: last) {
            return nil
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefresh(profile: profile, tier: tier, key: key)
        }
        activeTasks[key] = task
        return task
    }

    /// Called by the sidebar chip when the active profile changes.
    ///
    /// Debounces 500 ms so rapid profile switches don't spawn many concurrent
    /// `.refresh` refreshes — a common pattern when the user cycles through
    /// profiles while looking for the right one.
    func observeProfileSwitch(_ newProfile: String) {
        profileSwitchDebounce?.cancel()
        profileSwitchDebounce = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            self.refreshIfStale(profile: newProfile, tier: .refresh)
        }
    }

    // MARK: - Status accessors

    /// True when a refresh is currently running for `profile` and `tier`.
    func isRefreshing(profile: String, tier: CollectionTier) -> Bool {
        activeTasks[TierKey(profile: profile, tier: tier)] != nil
    }

    /// Current consecutive failure count for `profile` and `tier`.
    func failureCount(profile: String, tier: CollectionTier) -> Int {
        failureCounts[TierKey(profile: profile, tier: tier), default: 0]
    }

    // MARK: - Private

    private func performRefresh(
        profile: String,
        tier: CollectionTier,
        key: TierKey
    ) async {
        defer { activeTasks.removeValue(forKey: key) }

        // Re-check staleness inside the task: another task may have refreshed
        // while this one was waiting on the actor.
        guard await isStale(profile, tier) else { return }

        let previousAttempt = lastAttempts[key]
        lastAttempts[key] = Date()

        // Backfill only the requested tier — a profile-switch refresh should
        // not pull every list endpoint and per-device scan (PR-22 T-9 tier set).
        // The collect is unforced (`WorkspaceStore.backgroundRefreshForces`): this runs only
        // once the probe snapshot is past its cadence, so the due check skips only fresh
        // sources, and the timeout hold still applies.
        let exitCode: Int32
        do {
            exitCode = try await collect(profile, tier)
        } catch let refusal as CLIBridgeError where refusal.isCollectRefusal {
            // A tick, or another collect in this app, is collecting. Nothing was attempted, so
            // nothing counts toward backoff.
            lastAttempts[key] = previousAttempt
            AppLogger.event(.collect, .info,
                            "Background refresh deferred: \(refusal.englishDescription)")
            return
        } catch {
            failureCounts[key, default: 0] += 1
            AppLogger.cli.warning(
                "Background refresh threw for \(profile)/\(tier.rawValue): \(error.englishDescription, privacy: .private)"
            )
            return
        }

        // Exit 0 says the run finished, not that the probe kind landed. Data still stale counts
        // as a failure, or every return to the app would start another collect.
        if exitCode == 0, await isStale(profile, tier) {
            failureCounts[key, default: 0] += 1
            AppLogger.cli.warning(
                "Background refresh left the data stale for \(profile, privacy: .private)"
            )
        } else if exitCode == 0 {
            failureCounts[key] = 0
            lastSuccessfulRefresh[profile] = Date()
            // Snapshot retention now lives in ReportEngine.collect
            // (SnapshotRetentionService.sweepIfDue) so it runs once/day on every
            // collect path — headless scheduled runs included — and honors the
            // config (OFF by default). The old hardcoded delete-at-90-days sweep
            // here only ran while the app was open; it is removed.
        } else {
            failureCounts[key, default: 0] += 1
            let consecutive = failureCounts[key, default: 0]
            AppLogger.cli.warning(
                "Background refresh failed for \(profile)/\(tier.rawValue): exit \(exitCode), consecutive failures: \(consecutive)"
            )
        }
    }


    /// Returns `true` when the newest snapshot for `tier` is older than the
    /// staleness threshold, or when no snapshot exists at all.
    ///
    /// The threshold is the tier probe kind's fixed cadence × 1.5. A `.never`
    /// cadence means the report is intentionally not collected — never
    /// "stale", so no backfill; nor is a tier with no probe kind.
    nonisolated static func dataIsStale(profile: String, tier: CollectionTier) async -> Bool {
        return await Task.detached(priority: .utility) {
            guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else { return true }

            switch (Self.probeKind(for: tier, profile: profile),
                    Self.resolvedStalenessThreshold(for: tier)) {
            case (.none, _), (_, .none):
                // No probe kind, or one resolving to cadence .never — not stale.
                return false
            case (.some(let probe), .some(let threshold)):
                let dir = dataDir.appendingPathComponent(probe, isDirectory: true)
                // A kind folder that is a link lists nothing: stale, the safe side.
                guard let entries = FileManager.snapshotFolderEntries(in: dir) else {
                    return true
                }

                let newest = entries
                    .filter { $0.pathExtension == "json" }
                    .compactMap {
                        (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?
                            .contentModificationDate
                    }
                    .max()

                guard let newest else { return true }
                return Date().timeIntervalSince(newest) >= threshold
            }
        }.value
    }

    /// The kind whose age says `tier` is stale. A School collect never writes `overview`, so that
    /// probe would call a School workspace stale after every collect.
    nonisolated static func probeKind(
        for tier: CollectionTier, profile: String
    ) -> String? {
        guard let probe = tier.stalenessProbeKind else { return nil }
        // A display read: which kind's age says stale. An unreadable file reads as Jamf Pro here;
        // the background refresh that acts on the answer stands down before it collects.
        let config = ProfileService.workspaceURL(for: profile).flatMap {
            try? ConfigLoader.load(from: $0.appendingPathComponent("config.yaml"))
        }
        // A Protect-only environment lands no Jamf Pro kind, so `overview` would stay stale.
        if EnvironmentProfiles.resolve(config: config, workspace: profile)
            .isConfirmedProtectOnly(workspace: profile) {
            return "protect-overview"
        }
        return ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
            ? SchoolFleetService.devicesKind : probe
    }

    /// Resolve the staleness threshold for `tier`: the fixed collection
    /// cadence for the tier's probe kind × 1.5.
    ///
    /// Returns `nil` when the tier has no probe kind, or its probe kind
    /// resolves to cadence `.never` (intentionally not collected — never
    /// triggers a backfill).
    ///
    /// `nonisolated` so the `Task.detached` staleness probe can call it off
    /// the main actor — it only touches the pure cadence resolver, no
    /// `RefreshCoordinator` state.
    nonisolated private static func resolvedStalenessThreshold(
        for tier: CollectionTier
    ) -> TimeInterval? {
        guard let probe = tier.stalenessProbeKind else { return nil }
        switch CadenceResolver.cadence(forReport: probe) {
        case .never:
            return nil
        case .seconds(let n):
            return TimeInterval(n) * 1.5
        }
    }
}

// MARK: - TierKey

/// Hashable key for profile + tier combinations used in dictionaries.
private struct TierKey: Hashable {
    let profile: String
    let tier: CollectionTier
}
