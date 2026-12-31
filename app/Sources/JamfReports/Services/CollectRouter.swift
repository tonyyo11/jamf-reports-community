import Foundation
import Synchronization

// MARK: - ProfileProductType

/// The product type a jamf-cli profile serves, from `EnvironmentProfiles`: Jamf School when
/// School is the environment's MDM (`profiles.jamf_school`, or `school_cli.enabled` with a blank
/// `school_cli.profile` or the workspace's own), otherwise Jamf Pro. A School login recorded in a
/// Jamf Pro workspace by builds before 2.10 is not used there. Either way Protect augments the run
/// when the environment has it (2.11: Jamf Protect works with Jamf School too, Experimental),
/// with its own login.
enum ProfileProductType: Equatable, Sendable {
    case jamfPro
    case jamfSchool
}

// MARK: - DetectedProduct

/// Result of `ProfileProductType.detect(from:profile:)`.
struct DetectedProduct: Sendable {
    let type: ProfileProductType
    /// True when the workspace also has `protect.enabled == true`.
    let runsProtect: Bool
}

extension ProfileProductType {

    /// Detect the product type from a decoded `ReportConfig`.
    ///
    /// - Parameters:
    ///   - config: The loaded config for the profile. When nil (load failure),
    ///     defaults to `.jamfPro` with `runsProtect: false` — same behaviour as before
    ///     the router existed, and loud: callers log the nil case before calling this.
    ///   - profile: The workspace's own profile (`EnvironmentProfiles.resolve`).
    static func detect(
        from config: ReportConfig?, profile: String, appSupport: URL? = nil
    ) -> DetectedProduct {
        let environment = EnvironmentProfiles.resolve(
            config: config, workspace: profile, appSupport: appSupport)
        return DetectedProduct(
            type: environment.isSchool ? .jamfSchool : .jamfPro,
            runsProtect: environment.runsProtect)
    }
}

// MARK: - CollectRouter

/// Dispatches a collect run to the right engine function(s) based on profile product type.
///
/// The three collect params default to the real `ReportEngine` statics so production
/// call sites pass nothing. Tests inject spies that record which closures were called.
///
/// Protect failure semantics: if `protectCollect` throws, the error is logged as a warning
/// and the function returns normally — the Pro run already succeeded and is the primary
/// deliverable. Do not rethrow.
///
/// A Jamf School collect is followed by Protect under the same rules: the gate stands it down
/// or ends it for the day like a Jamf Pro one, and a stop skips the follow.
///
/// Protect runs only when the Pro collect returned `.collected`. A Pro collect that
/// stood down for a peer on a shared workspace, or found today's full collect already
/// done, fetched nothing — and Protect has no claim or cadence of its own, so running
/// it anyway would collect beside the peer that holds the claim, or fetch Protect
/// again on a day the Pro collect itself skipped.
///
/// A School collect writes its own daily summary (`ReportEngine.writeSchoolSummary`), and a
/// Protect-only environment writes one from its landed kinds.
enum CollectRouter {

    /// Type of the pro-collect closure, matching `ReportEngine.collect`'s signature: the
    /// workspace whose folders the run writes, and the Jamf Pro profile its commands run as.
    /// The returned disposition decides whether Protect follows (see above).
    typealias ProCollect = @Sendable (
        _ workspace: WorkspaceID,
        _ profile: String,
        _ workspacePaths: WorkspacePaths.Type,
        _ tiers: Set<CollectionTier>,
        _ skipExpensive: Bool,
        _ force: Bool,
        _ onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> ReportEngine.CollectDisposition

    /// `ReportEngine.collect` as the default Pro closure calls it: the `ProCollect` arguments plus
    /// the run's start (`now`). Tests replace it to see the day the router hands the engine.
    typealias ProEngine = @Sendable (
        _ workspace: WorkspaceID,
        _ profile: String,
        _ workspacePaths: WorkspacePaths.Type,
        _ tiers: Set<CollectionTier>,
        _ skipExpensive: Bool,
        _ force: Bool,
        _ now: Date,
        _ onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> ReportEngine.CollectDisposition

    /// Type of the school-collect closure, matching `ReportEngine.schoolCollect`'s signature:
    /// the workspace and the Jamf School login.
    typealias SchoolCollect = @Sendable (
        _ workspace: WorkspaceID,
        _ profile: String,
        _ workspacePaths: WorkspacePaths.Type,
        _ tiers: Set<CollectionTier>,
        _ force: Bool,
        _ now: Date,
        _ onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> Void

    /// Type of the protect-collect closure, matching `ReportEngine.protectCollect`'s signature.
    typealias ProtectCollect = @Sendable (
        _ profile: String,
        _ dataDir: URL,
        _ collectSkip: Set<String>,
        _ onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> [String]

    /// Type of the Security Cloud collect closure, matching `ReportEngine.securityCollect`.
    typealias SecurityCollect = @Sendable (
        _ profile: String,
        _ dataDir: URL,
        _ collectSkip: Set<String>,
        _ onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> [String]

    /// Type of the gate closure, matching `ReportEngine.environmentGate`'s shape.
    typealias Gate = @Sendable (
        _ workspace: WorkspaceID,
        _ workspacePaths: WorkspacePaths.Type,
        _ tiers: Set<CollectionTier>,
        _ force: Bool,
        _ now: Date,
        _ onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) -> ReportEngine.EnvironmentGate

    static let realGate: Gate = { workspace, paths, tiers, force, now, onLine in
        ReportEngine.environmentGate(
            workspace: workspace, workspacePaths: paths, tiers: tiers, force: force, now: now,
            onLine: onLine)
    }

    /// Route a collect run for `workspace` to the correct engine function(s). Each product's
    /// `-p` comes from `EnvironmentProfiles`, resolved once here before the pin checkpoint; the
    /// product check probes the same Jamf Pro slot the collect launches with.
    ///
    /// - Parameters:
    ///   - workspace: The workspace whose folders the run reads and writes.
    ///   - tiers: Collection tiers (School collects with the refresh or inventory tier).
    ///   - skipExpensive: Skip expensive per-device Pro commands (ignored for School).
    ///   - force: Bypass the once-per-day guard (Pro) and the cadence (Pro and School).
    ///   - config: Loaded config for the profile; pass nil when load failed. A nil config
    ///     degrades to Jamf Pro (same behaviour as before this router existed).
    ///   - workspacePaths: Path resolver (injectable for tests).
    ///   - now: The run's start, which dates the Jamf Pro collect's summary. A default is read at
    ///     entry, before the product probe below, so the probe's time never moves the day.
    ///   - proCollect: Closure wrapping `ReportEngine.collect`; nil is the real one.
    ///   - schoolCollect: Closure wrapping `ReportEngine.schoolCollect`. Defaults to the real static.
    ///   - protectCollect, securityCollect: Closures wrapping the engine's collects; nil is the
    ///     real one, dated by `now`.
    ///   - resolved: The Jamf Pro slot's resolved auth method and product
    ///     (`ProfileAuthMethod.resolve`).
    ///     Nil means "could not ask" and runs the collect.
    ///   - gate: The once-per-day guard and shared-workspace claim, asked once before any product
    ///     runs; a stop skips Jamf Pro or Jamf School and passes its disposition to Protect.
    ///   - onLine: Progress log callback.
    ///
    /// A collect started outside a recording run keeps its attention items in the app record.
    static func run(
        workspace: WorkspaceID,
        tiers: Set<CollectionTier> = Set(CollectionTier.allCases),
        skipExpensive: Bool = false,
        force: Bool = false,
        config: ReportConfig?,
        workspacePaths: WorkspacePaths.Type = WorkspacePaths.self,
        now: Date = Date(),
        proCollect: ProCollect? = nil,
        proEngine: @escaping ProEngine = realProEngine,
        schoolCollect: SchoolCollect = defaultSchoolCollect,
        protectCollect: ProtectCollect? = nil,
        securityCollect: SecurityCollect? = nil,
        resolved: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        },
        gate: @escaping Gate = realGate,
        locateJamfCLI: @escaping @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        schoolScanLimits: ReportEngine.SchoolDeviceScanLimits = .init(),
        claimRenewal: TimeInterval = SharedWorkspace.claimRenewal,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws {
        try await AttentionLog.recording(profile: workspace.name) {
            try await ReportEngine.$addOnCollectForced.withValue(force) {
              try await routed(
                workspace: workspace, tiers: tiers, skipExpensive: skipExpensive, force: force,
                config: config, workspacePaths: workspacePaths,
                proCollect: proCollect ?? defaultProCollect(now: now, engine: proEngine),
                schoolCollect: schoolCollect,
                protectCollect: protectCollect ?? defaultProtectCollect(now: now),
                securityCollect: securityCollect ?? defaultSecurityCollect(now: now),
                resolved: resolved, gate: gate, locateJamfCLI: locateJamfCLI,
                schoolScanLimits: schoolScanLimits, claimRenewal: claimRenewal, now: now,
                onLine: onLine)
            }
        }
    }

    /// How long the Lost Mode catch-up may take: half the scan budget, and at most
    /// `catchUpSharedLimit` while this run coordinates, since other Macs' scheduled runs are
    /// skipped while it holds the claim.
    static func catchUpLimit(scanBudget: TimeInterval, coordinating: Bool) -> TimeInterval {
        coordinating ? min(scanBudget / 2, catchUpSharedLimit) : scanBudget / 2
    }

    private static let catchUpSharedLimit: TimeInterval = 5 * 60

    /// Set once the claim this run holds is found to be gone or another Mac's.
    private final class ClaimLost: Sendable {
        let value = Mutex(false)
    }

    /// The Lost Mode catch-up, only while this run holds the tick lock and, where it
    /// coordinates, the shared-workspace claim: nothing is written once either is gone.
    private static func catchUpLostMode(
        workspace: WorkspaceID, claimed: @escaping @Sendable () -> Bool, limit: TimeInterval,
        now: Date, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard TickLock.bodyHoldsLock else { return }
        guard claimed(), livePeerClaim(profile: workspace.name) == nil else {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] lost-mode check: skipped: this run does not hold the shared-workspace "
                + "claim"))
            return
        }
        let time = ReportEngine.ChangeLogBudget(
            passStart: Date(), budget: limit, runStop: ReportEngine.runStop)
        ReportEngine.catchUpLostModeText(
            workspace: workspace, now: now, shouldStop: { time.shouldStop },
            stillHolds: { TickLock.bodyHoldsLock && claimed() }, onLine: onLine)
    }

    private static func routed(
        workspace: WorkspaceID,
        tiers: Set<CollectionTier>,
        skipExpensive: Bool,
        force: Bool,
        config: ReportConfig?,
        workspacePaths: WorkspacePaths.Type,
        proCollect: ProCollect,
        schoolCollect: SchoolCollect,
        protectCollect: ProtectCollect,
        securityCollect: SecurityCollect,
        resolved: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved?,
        gate: Gate,
        locateJamfCLI: @escaping @Sendable () -> URL?,
        schoolScanLimits: ReportEngine.SchoolDeviceScanLimits,
        claimRenewal: TimeInterval,
        now: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws {
        // First, before anything touches the workspace: jamf-cli never checks a profile against
        // the command's product, so a Protect, Security Cloud or organization-level profile
        // would send Jamf Pro commands. A Jamf School workspace is routed to School collect
        // below and is not a Pro run.
        let profile = workspace.name
        CLIBridge.sayLinkedRun(profile: profile, onLine: onLine)
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        let detected = ProfileProductType.detect(from: config, profile: profile)
        if detected.type == .jamfPro, !environment.isProtectOnly,
           let refusal = await CLIBridge.refusesProCommand(
            profile: profile, operation: "Collect", onLine: onLine, environment: environment,
            resolved: resolved
        ) {
            throw CLIBridgeError.wrongProduct(refusal)
        }
        // Every collect path passes through here; the GUI's also checks when it
        // binds the workspace, but the CLI and schedules load config directly. The owner is the
        // existing folder's own spelling, never what config.yaml says.
        if let owner = ProfileService.caseVariantWorkspace(of: profile) {
            let conflict = CLIBridgeError.profileCaseConflict(profile: profile, owner: owner)
            onLine(.init(timestamp: Date(), level: .fail,
                         text: "[error] \(conflict.englishDescription)"))
            throw conflict
        }
        if let refusal = environment.refusal(workspace: profile) {
            onLine(.init(timestamp: Date(), level: .fail, text: "[error] \(refusal)"))
            throw CLIBridgeError.wrongProduct(refusal)
        }
        // An old-shape file derives the MDM from the workspace, and a block without one is
        // refused above.
        guard environment.mdm != nil || environment.isProtectOnly else {
            throw CLIBridgeError.wrongProduct(
                "'\(ConfigSchema.displayText(profile))' names no Jamf Pro or Jamf School profile")
        }
        // Shared workspace: say which pinned config.yaml keys changed on this Mac, or that its
        // record of them cannot be read, before any collect reads them and before the refusal
        // below, for Jamf Pro, Protect and Jamf School alike.
        SharedConfigPin.checkpoint(profile: profile, onLine: onLine)
        // Before the claim, retention and the run's first write in the workspace: a peer's
        // planted or edited Protect-only block gets nothing from this Mac until it is confirmed.
        if environment.isProtectOnly, !SharedConfigPin.protectAllowed(
            profile: profile, name: environment.protect ?? "") {
            let reason = protectNotConfirmedReason(environment, profile: profile)
            onLine(.init(timestamp: Date(), level: .fail, text: "[error] \(reason)"))
            throw ReportEngineError.protectNotConfirmed(reason)
        }
        // Decided once for every product of the run, after the checkpoint.
        let collectSkip = SharedConfigPin.collectSkip(
            configured: config?.jamfCli?.collectSkip, profile: profile,
            protectOnly: environment.isConfirmedProtectOnly(workspace: profile))
        let landed = LandedSources()
        // Protect, then Jamf Security Cloud: both are add-ons to the MDM and follow it under the
        // same rule (a Protect-only environment never reaches this, so it collects no Security
        // Cloud). What each lands is recorded for the daily summary's `products` and figures.
        func followWithAddOns(_ disposition: ReportEngine.CollectDisposition) async {
            landed.record(.protect, await collectProtect(
                environment: environment, profile: profile, disposition: disposition,
                collectSkip: collectSkip, workspacePaths: workspacePaths,
                protectCollect: protectCollect, resolved: resolved, onLine: onLine))
            landed.record(.securityCloud, await collectSecurityCloud(
                environment: environment, profile: profile, disposition: disposition,
                collectSkip: collectSkip,
                workspacePaths: workspacePaths, securityCollect: securityCollect,
                resolved: resolved, onLine: onLine))
        }
        let scanBudget = schoolScanLimits.budget ?? TimeInterval(
            60 * (config?.jamfCli?.resolvedScanBudgetMinutes
                ?? JamfCLIConfig.defaultScanBudgetMinutes))
        // When the Lost Mode catch-up began: the later passes' clock starts there.
        var passStart: Date?
        // Before any product: a stop covers Jamf Pro, Jamf School and Protect alike.
        switch gate(workspace, workspacePaths, tiers, force, now, onLine) {
        case .stop(let disposition):
            // The gate logged why; a Protect-only environment has nothing else to follow.
            if !environment.isProtectOnly { await followWithAddOns(disposition) }
            return
        case .proceed(let holdsClaim, let coordinating):
            // Renewed while the run lasts: one source can run longer than the claim's TTL.
            let claimLost = ClaimLost()
            let hold = SharedWorkspace.ClaimHold(
                profile: profile, operation: "collect", holds: holdsClaim,
                ttl: config?.sharedWorkspace?.claimTTL ?? SharedWorkspaceConfig().claimTTL,
                every: claimRenewal, onLost: { claimLost.value.withLock { $0 = true } })
            defer { hold.end() }
            // A collect that ends early never reaches the passes over older saved files.
            defer {
                if passStart == nil {
                    onLine(.init(timestamp: Date(), level: .info, text:
                        "[info] older saved files were not checked for lost-mode text, web "
                            + "addresses or account names: this collect did not finish; a later "
                            + "one checks them"))
                }
            }
            // Snapshot retention (v2.2.0): config-driven, OFF by default, once per calendar day
            // by its own marker. Here, past the gate, so every product's run sweeps once;
            // best-effort, never fails the collect.
            SnapshotRetentionService.sweepIfDue(profile: profile, onLine: onLine)
            if let msg = WorkspacePaths.mistypedHistoryLine(for: profile) {
                AppLogger.collect.warning("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            }
            func finalize() {
                finalizeEnvironment(
                    environment: environment, workspace: workspace, workspacePaths: workspacePaths,
                    landed: landed.all, day: now, announcesWrite: !landed.mdmSummaryUnwritten,
                    maxCacheAgeHours: ReportConfig.cacheAgeHours(config),
                    deploymentLevels: config?.thresholds?.resolvedDeploymentLevels ?? .defaults,
                    thresholds: config?.thresholds ?? ThresholdsConfig(),
                    scopeKeys: landed.scopeKeys, onLine: onLine)
            }
            // Under this run's claim, so it comes before `hold.end()`.
            func catchUp() {
                passStart = Date()
                catchUpLostMode(
                    workspace: workspace,
                    claimed: {
                        !coordinating || (holdsClaim && !claimLost.value.withLock { $0 })
                    },
                    limit: catchUpLimit(scanBudget: scanBudget, coordinating: coordinating),
                    now: now, onLine: onLine)
            }
            let watched: @Sendable (CLIBridge.LogLine) -> Void = { line in
                if line.text.hasPrefix(ReportEngine.summaryNotWrittenMarker) {
                    landed.mdmSummaryUnwritten = true
                }
                onLine(line)
            }
            if environment.isProtectOnly {
                landed.record(.protect, try await collectProtectOnly(
                    environment: environment, workspace: workspace, workspacePaths: workspacePaths,
                    collectSkip: collectSkip, protectCollect: protectCollect, resolved: resolved,
                    locateJamfCLI: locateJamfCLI, now: now, onLine: onLine))
                finalize()
                if coordinating { SharedWorkspace.recordActivity(profile: profile) }
                catchUp()
                break
            }
            guard let mdm = environment.mdm else {
                throw CLIBridgeError.wrongProduct(
                    "'\(ConfigSchema.displayText(profile))' names no Jamf Pro or Jamf School "
                        + "profile")
            }
            // Decided once, for the School collect's plan and the scan after it.
            let scanPlan = (try? workspacePaths.dataDir(for: workspace.name)).map {
                ReportEngine.planSchoolDeviceScan(
                    tiers: tiers, collectSkip: collectSkip,
                    stateStore: ReportEngine.schoolScanStateStore(dataDir: $0), now: now)
            } ?? .stateUnavailable
            landed.schoolScanPlan = scanPlan
            do {
                try await ReportEngine.$routedEnvironment.withValue(environment) {
                    try await ReportEngine.$landedSources.withValue(landed) {
                        try await runProducts(
                            detected: detected, workspace: workspace, mdm: mdm, tiers: tiers,
                            skipExpensive: skipExpensive, force: force, now: now,
                            workspacePaths: workspacePaths, proCollect: proCollect,
                            schoolCollect: schoolCollect, followWithAddOns: followWithAddOns,
                            onLine: watched)
                    }
                }
            } catch let verdict as ReportEngineError where verdict.isCollectVerdict {
                // Protect may have landed after the MDM failed; the verdict stays the result.
                finalize()
                throw verdict
            }
            finalize()
            // Stamp this machine's activity so other Macs sharing the folder see the collect
            // without parsing summaries. One file per host, so runs never write the same path.
            if coordinating { SharedWorkspace.recordActivity(profile: profile) }
            catchUp()
        }
        // Last: the summary, the add-ons, the claim release and this Mac's activity are done, so
        // a pass or scan that fails, stalls or is killed costs nothing but itself. Reached only
        // when the gate let the run in and nothing threw. The workspace passes rewrite files in
        // place, so they run only while this process holds the tick lock.
        // On the run's remaining budget, capped at the scan budget from the catch-up (a GUI collect
        // has no run budget); never `stopsRun`, so a stop opens no split day. The School
        // history build runs after the scan and reads the same clock; the scan limits' budget
        // (tests only) shrinks both.
        let passBudget = ReportEngine.ChangeLogBudget(
            passStart: passStart ?? Date(), budget: scanBudget, runStop: ReportEngine.runStop)
        if TickLock.bodyHoldsLock, let dataDir = try? workspacePaths.dataDir(for: profile) {
            // Both passes rewrite files a peer's merge or account-name pass may be planning
            // over; neither writes its day marker or record, so a later run retries.
            let peer = livePeerClaim(profile: profile)
            if let peer {
                onLine(.init(timestamp: Date(), level: .info, text:
                    "[info] credential scrub, account-name, stale history and change log passes "
                    + "skipped: \(peer.host.display) holds the shared-workspace claim "
                    + "(\(peer.operation)); they run after a later collect"))
            } else {
                ReportEngine.scrubCredentials(
                    workspace: workspacePaths.workspaceURL(for: workspace), dataDir: dataDir,
                    now: now, onLine: onLine)
            }
            if peer == nil {
                ReportEngine.reduceAccountNames(
                    workspace: workspace, mode: .automatic, now: now,
                    shouldStop: {
                        passBudget.shouldStop
                    },
                    savedThisRun: [landed.computerFile?.url].compactMap { $0 },
                    onLine: onLine)
            }
            // Jamf School counts stale Macs from its own device list, which the recount does
            // not measure again, so its older days keep their counts and are marked instead.
            var staleBackfill: ReportEngine.StaleBackfillResult?
            if peer == nil, detected.type != .jamfSchool, environment.mdm != nil,
               let summariesDir = try? workspacePaths.summariesDir(for: workspace.name) {
                staleBackfill = ReportEngine.backfillStaleHistoryOnce(
                    dataDir: dataDir, summariesDir: summariesDir,
                    maxCacheAgeHours: ReportConfig.cacheAgeHours(config), now: now,
                    shouldStop: {
                        passBudget.shouldStop
                    },
                    onLine: onLine)
            }
            if peer == nil, environment.mdm != nil {
                recordDeviceChangeLog(
                    detected: detected, workspace: workspace, workspacePaths: workspacePaths,
                    dataDir: dataDir, config: config, now: now, budget: passBudget,
                    staleBackfill: staleBackfill, onLine: onLine)
            }
        }
        guard detected.type == .jamfSchool, let mdm = environment.mdm else { return }
        if landed.schoolScanPlan == .due,
           ReportEngine.stopsRun(left: ["device scan"], onLine: onLine) { return }
        var limits = schoolScanLimits
        limits.budget = limits.budget ?? config?.jamfCli.map {
            TimeInterval($0.resolvedScanBudgetMinutes * 60)
        }
        await ReportEngine.runSchoolDeviceScanStep(
            workspace: workspace, school: mdm, workspacePaths: workspacePaths,
            plan: landed.schoolScanPlan ?? .stateUnavailable,
            devicesData: landed.schoolDevices, locateJamfCLI: locateJamfCLI,
            limits: limits, now: now, onLine: onLine)
        buildSchoolChangeLog(
            workspace: workspace, workspacePaths: workspacePaths, config: config, now: now,
            budget: passBudget, onLine: onLine)
    }

    /// Today's device changes, written before a Jamf School scan can stop the run. A peer's
    /// merge can move snapshots mid-read, so the caller skips this beside a live claim; the day
    /// is then compared by the next collect. A scheduled run then builds the earlier days of
    /// Jamf Pro on the same pass; Jamf School's build comes after its scan.
    private static func recordDeviceChangeLog(
        detected: DetectedProduct, workspace: WorkspaceID, workspacePaths: WorkspacePaths.Type,
        dataDir: URL, config: ReportConfig?, now: Date, budget: ReportEngine.ChangeLogBudget,
        staleBackfill: ReportEngine.StaleBackfillResult?,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        let profile = workspace.name
        let isSchool = detected.type == .jamfSchool
        var pass = ReportEngine.recordChangeLog(
            workspace: profile, dataDir: dataDir, sources: changeLogSources(isSchool: isSchool),
            policy: SecurityPolicyConfigLoader.load(profile: profile),
            staleRule: TrendStore.staleRule(for: config, profile: profile),
            maxCacheAgeHours: ReportConfig.cacheAgeHours(config),
            skipAboveBytes: nil, now: now, onLine: onLine)
        // False means the workspace is gone or the write failed: no build over it.
        guard ReportEngine.flushChangeLog(
            &pass, workspace: profile, dataDir: dataDir, onLine: onLine),
              ReportEngine.scheduledRun, !isSchool else { return }
        buildChangeLogHistory(
            &pass, profile: profile, isSchool: false, workspacePaths: workspacePaths,
            dataDir: dataDir, config: config, now: now, budget: budget,
            staleBackfill: staleBackfill, onLine: onLine)
    }

    private static func changeLogSources(isSchool: Bool) -> [DeviceSource] {
        isSchool ? [.jamfSchool] : [.jamfProComputer, .jamfProMobile]
    }

    /// Jamf School's history build, after its scan: the scan runs for up to its own budget, so
    /// the lock, the peer claim and the stop are asked again, and the pass starts empty (the
    /// build reads today's keep from the log).
    private static func buildSchoolChangeLog(
        workspace: WorkspaceID, workspacePaths: WorkspacePaths.Type, config: ReportConfig?,
        now: Date, budget: ReportEngine.ChangeLogBudget,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard ReportEngine.scheduledRun, TickLock.bodyHoldsLock,
              let dataDir = try? workspacePaths.dataDir(for: workspace.name),
              livePeerClaim(profile: workspace.name) == nil else { return }
        var pass = ChangeLogPass()
        buildChangeLogHistory(
            &pass, profile: workspace.name, isSchool: true, workspacePaths: workspacePaths,
            dataDir: dataDir, config: config, now: now, budget: budget, staleBackfill: nil,
            onLine: onLine)
    }

    private static func buildChangeLogHistory(
        _ pass: inout ChangeLogPass, profile: String, isSchool: Bool,
        workspacePaths: WorkspacePaths.Type, dataDir: URL, config: ReportConfig?, now: Date,
        budget: ReportEngine.ChangeLogBudget,
        staleBackfill: ReportEngine.StaleBackfillResult?,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        if let reason = budget.skipReason {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] history build skipped: \(reason)"))
            return
        }
        ReportEngine.buildChangeLogHistory(
            &pass, workspace: profile, dataDir: dataDir,
            summariesDir: try? workspacePaths.summariesDir(for: profile),
            sources: changeLogSources(isSchool: isSchool),
            policy: SecurityPolicyConfigLoader.load(profile: profile),
            maxCacheAgeHours: ReportConfig.cacheAgeHours(config), now: now,
            staleBackfill: staleBackfill, shouldStop: { budget.shouldStop }, onLine: onLine)
        ReportEngine.flushChangeLog(&pass, workspace: profile, dataDir: dataDir, onLine: onLine)
    }

    /// Another host's live claim, read now: this run's own is released by here, and a forced run
    /// beside a peer never held one. Read whatever the storage, since only a shared workspace
    /// has a foreign claim and a peer-written `enabled: false` must not switch this off.
    private static func livePeerClaim(profile: String) -> SharedWorkspace.Claim? {
        guard case .blocked(let live) = SharedWorkspace.decide(
            existing: SharedWorkspace.readClaim(profile: profile),
            me: SharedWorkspace.currentHost, now: Date()) else { return nil }
        return live
    }

    private static func runProducts(
        detected: DetectedProduct,
        workspace: WorkspaceID,
        mdm: String,
        tiers: Set<CollectionTier>,
        skipExpensive: Bool,
        force: Bool,
        now: Date,
        workspacePaths: WorkspacePaths.Type,
        proCollect: ProCollect,
        schoolCollect: SchoolCollect,
        followWithAddOns: (ReportEngine.CollectDisposition) async -> Void,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws {
        let profile = workspace.name
        switch detected.type {
        case .jamfSchool:
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[info] routing \(profile) → Jamf School collect"))
            do {
                try await schoolCollect(workspace, mdm, workspacePaths, tiers, force, now, onLine)
            } catch let verdict as ReportEngineError where verdict.isCollectVerdict {
                await followWithAddOns(.collected)
                throw verdict
            }
            await followWithAddOns(.collected)

        case .jamfPro:
            let disposition: ReportEngine.CollectDisposition
            do {
                disposition = try await proCollect(
                    workspace, mdm, workspacePaths, tiers, skipExpensive, force, onLine
                )
            } catch let verdict as ReportEngineError where verdict.isCollectVerdict {
                // The Pro run reached Jamf and failed (dead credentials, a dead run): Protect has
                // its own login and may still answer. The Pro error stays the run's result.
                // The School case below follows the same rule.
                await followWithAddOns(.collected)
                throw verdict
            }
            await followWithAddOns(disposition)
        }
    }

    /// A Protect-only environment: Protect is the whole run, so a refusal, a throw or no landed
    /// source fails it (unlike the follow after an MDM), and a landed one writes today's summary.
    private static func collectProtectOnly(
        environment: EnvironmentProfiles,
        workspace: WorkspaceID,
        workspacePaths: WorkspacePaths.Type,
        collectSkip: Set<String>,
        protectCollect: ProtectCollect,
        resolved: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved?,
        locateJamfCLI: @Sendable () -> URL?,
        now: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> [String] {
        let profile = workspace.name
        let protectProfile = environment.protect ?? ""
        guard SharedConfigPin.protectAllowed(profile: profile, name: protectProfile) else {
            let reason = protectNotConfirmedReason(environment, profile: profile)
            onLine(.init(timestamp: Date(), level: .fail, text: "[error] \(reason)"))
            throw ReportEngineError.protectNotConfirmed(reason)
        }
        if let refusal = await ProfileAuthMethod.protectRefusal(
            profile: protectProfile, resolved: resolved) {
            onLine(.init(timestamp: Date(), level: .fail, text: "[error] \(refusal)"))
            throw CLIBridgeError.wrongProduct(refusal)
        }
        // The floor and a login jamf-cli does not list, as a Jamf Pro collect checks them. No
        // binary is left to the Protect collect to report.
        if let bin = locateJamfCLI() {
            _ = try await ReportEngine.collectPreflight(
                profile: protectProfile, binary: bin, onLine: onLine)
        }
        let dataDir = try workspacePaths.dataDir(for: profile)
        onLine(.init(timestamp: Date(), level: .info, text: "[info] routing \(profile) → "
            + "Jamf Protect collect (no Jamf Pro or Jamf School in this environment)"))
        // Protect is this environment's whole collect: a cadence skip would land nothing and
        // read as a dead run, so every source runs.
        let attempts = ReportEngine.OutcomeCollector()
        let kinds = try await ReportEngine.$addOnCollectForced.withValue(true) {
            try await ReportEngine.$protectAttempts.withValue(attempts) {
                try await protectCollect(protectProfile, dataDir, collectSkip, onLine)
            }
        }
        // The signature and installer metadata alone measure nothing a report is built on.
        guard kinds.contains(where: ReportEngine.protectReportKinds.contains) else {
            // The cause is wording only.
            let cause = ReportEngine.protectDeadRunCause(
                attempts: attempts.outcomes, landed: kinds)
            throw ReportEngineError.collectDead(
                profile: profile, failedCount: ReportEngine.protectReportKinds.count, cause: cause)
        }
        return kinds
    }

    /// One finalize per run past the gate; see `ReportEngine.finalizeEnvironmentSummary`.
    private static func finalizeEnvironment(
        environment: EnvironmentProfiles,
        workspace: WorkspaceID,
        workspacePaths: WorkspacePaths.Type,
        landed: [EnvironmentProducts.Product: Set<String>],
        day: Date,
        announcesWrite: Bool = true,
        maxCacheAgeHours: Int,
        deploymentLevels: DeploymentHealth.Levels,
        thresholds: ThresholdsConfig,
        scopeKeys: UnmanagedKeys?,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) {
        guard let dataDir = try? workspacePaths.dataDir(for: workspace.name),
              let summariesDir = try? workspacePaths.summariesDir(for: workspace.name) else {
            onLine(.init(timestamp: Date(), level: .warn, text:
                "\(ReportEngine.summaryNotWrittenMarker) the summaries directory is unavailable"))
            return
        }
        ReportEngine.finalizeEnvironmentSummary(
            summariesDir: summariesDir, dataDir: dataDir, environment: environment,
            workspace: workspace, landed: landed, day: day, announcesWrite: announcesWrite,
            maxCacheAgeHours: maxCacheAgeHours, deploymentLevels: deploymentLevels,
            thresholds: thresholds, scopeKeys: scopeKeys, onLine: onLine)
    }

    /// The Protect half of a Jamf Pro or Jamf School run. Never throws: a Protect failure is a
    /// `[partial]` line and the Pro or School run's result stands.
    private static func collectProtect(
        environment: EnvironmentProfiles,
        profile: String,
        disposition: ReportEngine.CollectDisposition,
        collectSkip: Set<String>,
        workspacePaths: WorkspacePaths.Type,
        protectCollect: ProtectCollect,
        resolved: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved?,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async -> [String] {
        guard environment.runsProtect else { return [] }
        guard SharedConfigPin.protectAllowed(
            profile: profile, name: environment.protect ?? "") else {
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[skip] protect: "
                            + SharedConfigPin.notConfirmedText(
                                environment.protectKey, profile: profile)
                            + " — Protect not collected"))
            return []
        }
        guard disposition == .collected else {
            let product = environment.isSchool ? "Jamf School" : "Jamf Pro"
            let reason = disposition == .stoodDown
                ? "the \(product) collect stood down for another Mac"
                : "\(product) already collected today"
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[skip] protect: \(reason) — Protect not collected"))
            return []
        }
        // Protect augments Pro: a failure does not fail the run, but reads as Partial.
        // A blank name is not a connection; a login of another product would send Protect
        // commands to the wrong API.
        let protectProfile = environment.protect ?? ""
        let notCollected: String? = if protectProfile.isEmpty {
            "protect.profile is blank"
        } else {
            await ProfileAuthMethod.protectRefusal(profile: protectProfile, resolved: resolved)
        }
        if let notCollected {
            onLine(.init(timestamp: Date(), level: .warn,
                         text: "[warn] Jamf Protect not collected: \(notCollected)"))
            return []
        }
        guard let dataDir = try? workspacePaths.dataDir(for: profile) else {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] protect: could not resolve dataDir for \(profile) — skipping"))
            return []
        }
        onLine(.init(timestamp: Date(), level: .info,
                     text: "[info] running protect collect for \(profile)"))
        do {
            return try await protectCollect(protectProfile, dataDir, collectSkip, onLine)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "\(ReportEngine.protectCollectFailedMarker)\(error.englishDescription)"))
            return []
        }
    }

    /// The Jamf Security Cloud half of a Jamf Pro or Jamf School run, under Protect's rules:
    /// only after a `.collected` result, never throws (a failure is a `[partial]` line), and a
    /// login of a known other product gets one `[warn]` and nothing recorded.
    private static func collectSecurityCloud(
        environment: EnvironmentProfiles,
        profile: String,
        disposition: ReportEngine.CollectDisposition,
        collectSkip: Set<String>,
        workspacePaths: WorkspacePaths.Type,
        securityCollect: SecurityCollect,
        resolved: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved?,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async -> [String] {
        guard let login = environment.securityCloud else { return [] }
        guard SharedConfigPin.securityCloudAllowed(profile: profile, name: login) else {
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[skip] Jamf Security Cloud not collected: "
                            + SharedConfigPin.notConfirmedText(
                                securityCloudKey, profile: profile)))
            return []
        }
        guard disposition == .collected else {
            let product = environment.isSchool ? "Jamf School" : "Jamf Pro"
            let reason = disposition == .stoodDown
                ? "the \(product) collect stood down for another Mac"
                : "\(product) already collected today"
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[skip] security-risk: \(reason) — "
                            + "Jamf Security Cloud not collected"))
            return []
        }
        if let refusal = await ProfileAuthMethod.securityCloudRefusal(
            profile: login, resolved: resolved) {
            onLine(.init(timestamp: Date(), level: .warn,
                         text: "[warn] Jamf Security Cloud not collected: \(refusal)"))
            return []
        }
        guard let dataDir = try? workspacePaths.dataDir(for: profile) else {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] security-risk: could not resolve dataDir for \(profile) "
                    + "— skipping"))
            return []
        }
        do {
            return try await securityCollect(login, dataDir, collectSkip, onLine)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "\(ReportEngine.securityCollectFailedMarker)\(error.englishDescription)"))
            return []
        }
    }

    /// Why a collect run on `profile` must not start, or nil. For entry points that name a
    /// profile themselves (a schedule, the CLI) and must refuse before they create anything in
    /// its workspace. A `profiles:` block that cannot run (`EnvironmentProfiles.refusal`) refuses
    /// any product; a Jamf School workspace is otherwise not a Pro run; a Protect-only
    /// environment is refused for an unconfirmed `profiles.protect` or a login of another
    /// product, the two refusals `collectProtectOnly` would throw after the run record opened.
    /// `run` applies the same rules. `beforeWorkspaceSetup` is for a caller that acts before the
    /// workspace exists and whose run creates it (CLI `collect`, a schedule's first run, which
    /// call `CLIBridge.ensureWorkspace` and read the config again): with no config.yaml it lets
    /// a Jamf School login through, since the config that says so does not exist yet, and the
    /// run asks again (`run`) once it does. The file is checked here, so a nil `config` for a
    /// config.yaml that failed to decode never passes. A caller that already asked the product
    /// (`unpreparedSchoolCheck`) passes the verdict as `schoolCheck`, so an unknown one is not
    /// asked again and turned into School by a later answer. Can spawn `jamf-cli config list`.
    static func runRefusal(
        profile: String, operation: String, config: ReportConfig?,
        beforeWorkspaceSetup: Bool = false,
        schoolCheck: UnpreparedSchoolCheck? = nil,
        appSupport: URL = AppSupport.directory(),
        resolved: @Sendable (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        }
    ) -> String? {
        // First: a merged-away or connected login has no folder, and nothing may create one.
        if let refusal = ProfileService.connectedProfileRefusal(of: profile) { return refusal }
        let environment = EnvironmentProfiles.resolve(
            config: config, workspace: profile, appSupport: appSupport)
        if let refusal = environment.refusal(workspace: profile) { return refusal }
        if environment.isProtectOnly {
            let name = environment.protect ?? ""
            guard SharedConfigPin.protectAllowed(profile: profile, name: name, appSupport: appSupport)
            else {
                return protectNotConfirmedReason(
                    environment, profile: profile, appSupport: appSupport)
            }
            return resolved(name)?.protectRefusal(profile: name)
        }
        guard !environment.isSchool, let jamfPro = environment.jamfPro else { return nil }
        // A School login nobody has collected has no config.yaml to say so. The caller creates
        // the workspace (and its School config) next and asks again, so it is not refused here.
        if beforeWorkspaceSetup,
           (schoolCheck ?? unpreparedSchoolCheck(
               profile: profile, config: config, resolved: resolved)) == .school {
            return nil
        }
        return resolved(jamfPro)?.proRefusal(profile: jamfPro, operation: operation)
    }

    /// What `unpreparedSchoolCheck` could tell about a login with no config.yaml.
    enum UnpreparedSchoolCheck: Equatable, Sendable {
        /// A config or a config.yaml is there, or there is no login to ask about.
        case notApplicable
        case school
        case jamfPro
        /// jamf-cli did not answer twice running, so the product is not known.
        case unknown
    }

    /// A Jamf School login with no config.yaml yet: nothing says School, so a run routed from
    /// no config would read it as Jamf Pro. The caller creates the workspace and reads the
    /// config again before it routes. A config.yaml that is there and failed to decode is not
    /// this. `resolve` never caches an unknown, so a `config list` that failed once is asked once
    /// more before the login is called unknown (a School login read as Jamf Pro runs without its
    /// workspace and fails that tick). Can spawn `jamf-cli config list`, twice.
    static func unpreparedSchoolCheck(
        profile: String, config: ReportConfig?,
        resolved: @Sendable (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        }
    ) -> UnpreparedSchoolCheck {
        guard config == nil, let workspace = ProfileService.workspaceURL(for: profile),
              !ConfigLoader.isPresent(workspace.appendingPathComponent("config.yaml")),
              let jamfPro = EnvironmentProfiles.resolve(
                config: nil, workspace: profile, pinned: false).jamfPro
        else { return .notApplicable }
        guard let answer = resolved(jamfPro) ?? resolved(jamfPro) else { return .unknown }
        return answer.product == .school ? .school : .jamfPro
    }

    static let securityCloudKey = "profiles.security_cloud"

    /// Why the Protect login of a pinned workspace is not used, with where to confirm it.
    static func protectNotConfirmedReason(
        _ environment: EnvironmentProfiles, profile: String,
        appSupport: URL = AppSupport.directory()
    ) -> String {
        SharedConfigPin.notConfirmedText(
            environment.protectKey, profile: profile, appSupport: appSupport) + " (Config Doctor)"
    }

    /// For an entry point that refuses a run before its record opens: lists a pin that cannot be
    /// read in Needs attention, and takes the item away once it reads. Nothing for any other
    /// refusal.
    static func sayUnreadablePin(
        ofRefused profile: String, config: ReportConfig?,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) {
        guard waitsForProtectConfirm(profile: profile, config: config) else { return }
        SharedConfigPin.checkpointOutsideARun(profile: profile, onLine: onLine)
    }

    /// Whether a run of `profile` is refused only because its Protect-only login waits for a
    /// Confirm on this Mac, which ends the refusal; `runRefusal` gives the sentence.
    static func waitsForProtectConfirm(profile: String, config: ReportConfig?) -> Bool {
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        return environment.refusal(workspace: profile) == nil && environment.isProtectOnly
            && !environment.isConfirmedProtectOnly(workspace: profile)
    }

    /// The sentence for a backup of a Jamf School login nobody has collected: no config.yaml says
    /// so yet, and the backup makes none.
    static func unpreparedSchoolBackupReason(profile: String) -> String {
        "`pro backup` is a Jamf Pro command and '\(profile)' is a Jamf School login"
    }

    /// Why `pro backup` has nothing to do for a Jamf School workspace; the scheduled skip, the
    /// CLI `backup` and `schedules add --mode backup` all say this.
    static func schoolBackupReason(profile: String) -> String {
        "`pro backup` is a Jamf Pro command and '\(profile)' is configured for Jamf School "
            + "(school_cli.enabled in config.yaml)"
    }

    /// Why a backup of `profile` must not run, or nil: a Jamf School workspace without a
    /// Protect profile (decided from config.yaml, so it holds without a readable jamf-cli) or
    /// any `runRefusal`. One with Protect backs up Protect alone (2.12).
    static func backupRefusal(profile: String, config: ReportConfig?) -> String? {
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        // The School sentence is backup's own, so it comes before `proCommandRefusal`'s.
        if let refusal = environment.refusal(workspace: profile) { return refusal }
        if environment.isSchool {
            guard environment.isSchoolWithProtect else {
                return schoolBackupReason(profile: profile)
            }
            return runRefusal(profile: profile, operation: "Backup", config: config)
        }
        if let refusal = environment.proCommandRefusal(workspace: profile, operation: "Backup") {
            return refusal
        }
        return runRefusal(profile: profile, operation: "Backup", config: config)
    }

    /// What a schedule's row says without stopping it: a linked folder. A multi schedule names
    /// the workspaces folder alone.
    static func scheduleRunWarning(_ schedule: Schedule) -> String? {
        schedule.isMulti
            ? WorkspacePaths.linkedRootWarning()
            : WorkspacePaths.linkedRunWarning(profile: schedule.profile)
    }

    /// The refusals `scheduledRunSingleBody` applies to a per-profile schedule: a case variant
    /// whose folder is another spelling's, in every mode, then `runRefusal` for a schedule
    /// that sends commands. A multi schedule is never refused here.
    static func scheduleRunRefusal(_ schedule: Schedule) -> String? {
        guard !schedule.isMulti else { return nil }
        if let refusal = ProfileService.caseVariantRefusal(of: schedule.profile)
            ?? ProfileService.connectedProfileRefusal(of: schedule.profile) { return refusal }
        guard schedule.mode != .jamfCLIOnly else { return nil }
        // An undecodable file is no refusal: the scheduled body fails the run with its record,
        // its redacted line and its card (`HeadlessRun`).
        let config: ReportConfig?
        do { config = try routingConfig(profile: schedule.profile) } catch { return nil }
        return runRefusal(
            profile: schedule.profile, operation: "Scheduled \(schedule.mode.rawValue) run",
            config: config, beforeWorkspaceSetup: true)
    }

    // MARK: - Default closures (production)

    /// Default production closure wrapping `ReportEngine.collect`.
    static func defaultProCollect(now: Date, engine: @escaping ProEngine) -> ProCollect {
        { workspace, profile, workspacePaths, tiers, skipExpensive, force, onLine in
            try await engine(
                workspace, profile, workspacePaths, tiers, skipExpensive, force, now, onLine)
        }
    }

    static let realProEngine: ProEngine = {
        workspace, profile, workspacePaths, tiers, skipExpensive, force, now, onLine in
        try await Localization.english {
try await ReportEngine.collect(
            workspace: workspace,
            profile: profile,
            workspacePaths: workspacePaths,
            tiers: tiers,
            skipExpensive: skipExpensive,
            force: force,
            now: now,
            onLine: onLine
        )
}
    }

    /// Default production closure wrapping `ReportEngine.schoolCollect`.
    static let defaultSchoolCollect: SchoolCollect = {
        workspace, profile, workspacePaths, tiers, force, now, onLine in
        try await Localization.english {
            try await ReportEngine.schoolCollect(
                workspace: workspace,
                profile: profile,
                workspacePaths: workspacePaths,
                tiers: tiers,
                force: force,
                now: now,
                onLine: onLine
            )
        }
    }

    /// Default production closure wrapping `ReportEngine.securityCollect`, dated by `now`.
    static func defaultSecurityCollect(now: Date) -> SecurityCollect {
        { profile, dataDir, skip, onLine in
            try await Localization.english {
                try await ReportEngine.securityCollect(
                    profile: profile, dataDir: dataDir, collectSkip: skip, now: now, onLine: onLine)
            }
        }
    }

    /// Default production closure wrapping `ReportEngine.protectCollect`, dated by `now`.
    static func defaultProtectCollect(now: Date) -> ProtectCollect {
        { profile, dataDir, collectSkip, onLine in
            try await Localization.english {
                try await ReportEngine.protectCollect(
                    profile: profile, dataDir: dataDir, collectSkip: collectSkip, now: now,
                    onLine: onLine)
            }
        }
    }
}

extension ReportEngineError {
    /// A collect that ran and failed as a whole (credentials dead, every call failed), as
    /// opposed to a refusal before it started.
    var isCollectVerdict: Bool {
        switch self {
        case .authExpired, .collectDead: true
        default: false
        }
    }

    /// A workbook run that ended by itself with exit 1, for a reason that says more than the code.
    var saysWhyNoWorkbook: Bool {
        switch self {
        case .noSheetWritten, .noCachedData, .noTabs: true
        default: false
        }
    }
}
