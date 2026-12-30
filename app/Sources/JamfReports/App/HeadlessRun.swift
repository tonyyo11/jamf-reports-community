import ArgumentParser
import Foundation
import SwiftUI

// MARK: - Headless scheduled-run dispatch
//
// When the LaunchAgent invokes the app with --scheduled-run --profile <slug>,
// run collect + generate synchronously via a detached Task and exit without
// launching the GUI. This replaces the former jamf-cli-only ProgramArguments
// that only collected data and never ran generate.
//
// When --all-profiles is also present, discover the local profiles via
// ProfileService.discoverLocal() and run the cycle for each one that has a workspace folder
// (ProfileService.runnableWorkspaces), in sequence.

/// Emit one consolidated fleet CSV per configured `report_group` after an
/// all-profiles reports run. No-op when no groups are configured. Best-effort:
/// a failed group logs a warning and never fails the overall run. Lookback for
/// the delta columns follows the report cadence (daily 1d / weekly 7d /
/// monthly 30d).
///
/// Failures are written to a bounded `_fleet-reports/fleet-reports.log` under
/// the workspaces root (appended, truncated when > 1 MB) AND to stderr. The
/// `record` callback is kept for callers that also want the line in a
/// `ScheduledRunRecorder`, but per-profile recorders are finished by the time
/// this runs in the all-profiles path, so the log file is the durable record.
@Sendable
func emitConsolidatedReports(
    policy: AutomationPolicy = TickEnvironment.storedPolicy(),
    summariesFor: (String) -> [DailySummary] = FleetReportEmitter.defaultSummaries,
    record: @Sendable (String) -> Void = { _ in }
) {
    guard !policy.reportGroups.isEmpty else { return }
    let lookback: Int = {
        switch policy.reportsCadence {
        case .daily:   return 1
        case .monthly: return 30
        case .weekly, .off: return 7
        }
    }()
    let stamp = ExportNaming.timestamp()
    // One refusal for the whole run, not one per group.
    let outputDir: URL
    do {
        outputDir = try FleetReportEmitter.consolidatedDir()
    } catch {
        let message = "[warn] consolidated reports not written: _fleet-reports is not used: "
            + WorkspacePaths.refusal(of: error) + "."
        fputs(message + "\n", stderr)
        record(message)
        return
    }
    for group in policy.reportGroups {
        do {
            try emitFleetFiles(
                group: group, lookbackDays: lookback, timestamp: stamp, outputDir: outputDir,
                summariesFor: summariesFor, say: { print($0) }, log: appendFleetLog)
        } catch {
            let message = consolidatedFailureLine(group: group, error: error)
            // This Mac's own output keeps the group and the reason.
            fputs(LogRedactor.redact(
                "[warn] consolidated report for '\(group.name)' failed: "
                    + error.englishDescription) + "\n", stderr)
            appendFleetLog(message)
            record(message)
        }
    }
}

/// Writes `group`'s two fleet files and says what was written. A group with no fleet figures
/// writes no CSV: that is said with each workspace's reason, and kept in fleet-reports.log,
/// since the background item's output goes nowhere.
func emitFleetFiles(
    group: ReportGroup, lookbackDays: Int, timestamp: String, outputDir: URL,
    summariesFor: (String) -> [DailySummary] = FleetReportEmitter.defaultSummaries,
    say: (String) -> Void, log: (String) -> Void
) throws {
    if let url = try FleetReportEmitter.emit(
        group: group, lookbackDays: lookbackDays, timestamp: timestamp, outputDir: outputDir,
        summariesFor: summariesFor
    ) {
        say("[ok] consolidated fleet report: \(url.lastPathComponent)")
    } else {
        let (members, protectOnly) = FleetReportEmitter.members(
            of: group, summariesFor: summariesFor)
        let reasons = ["no workspace in it has fleet figures"]
            + FleetReportEmitter.memberNotes(members, protectOnly: protectOnly)
        let line = "[warn] no consolidated fleet CSV for '\(group.name)': "
            + reasons.joined(separator: "; ")
        say(LogRedactor.redact(line))
        log(sharedFleetLine(line, group: group, withheld: "[warn] no consolidated fleet CSV."))
    }
    if let url = try FleetWorkbookEmitter.emit(
        group: group, lookbackDays: lookbackDays, timestamp: timestamp, outputDir: outputDir,
        summariesFor: summariesFor
    ) {
        say("[ok] consolidated fleet workbook: \(url.lastPathComponent)")
    }
}

/// `line` as fleet-reports.log may hold it: the log sits on the workspaces root other Macs read,
/// so it names nothing it cannot hide, and is `withheld` when a list of names could not be read.
private func sharedFleetLine(_ line: String, group: ReportGroup, withheld: String) -> String {
    // A failed write names the report file, which is named after the group.
    let line = line.replacingOccurrences(
        of: "fleet-\(ExportNaming.sanitize(group.name))-", with: "fleet-REDACTED_GROUP-")
    let (shared, listed) = LogRedactor.noticingGaps {
        LogRedactor.redactedForSharing(
            line, profiles: group.workspaces, otherNames: [group.name])
    }
    return listed ? shared : "\(withheld) \(AttentionItem.withheldText)"
}

/// The line for a group whose report failed, where it is stored.
func consolidatedFailureLine(group: ReportGroup, error: Error) -> String {
    let cause = error as NSError
    return sharedFleetLine(
        "[warn] consolidated report for '\(group.name)' failed: " + error.englishDescription,
        group: group,
        withheld: "[warn] consolidated report failed (\(cause.domain) \(cause.code)).")
}

/// Append one line to `_fleet-reports/fleet-reports.log` under the workspaces
/// root. Truncates the file when it exceeds 1 MB to keep it bounded.
/// Best-effort — never throws.
@Sendable
private func appendFleetLog(_ message: String) {
    do {
        try FleetReportEmitter.appendLog(message, in: try FleetReportEmitter.consolidatedDir())
    } catch {
        AppLogger.schedule.warning(
            "appendFleetLog: could not write fleet-reports.log: \(error.englishDescription, privacy: .private)"
        )
    }
}

// Webhook fact assembly, the scheduled-run digest/alert senders, and the
// metric-aware strict-prior selection now live in
// `Services/ScheduledRunSignals.swift` (shared with the included CLI). This
// file's scheduled path calls `ScheduledRunSignals.notifyScheduledRun` /
// `.notifyMetricAlerts` / `.notifyScheduledRunFailure`; the fleet dead-man
// overdue digest below stays here — it has no single-run CLI meaning.

/// Headless dead-man overdue digest (2.6 "trust trio" #2). The GUI publishes
/// overdue schedules and posts a once-per-day digest at launch; a host that only
/// ever runs the LaunchAgent (GUI never opened) would otherwise get zero
/// overdue coverage. Call EXACTLY ONCE per `--scheduled-run` process, after all
/// per-profile work, so a fleet-wide missed run still reaches the operator.
///
/// The overdue evaluation spans every profile, but each profile's schedules go
/// only to that profile's own `notify:` webhook; a fleet-wide (`isMulti`)
/// schedule goes to every usable webhook (`OverdueDigestRouting`). A profile
/// with no usable webhook is warned about, never cross-posted. Each send is
/// gated by that workspace's `DayMarker(name: "overdue-notify")`, SHARED with
/// the GUI path so the two never double-fire. Best-effort — never throws.
///
/// Accepted ordering gap (2.6.1 review): running AFTER the per-profile work
/// means a crash during that work suppresses this run's digest. Bounded, not
/// fixed: the backward-looking expected-fire check flags the miss on the next
/// evaluation (~grace period later), and the marker is stamped only after a
/// confirmed send, so a suppressed day retries on the next run.
@Sendable
func notifyOverdueSchedulesHeadless(
    profiles: [String], excluding excluded: Set<String> = [],
    policy: AutomationPolicy = TickEnvironment.storedPolicy(),
    tickState: TickState = TickState.load(),
    now: Date = Date(), runsNextWakeFrom: Date? = nil
) async {
    // A list that cannot be read leaves hand-built schedules out of the digest; say so in the
    // log instead of leaving the silence to be read as "nothing is overdue".
    if let warning = overdueDigestListWarning() {
        AppLogger.webhook.warning("\(warning, privacy: .private)")
        fputs(warning + "\n", stderr)
    }
    // Excluded profiles' own per-profile agents drop out of the fleet digest;
    // isMulti (fleet-wide) entries are never filtered — they cover every profile.
    let schedules = WorkspaceStore.loadSchedules(
        policy: policy,
        baseProfile: ManagedAutomation.managedBaseProfile(names: profiles, policy: policy))
    // One instant (`now`) for the expected fires and the grace test, so they cannot straddle a
    // fire.
    let inputs = overdueDigestInputs(
        LaunchAgentService.healthInputs(
            schedules: schedules, statusProfile: nil, now: now, tickState: tickState),
        excluding: excluded, runsNextWakeFrom: runsNextWakeFrom)
    let overdue = AutomationHealth.evaluate(inputs: inputs, now: now)
        .filter { $0.kind == .overdue }
    guard !overdue.isEmpty else { return }

    let marker = DayMarker(name: "overdue-notify")
    let today = SummaryJSONParser.dateFormatter.string(from: now)
    let runProfiles = profiles.filter { !excluded.contains($0) }
    let targets = notifyTargets(in: runProfiles) {
        marker.isStamped(today, in: $0)
    }
    let routing = OverdueDigestRouting.route(
        overdue: overdue, targets: targets, runProfiles: runProfiles)

    if !routing.undeliverable.isEmpty {
        // A real overdue condition with no webhook to carry it = silence.
        // Warn loudly rather than discover it only by absence — mirrors
        // notifyMetricAlerts' equivalent guard.
        let owners = Set(routing.undeliverable.map { $0.isMulti ? "all profiles" : $0.profile })
            .sorted().joined(separator: ", ")
        let message = "[warn] \(routing.undeliverable.count) overdue schedule(s) for \(owners) "
            + "but no usable notify webhook — overdue digest cannot be delivered"
        AppLogger.webhook.warning("\(message, privacy: .private)")
        fputs(message + "\n", stderr)
    }

    for batch in routing.batches {
        await postOverdueDigest(batch, marker: marker, today: today)
    }
}

/// The inputs a digest judges. A fire at or after `runsNextWakeFrom` came due while the caller's
/// own runs held the lock: the next wake runs it, so it is not overdue yet.
func overdueDigestInputs(
    _ inputs: [LaunchAgentService.ScheduleHealthInput], excluding excluded: Set<String>,
    runsNextWakeFrom: Date?
) -> [LaunchAgentService.ScheduleHealthInput] {
    inputs.filter { input in
        guard input.isMulti || !excluded.contains(input.profile) else { return false }
        guard let since = runsNextWakeFrom, let fire = input.expectedFire else { return true }
        return fire < since
    }
}

/// The `[warn]` line for a digest built while the stored schedules cannot be read, else nil. The
/// file is named, never its path.
func overdueDigestListWarning(store: ScheduleStore = ScheduleStore()) -> String? {
    guard (try? store.read()) == nil else { return nil }
    return "[warn] schedules.json cannot be read; hand-built schedules are left out of the "
        + "overdue digest"
}

/// One overdue card for `batch`. Its outcome opens or clears `webhookRejected` for every
/// profile on the card, each in its own attention record (the app record, as for a heartbeat).
@discardableResult
func postOverdueDigest(
    _ batch: OverdueDigestRouting.Batch, marker: DayMarker, today: String
) async -> DayMarker.SendOutcome {
    // Reuse the GUI's fact builder so the two paths emit byte-identical cards
    // (and honor notify.detail minimal/full the same way).
    let names = batch.profiles.joined(separator: ", ")
    let facts = WorkspaceStore.overdueFacts(
        detail: batch.notify.resolvedDetail, profile: names, overdue: batch.issues)
    let count = batch.issues.count
    // One card can cover several workspaces; it names their organisation only when they agree.
    let organizations = Set(batch.profiles.compactMap(WebhookNotifier.organization(profile:)))
    let organization = organizations.count == 1 ? organizations.first : nil
    let failure = WebhookNotifier.DeliveryFailure()
    let outcome = await marker.sendOnce(
        day: today, in: batch.targets.map(\.workspace),
        onLine: { fputs($0 + "\n", stderr) }
    ) {
        await WebhookNotifier.sendFailed(
            config: batch.notify,
            title: "Scheduled run overdue — \(count) schedule" + (count == 1 ? "" : "s"),
            facts: facts, organization: organization, failure: failure
        )
    }
    for profile in batch.profiles {
        await AttentionLog.recording(profile: profile) {
            ScheduledRunSignals.noteWebhook(outcome, failure: failure)
        }
    }
    switch outcome {
    case .sent:
        print("[info] overdue schedule digest posted headlessly for \(names) (\(count) overdue)")
    case .failed:
        // Stamped only after a confirmed send, so a failed one retries next run.
        let message = "[warn] overdue digest notification failed for \(names): "
            + (failure.reason ?? "unknown")
        fputs(message + "\n", stderr)
        AppLogger.webhook.error("\(message, privacy: .private)")
    case .skipped: break
    }
    return outcome
}

/// A target for each profile in `profiles` whose `config.yaml` `notify:` block is
/// usable, in discovery order. Best-effort per profile — an unreadable config is left out; one
/// that does not decode still contributes its `notify:` block. A case variant is left out: its
/// path is another spelling's folder, whose webhook and day stamps are not its own. `onHeld` gets
/// a profile whose usable webhook `SharedConfigPin` holds, which is no target.
func notifyTargets(
    in profiles: [String], sentToday: (URL) -> Bool, onHeld: (String) -> Void = { _ in }
) -> [OverdueDigestRouting.Target] {
    profiles.compactMap { profile in
        guard ProfileService.isValid(profile),
              ProfileService.caseVariantWorkspace(of: profile) == nil,
              let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        let url = workspace.appendingPathComponent("config.yaml")
        guard FileManager.default.fileExists(atPath: url.path),
              let configured = NotifyConfigLoader.effective(at: url) else { return nil }
        guard let notify = SharedConfigPin.effectiveNotify(configured, profile: profile) else {
            if configured.isUsable { onHeld(profile) }
            return nil
        }
        guard notify.isUsable else { return nil }
        return OverdueDigestRouting.Target(
            profile: profile, notify: notify, workspace: workspace,
            sentToday: sentToday(workspace))
    }
}

/// True unless `value` looks like another flag — guards `args[idx + 1]` reads
/// against silently consuming a missing value's own flag name (e.g.
/// `--profile --all-profiles` taking "--all-profiles" as the profile).
private func isFlagValue(_ value: String) -> Bool { !value.hasPrefix("--") }

/// A workspace in `missing` (its jamf-cli profile does not exist) is skipped, not run: every
/// command would fail. One `[warn]` line, and a Needs attention item in that workspace that a
/// run of it clears once the profile exists.
private func skippedForMissingProfile(_ profile: String, missing: Set<String>) async -> Bool {
    guard missing.contains(profile) else { return false }
    let line = "[warn] skipping \(profile): jamf-cli has no profile of that name. Finish its "
        + "setup, exclude it in Automation, or remove its workspace folder."
    fputs(line + "\n", stderr)
    AppLogger.schedule.warning("\(line, privacy: .private)")
    await AttentionLog.recording(profile: profile) {
        AttentionLog.raise(.jamfCLIProfileMissing,
            fixed: LK("jamf-cli has no profile for this workspace, so scheduled runs skip it"))
    }
    return true
}

@Sendable
private func scheduledRunSingle(
    profile: String,
    mode: Schedule.RunMode,
    tiers: Set<CollectionTier>?,
    verbose: Bool,
    label: String?,
    honesty: CollectHonestyWatcher,
    retiredCSVAssisted: Bool,
    progress: ReportEngine.RunProgress = ReportEngine.RunProgress(),
    continuing: SplitDay.ProfileProgress? = nil,
    triesBackupAgain: Bool = false,
    continuedByTick: Bool = false
) async -> Int32 {
    // Its attention items go into the run's status file once the recorder opens it, after
    // the failure card; a run refused before that writes none.
    await AttentionLog.recording(profile: profile, usesAppRecord: false) {
        await SharedConfigPin.announcingOnce {
            await scheduledRunSingleBody(
                profile: profile, mode: mode, tiers: tiers, verbose: verbose,
                label: label, honesty: honesty, retiredCSVAssisted: retiredCSVAssisted,
                progress: progress, continuing: continuing, triesBackupAgain: triesBackupAgain,
                continuedByTick: continuedByTick)
        }
    }
}

@Sendable
private func scheduledRunSingleBody(
    profile: String,
    mode: Schedule.RunMode,
    tiers: Set<CollectionTier>?,
    verbose: Bool,
    label: String?,
    honesty: CollectHonestyWatcher,
    retiredCSVAssisted: Bool,
    progress: ReportEngine.RunProgress = ReportEngine.RunProgress(),
    continuing: SplitDay.ProfileProgress? = nil,
    triesBackupAgain: Bool = false,
    continuedByTick: Bool = false
) async -> Int32 {
    // The run's day for its summary and its metric alerts, however long the collect takes.
    let runStart = Date()
    guard let workspaceID = WorkspaceID(profile) else {
        fputs("[error] Invalid profile '\(ConfigSchema.displayText(profile))'\n", stderr)
        return 1
    }
    // A case variant's path is another spelling's folder on a case-insensitive volume: its
    // config.yaml (and webhook) is not read and nothing is written there. Only a folder named
    // exactly as the profile, its own on a case-sensitive volume, is.
    let caseVariant = ProfileService.caseVariantRefusal(of: profile)
    let ownsFolder = caseVariant == nil || ProfileService
        .workspaceFolderNames(matching: ProfileName.folderKey(profile)).contains(profile)
    let workspace = WorkspacePaths.workspaceURL(for: workspaceID)
    // `runSchedule` skips a workspace with no jamf-cli profile before this, so it has one now.
    if mode != .jamfCLIOnly { AttentionLog.clear(.jamfCLIProfileMissing) }

    // Loaded once for the product refusal, the version preflight, routing and generate. A
    // config.yaml that exists but does not decode is kept as an error, not read as "no config":
    // the product (School, Pro) cannot be told from it, and reading it as Jamf Pro refused a
    // School profile with exit 0 on every run.
    let configURL = workspace.appendingPathComponent("config.yaml")
    var configError: Error?
    var earlyConfig: ReportConfig?
    do {
        earlyConfig = ownsFolder ? try ConfigLoader.loadIfPresent(from: configURL) : nil
    } catch {
        earlyConfig = nil
        configError = error
    }
    if ownsFolder, configError == nil {
        EnvironmentAttention.noteRun(profile: profile, config: earlyConfig)
    }
    // A config the full decode rejects still carries the webhook the failure card goes to.
    let routingNotify = configError == nil ? nil : NotifyConfigLoader.scoped(at: configURL)
    // A School login nobody has collected has no config.yaml to say so. jamf-cli-only never
    // calls jamf-cli, so it never asks.
    let schoolCheck: CollectRouter.UnpreparedSchoolCheck =
        mode != .jamfCLIOnly && configError == nil && caseVariant == nil && ownsFolder
        ? CollectRouter.unpreparedSchoolCheck(profile: profile, config: earlyConfig)
        : .notApplicable
    let unpreparedSchool = schoolCheck == .school
    if earlyConfig == nil, configError == nil {
        let verdict = unpreparedSchool ? "a Jamf School login"
            : schoolCheck == .unknown
            ? "jamf-cli gave no answer twice, so the product is not known; treating as Jamf Pro"
            : "treating as Jamf Pro"
        AppLogger.schedule.warning("""
            [routing] no usable config for \(profile, privacy: .private): \
            \(verdict, privacy: .public)
            """)
    }

    let labelProfile = workspaceID.labelComponent
    let runLabel = label ?? "\(LaunchAgentWriter.labelPrefix).\(labelProfile).\(mode.rawValue)"
    // One failure card a day per schedule and profile for the same failure (hourly retries).
    let cardKey = "\(runLabel).\(labelProfile)"

    // A profile of another product (Protect, Security Cloud, organization level) can never run
    // a Jamf Pro schedule, so every retry would fail the same way. Refused before the full
    // recorder opens; like a School backup, it ends the run as a success
    // so the tick does not retry it and no failure webhook is posted. jamf-cli-only reads the
    // cache and sends no command. A case variant (another spelling owns the folder) is refused
    // the same way in every mode. A workspace (a folder with a config.yaml) gets a one-line run
    // record marked refused; a leftover folder, a login with none (Protect) and another
    // spelling's folder get nothing written into them.
    let productRefusal: () -> String? = {
        guard mode != .jamfCLIOnly, configError == nil else { return nil }
        return CollectRouter.runRefusal(
            profile: profile, operation: "Scheduled \(mode.rawValue) run", config: earlyConfig,
            beforeWorkspaceSetup: true, schoolCheck: schoolCheck)
    }
    let notItsOwn = caseVariant ?? ProfileService.connectedProfileRefusal(of: profile)
    if let refusal = notItsOwn ?? productRefusal() {
        // A login that waits for a Confirm is not one to take off the schedule.
        let waits = notItsOwn == nil
            && CollectRouter.waitsForProtectConfirm(profile: profile, config: earlyConfig)
        let message = "[skip] scheduled \(mode.rawValue) run skipped for '\(profile)': "
            + "\(refusal). Not a failure. "
            + (waits ? "Confirm it there and the schedule runs again."
                : "Exclude this profile from the schedule to stop scheduling it.")
        fputs(message + "\n", stderr)
        AppLogger.schedule.notice("\(LogRedactor.redact(message), privacy: .private)")
        if ownsFolder, ConfigLoader.isPresent(configURL),
           let refusedRecorder = ScheduledRunRecorder(workspace: workspace, label: runLabel) {
            if waits {
                // The run ends before its checkpoint, and this workspace is the one that has to
                // hear what the checkpoint says.
                AttentionLog.current?.record(
                    into: refusedRecorder.statusURL,
                    runLog: refusedRecorder.logURL.lastPathComponent)
                SharedConfigPin.checkpoint(profile: profile) { line in
                    fputs(line.text + "\n", stderr)
                    refusedRecorder.record(line.text)
                }
            }
            refusedRecorder.record(message)
            if caseVariant == nil {
                ScheduledRunSignals.noteHeldCard(
                    earlyConfig?.notify, profile: profile, recorder: refusedRecorder)
            }
            refusedRecorder.finish(outcome: .skipped, refused: true)
        }
        progress.refused = true
        progress.outcome = .skipped
        // Exit 0 so the tick does not retry it, but not silence: one card a day. Never for a case
        // variant, whose webhook and stamp folder are another spelling's (`notifyTargets`).
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: caseVariant == nil ? earlyConfig : nil, profile: profile, mode: mode,
            errorDescription: refusal, recorder: nil, scheduleKey: cardKey)
        return 0
    }

    // Per-run record in <workspace>/automation/ — this is what Run History
    // and the Schedules "Last Run" column read. Only a pre-2.8 plist still loaded writes
    // ~/Library/Logs/JamfReports/<label>/; R6 trashes the folder once its plist is gone.
    // Legacy plists without --label fall back to a profile+mode label so
    // their runs are recorded too.
    let recorder = ScheduledRunRecorder(workspace: workspace, label: runLabel)
    if let recorder {
        AttentionLog.current?.record(
            into: recorder.statusURL, runLog: recorder.logURL.lastPathComponent)
        AttentionLog.clear(.runLogNotWritten)
    } else {
        fputs("[warn] could not open run record in automation/logs — run will not appear in Run History\n", stderr)
        AttentionLog.raiseRunLogNotWritten(workspace: workspace, label: runLabel)
    }
    func noteHeldCard() {
        ScheduledRunSignals.noteHeldCard(
            earlyConfig?.notify ?? routingNotify, profile: profile, recorder: recorder)
    }
    // Every finish below goes through here, so the record and the outcome the tick carries to
    // the process exit agree, a run with no record included.
    // A failed run says why when its error names a cause (`RunFailureCause`), so the schedule's row
    // can tell a rotated secret from a missing jamf-cli instead of reading the exit code alone.
    // Set where a continuation leaves its collect to a peer's recent one: what that did not
    // cover, and that the run is judged by it and no longer reads as skipped.
    var uncovered: [String] = []
    var judgedByPeer = false
    func deferred() -> Bool { honesty.stoodDown && !judgedByPeer }
    func judged(_ outcome: RunOutcome) -> RunOutcome {
        judgedByPeer && outcome == .skipped ? .ok : outcome
    }
    // Sources a stop left that nothing will continue (none while the background item will), and
    // those a peer's collect did not cover.
    func sourcesLeftBehind() -> Int {
        uncovered.count + (SplitCollect.postsDaySignals(
            stop: progress.stop, mode: mode, protectOnly: progress.protectOnly,
            continuedByTick: continuedByTick) ? progress.left.count : 0)
    }
    func finish(
        _ outcome: RunOutcome, exitCode: Int32 = 0, sheetFailures: Int = 0, artifacts: [URL] = [],
        failureCause: RunFailureCause? = nil
    ) {
        let outcome = outcome == .ok && sourcesLeftBehind() > 0 ? .partial : outcome
        progress.outcome = outcome
        if outcome == .failed { noteHeldCard() }
        recorder?.finish(
            outcome: outcome, exitCode: exitCode, sheetFailures: sheetFailures,
            artifacts: artifacts, failureCause: failureCause)
    }
    // A collect where no source landed exits 0 to the tick but failed: its card, through the
    // same one-a-day key as any failure.
    func notifyNothingLanded(_ config: ReportConfig?) async {
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: config, profile: profile, mode: mode,
            errorDescription: ReportEngine.noSourceLandedReason, recorder: nil,
            fallbackNotify: routingNotify, scheduleKey: cardKey)
    }

    // `ReportEngine.collect` returns Void — CollectRouter's typealias and its
    // test spies depend on that — so the two facts that make a bare exit 0 a
    // lie arrive on the log stream instead: this Mac stood down for a peer, or
    // the day's summary never reached disk. Watching the stream is what lets
    // the completion line and the webhook below say which one happened. The
    // caller owns `honesty` so it can read `incomplete` after the run and
    // decide on a same-day retry without the exit code having to change.
    let onLine: @Sendable (CLIBridge.LogLine) -> Void = { line in
        honesty.observe(line.text)
        recorder?.record(line.text)
        if let echo = scheduledRunEcho(line, verbose: verbose) {
            print(isatty(STDOUT_FILENO) == 1 ? CLIRun.terminalSafe(echo) : echo)
        }
    }

    for line in SystemProxy.scheduledRun.runLines {
        let level: CLIBridge.LogLevel = line.hasPrefix("[warn]") ? .warn : .info
        onLine(.init(timestamp: Date(), level: level, text: line))
    }

    if retiredCSVAssisted {
        onLine(.init(timestamp: Date(), level: .info, text:
            "[info] schedule \(runLabel): csv-assisted mode was retired in 2.11; "
            + "ran as jamf-cli-full"))
    }

    // Version-floor preflight (v2.2.0 Phase 3): below the floor a scheduled run stops before
    // any collect/backup, so it never writes data from a binary the app cannot drive.
    // jamf-cli-only generates from cache and never calls jamf-cli, so it is exempt; an absent
    // jamf-cli or an unknown version is also exempt (the collect path handles it).
    if mode != .jamfCLIOnly, let belowVersion = JamfCLIInstaller.installedVersionBelowFloor() {
        let line = JamfCLIInstaller.floorLine(installed: belowVersion, profile: profile)
        fputs(line + "\n", stderr)
        recorder?.record(line)
        finish(.failed, exitCode: 1, failureCause: .jamfCLITooOld)
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: earlyConfig, profile: profile, mode: mode,
            errorDescription: line, recorder: nil, fallbackNotify: routingNotify,
            scheduleKey: cardKey)
        return 1
    }

    // A School login nobody has collected has no config.yaml to say so, and the product check
    // above let it through on the promise that its workspace is created next, as `collect` does.
    // Routed from no file it would read as Jamf Pro and fail every tick. A backup of it is skipped
    // below as School and makes nothing, and a run below the version floor stopped above.
    var setupFailure: String?
    var setupFailureCause: RunFailureCause?
    if unpreparedSchool, mode != .backup {
        do {
            try await CLIBridge().ensureWorkspace(profile: profile, onLine: onLine)
            do { earlyConfig = try ConfigLoader.loadIfPresent(from: configURL) } catch {
                configError = error
            }
        } catch {
            setupFailure = "workspace setup failed: \(error.englishDescription)"
            setupFailureCause = RunFailureCause(error: error)
        }
    }

    let routingConfig = earlyConfig

    // Nothing that sends a command can be routed without the file: read as nil, a School profile
    // would back up and collect as Jamf Pro. The CLI `backup` fails the same way.
    if mode != .jamfCLIOnly,
       let failure = setupFailure ?? configError.map(ConfigLoader.undecodableText) {
        let message = LogRedactor.redact("[error] '\(profile)': " + failure)
        fputs(message + "\n", stderr)
        recorder?.record(
            configRefusal: setupFailure == nil ? configError : nil, nothingRan: true, or: message)
        finish(
            .failed, exitCode: 1,
            failureCause: setupFailure == nil ? .configUnreadable : setupFailureCause)
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: nil, profile: profile, mode: mode,
            errorDescription: failure, recorder: nil,
            fallbackNotify: routingNotify, scheduleKey: cardKey)
        return 1
    }

    // Shared workspace: a config.yaml value another Mac changed since this one pinned it is
    // not followed (folders, retention, webhook); the run says which and carries on.
    SharedConfigPin.checkpoint(profile: profile, onLine: onLine)

    // Backup mode (v2.2.0): export configuration objects; no collect, no
    // generate. Retention prunes scheduled backups beyond the newest 10 and
    // sweeps abandoned .tmp-* staging dirs.
    if mode == .backup {
        // `pro backup` is a Jamf Pro-namespace command, so it can only ever
        // succeed for a Jamf Pro profile. Running it against a Jamf School
        // profile fails identically on every retry, which pins a permanent
        // "Backup failed" health row the operator has no way to clear (#213).
        // A schedule that has nothing to do for a profile is not a failed
        // schedule — log why and return success.
        let backupDetected = ProfileProductType.detect(from: routingConfig, profile: profile)
        let environment = EnvironmentProfiles.resolve(config: routingConfig, workspace: profile)
        let protectOnly = environment.isConfirmedProtectOnly(workspace: profile)
        if environment.isProtectOnly, !protectOnly {
            let warning = "[warn] '\(profile)': "
                + CollectRouter.protectNotConfirmedReason(environment, profile: profile)
                + "; the backup is refused until it is"
            print(warning)
            recorder?.record(warning)
        }
        // A Jamf School workspace with Protect backs up Protect alone (2.12).
        guard backupDetected.type == .jamfPro || environment.isSchoolWithProtect, !protectOnly,
              !unpreparedSchool
        else {
            let reason = protectOnly
                ? "'\(profile)' holds only a Jamf Protect profile, and a workspace with only "
                    + "Jamf Protect is not backed up by this app"
                : unpreparedSchool
                    ? CollectRouter.unpreparedSchoolBackupReason(profile: profile)
                    : CollectRouter.schoolBackupReason(profile: profile)
            let message = "[skip] scheduled backup skipped for '\(profile)': "
                + "\(reason). Not a failure. Exclude this profile from the backup schedule to "
                + "stop scheduling it."
            print(message)
            recorder?.record(message)
            finish(.skipped)
            progress.refused = true
            return 0
        }
        // Decided here, where the card is sent, so the card names a retry only when there is one.
        func noteRetry(_ cause: RunFailureCause?, exit: Int32?) {
            guard triesBackupAgain,
                  RunFailureCause.backupRetryCouldHelp(cause, exit: exit) else { return }
            progress.backupRetryAt = BackupRetry.time(
                failedAt: Date(), startedAt: progress.scheduleStart)
        }
        // A card names the later try only once that is saved, which the tick does after this run.
        func sendCard(_ error: String) async {
            let started = progress.scheduleStart
            let send: RetryCard = { retrySaved in
                await ScheduledRunSignals.notifyScheduledRunFailure(
                    config: routingConfig, profile: profile, mode: mode,
                    errorDescription: error, recorder: nil, fallbackNotify: routingNotify,
                    scheduleKey: cardKey, isTriedAgain: retrySaved, cardDay: started)
            }
            guard progress.backupRetryAt != nil else { return await send(false) }
            let log = AttentionLog.current?.following()
            progress.retryCard = { saved in
                await AttentionLog.$current.withValue(log) { await send(saved) }
                log?.commit()
            }
        }
        do {
            let bridge = CLIBridge()
            let run = try await bridge.backupRun(
                profile: profile,
                label: "scheduled-\(BackupMaintenance.dateStamp())",
                onLine: onLine
            )
            let exit = run.exit
            progress.ranToEnd = exit == 0
            // Exit 7 keeps its partial export on disk, so retention has to see
            // it — otherwise partial backups accumulate unpruned forever. The
            // run itself still reports non-success: an incomplete backup is not
            // a restore point, and the row should stay red until it's fixed.
            let keptNote = CLIBridge.backupOutputIsPrunable(exit: exit)
                ? BackupMaintenance.performPostSuccessHousekeeping(
                    profile: profile, justFinished: run.folder, onLine: onLine)
                : nil
            // Explain the exit code (cause + remediation) instead of a bare
            // integer — same translation the GUI's Backups screen already shows
            // for this identical failure.
            // A partial backup says what is still there to restore from.
            let failureDetail: String? = exit == 0 ? nil : BackupMaintenance.failureDetail(
                run.failureText(operation: "Scheduled backup for '\(profile)'"),
                exit: exit, keptNote: keptNote)
            // The Jamf Pro backup stands when only Protect fell short: exit stays 0 and the
            // `[partial]` line, kept inside the log tail Run History reads, makes it Partial.
            // Partial is not tried again the same day (`BackupRetry` is for a failure only).
            let message = failureDetail.map { "[error] " + $0 }
                ?? (honesty.incomplete
                    ? "[partial] scheduled backup for '\(profile)' is incomplete; the lines "
                        + "above say which product's part is missing"
                    : run.folder == nil
                    ? "[ok] scheduled backup ran for '\(profile)' and kept nothing: no Jamf Pro "
                        + "part was written and Jamf Protect left no objects"
                    : "[ok] scheduled backup complete for '\(profile)'"
                        + (run.missing == nil ? "" : ", without Jamf Protect"))
            if failureDetail == nil { print(message) } else { fputs(message + "\n", stderr) }
            recorder?.record(message)
            if failureDetail == nil, run.missing != nil { noteHeldCard() }
            // The CLI's rule. The tick's retries read the raw `exit` returned below.
            finish(
                RunOutcome.backup(
                    code: exit, keptNothing: run.folder == nil, incomplete: honesty.incomplete),
                exitCode: exit,
                failureCause: run.cause)
            // Post the failure digest — backup returns before the outer catch, so
            // without this an operator watching the notify webhook gets silence
            // for every unattended backup failure and reads it as success.
            // Best-effort, after the recorder is finished so webhook latency
            // never blocks the exit path.
            if let failureDetail {
                noteRetry(run.cause, exit: exit)
                ScheduledRunSignals.giveBackPartStamp(after: run.hasNoHeldPart, profile: profile)
                await sendCard(
                    ScheduledRunSignals.failureText(failureDetail, missing: run.missing))
            } else {
                // A run that lacks a part exits 0 and is told all the same.
                await ScheduledRunSignals.notifyMissingPart(
                    run.missing, config: routingConfig, profile: profile,
                    fallbackNotify: routingNotify, scheduleKey: cardKey,
                    cardDay: progress.scheduleStart)
            }
            return exit
        } catch {
            let errorDesc = ConfigLoader.unreadableText(for: error)
            let message = LogRedactor.redact(
                "[error] scheduled backup failed for '\(profile)': \(errorDesc)")
            fputs(message + "\n", stderr)
            recorder?.record(configRefusal: error, or: message)
            let cause = RunFailureCause(error: error)
            finish(.failed, exitCode: 1, failureCause: cause)
            noteRetry(cause, exit: nil)
            await sendCard(errorDesc)
            return 1
        }
    }

    do {
        // jamf-cli-only generates from cache only — no collect, no fresh API calls.
        // The other modes all need fresh snapshots.
        if mode != .jamfCLIOnly {
            // PR-23 T-20: the schedule's plist pins the tier set via
            // --tiers. When present, it wins — it's the operator's choice
            // (or the form's mode-derived default). When absent (pre-PR-23
            // plists, or any caller that doesn't pass tiers), fall back to
            // the mode default: snapshot-only → Refresh only (PR-22 T-10),
            // the generate modes → all tiers.
            let resolvedTiers = tiers ?? mode.defaultTiers
            // Route to the correct collect function(s) based on profile product type.
            // The caller decides whether the once-a-day guard applies (`isSameDayRetry`); `force`
            // is a School collect-then-generate's, past School's 12 h cadence (`forcesCollect`).
            // A scheduled run gives the lock up between sources once its budget is used or
            // someone asks for a refresh in the app; what is left stays due.
            // A continuation of today's split collect is never forced (Jamf School's
            // collect-then-generate included): it collects only what is still due.
            progress.protectOnly = EnvironmentProfiles.resolve(
                config: routingConfig, workspace: profile)
                .isConfirmedProtectOnly(workspace: profile)
            if let continuing {
                let done = continuing.planned.filter { !continuing.left.contains($0) }.count
                onLine(.init(timestamp: Date(), level: .info, text: "[info] continuing the "
                    + "collect: \(done) of \(continuing.planned.count) sources collected so far"))
            }
            let force = continuing == nil && mode.forcesCollect(
                for: ProfileProductType.detect(from: routingConfig, profile: profile).type)
            try await ReportEngine.$runProgress.withValue(progress) {
                try await ReportEngine.asScheduledRun {
                    try await ReportEngine.stoppingBetweenSources(profile: profile) {
                        try await CollectRouter.run(
                            workspace: try WorkspaceID(validating: profile),
                            tiers: resolvedTiers,
                            force: force,
                            config: routingConfig,
                            now: runStart,
                            onLine: onLine
                        )
                    }
                }
            }
            // Tighten permissions on collected snapshots immediately after
            // collect, before generate, so a crash or early exit still
            // leaves collected files at 0600. Mirrors the GUI's tightenOnSuccess.
            await WorkspacePermissionHardener.tightenOffMain(profile: profile)
            // A peer's stamp says it ran, not what it fetched. A live claim also marks the
            // run incomplete, and is told as before.
            if let continuing, honesty.stoodDown, !honesty.incomplete {
                uncovered = ReportEngine.notCovered(
                    continuing.left, since: continuing.lastFinished, now: Date(),
                    collectSkip: SharedConfigPin.collectSkip(
                        configured: earlyConfig?.jamfCli?.collectSkip, profile: profile),
                    profile: profile)
                judgedByPeer = true
                if uncovered.isEmpty {
                    let peer = SharedWorkspace.newestOtherCollect(profile: profile)?.host.display
                    let line = "[info] the sources left (\(continuing.left.count)) were "
                        + "collected by \(peer ?? "another Mac")"
                    print(line)
                    recorder?.record(line)
                }
            }
            progress.collected = progress.stop == nil && uncovered.isEmpty && !deferred()
        }
        // A run that the background item will continue is not the end of the collect: its cards
        // wait for the run that finishes it, so a split day posts one. Metric alerts do not wait
        // (the ledger sends each rule once a day).
        // A continuation that stops again also skips its report; the day's first part keeps its.
        let postsCard = SplitCollect.postsDaySignals(
            stop: progress.stop, mode: mode, protectOnly: progress.protectOnly,
            continuedByTick: continuedByTick)
        let continuesLater = continuing != nil && !postsCard
        let left = sourcesLeftBehind()
        if left > 0 {
            let names = uncovered.isEmpty ? "" : ": " + uncovered.joined(separator: ", ")
            let line = "[partial] Sources not collected: \(left)\(names)"
            print(line)
            recorder?.record(line)
        }
        // The card for what is left where the run makes no report of its own.
        func tellSourcesLeft(_ config: ReportConfig?) async {
            guard left > 0 else { return }
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: mode, artifact: nil, partial: true,
                sourcesNotCollected: left, recorder: recorder, now: runStart)
        }
        // snapshot-only stops after collect; summary.json is already written.
        // Only Jamf Pro collect (via ReportEngine.collect) writes summary.json;
        // School collect does not — avoid a false "Trends updated" claim for School.
        if mode == .snapshotOnly {
            let detected = ProfileProductType.detect(from: routingConfig, profile: profile)
            // Trends only moved if a Jamf Pro collect ran AND its summary
            // reached disk. Claiming it otherwise is the specific lie this
            // release is closing: the operator reads "Trends updated" as proof
            // the fleet was polled today.
            let protectOnly = EnvironmentProfiles.resolve(config: routingConfig, workspace: profile)
                .isConfirmedProtectOnly(workspace: profile)
            let trendsSuffix = detected.type == .jamfPro && !protectOnly
                && honesty.advancedTrends
                ? " — Trends updated" : ""
            let outcome = judged(honesty.reportOutcome())
            let message = deferred()
                ? "[ok] scheduled snapshot for '\(profile)' stood down — another machine "
                    + "in this shared workspace collected recently"
                : outcome == .failed
                ? "[error] scheduled snapshot for '\(profile)' failed: "
                    + ReportEngine.noSourceLandedReason
                : "[ok] scheduled snapshot complete for '\(profile)'\(trendsSuffix)"
            if outcome == .failed { fputs(message + "\n", stderr) } else { print(message) }
            recorder?.record(message)
            // A snapshot-only run's entire product is the day's summary — it
            // renders no workbook — so a success card from a run that wrote no
            // summary names an artifact that does not exist. Both markers
            // therefore suppress it: a stand-down (nothing collected) and a
            // summary that never reached disk. Exit 0 is still right for both —
            // standing down is the coordination working, and the `[partial]`
            // line already downgrades the run in Run History. The failure-card
            // path is unchanged: a run that threw never gets here.
            // A run that left sources nothing will collect is told even without a new summary.
            if outcome != .failed, postsCard, honesty.producedFreshSnapshot || left > 0 {
                await ScheduledRunSignals.notifyScheduledRun(
                    config: routingConfig, profile: profile, mode: mode,
                    artifact: nil, partial: outcome == .partial || left > 0,
                    sourcesNotCollected: left, recorder: recorder, now: runStart
                )
            }
            // The alert rules ask the full run's question, not the card's: a write that failed
            // after this run wrote its own summary leaves that file on disk, so they are judged.
            if ScheduledRunSignals.evaluatesAlertsAfterRun(mode: mode, honesty: honesty) {
                await ScheduledRunSignals.notifyMetricAlerts(
                    config: routingConfig, profile: profile, workspace: workspace,
                    recorder: recorder, now: runStart
                )
            } else if let held = ScheduledRunSignals.alertsHeldLine(config: routingConfig) {
                recorder?.record(held)
            }
            ScheduledRunSignals.recordConfigHealth(profile: profile, recorder: recorder)
            finish(outcome)
            if outcome == .failed { await notifyNothingLanded(routingConfig) }
            // A stand-down collected nothing: skipped on purpose, like a refusal.
            progress.ranToEnd = !deferred()
            progress.refused = deferred()
            return 0
        }

        if continuesLater {
            let line = "[info] report not generated: today's collect is still being continued"
            print(line)
            recorder?.record(line)
            // D2/D4: the slice that ran is ok, exit 0; the day's last slice gives the verdict.
            finish(.ok)
            return 0
        }
        let config = try routingConfig ?? ConfigLoader.load(from: configURL)
        let dataDir = try WorkspacePaths.dataDir(for: profile)

        // A collect that brought nothing to a workspace that holds nothing leaves no report to
        // make. The run ends with that cause: `generate` would refuse with "Run 'collect' first",
        // which is what this run just did.
        // Over the kinds `generate` judges: a Protect-only report reads the Protect ones alone.
        let kinds = EnvironmentProfiles.showsProtectOnlyReport(config: config, workspace: profile)
            ? DataFreshnessHealth.protectKinds : nil
        if mode != .jamfCLIOnly, ReportEngine.nothingCollected(in: dataDir, of: kinds) {
            let outcome = honesty.reportOutcome()
            if outcome == .failed || honesty.stoodDown {
                let message = honesty.stoodDown
                    ? "[info] report not generated: another machine in this shared workspace "
                        + "is collecting or just did, and nothing it saved is here yet"
                    : "[error] scheduled run for '\(profile)' failed: "
                        + ReportEngine.noSourceLandedReason
                if outcome == .failed { fputs(message + "\n", stderr) } else { print(message) }
                recorder?.record(message)
                // A peer's collect that did not cover what this run left is still told.
                let told = outcome != .failed && left > 0
                if told { await tellSourcesLeft(config) }
                finish(told ? .partial : outcome)
                if outcome == .failed { await notifyNothingLanded(config) }
                progress.ranToEnd = !honesty.stoodDown
                progress.refused = honesty.stoodDown
                return 0
            }
            // Stopped before its first source (a refresh asked for in the app): nothing failed, and
            // what is left is collected by that refresh or a later run, as for a continued day.
            if progress.stop != nil {
                let line = "[info] report not generated: the collect stopped before anything was "
                    + "saved"
                print(line)
                recorder?.record(line)
                await tellSourcesLeft(config)
                finish(.ok)
                return 0
            }
        }

        // Shared workspaces: don't render the same report twice. Placed here
        // rather than inside ReportEngine.generate, which derives its profile
        // from config and has many callers — the duplicates come from two
        // LaunchAgents firing, and this is where both of those land.
        //
        // No freshness check: "has someone collected recently" governs
        // collecting, not rendering. A scheduled generate only defers to a peer
        // actively writing right now.
        var holdsGenerateClaim = false
        switch ReportEngine.coordinationGate(
            profile: profile, force: false, operation: "generate", checkFreshness: false
        ) {
        case .standDown(let reason):
            // Same `[partial]` line the collect-side twin emits: two runs that
            // both did nothing must read alike in Run History, or a deferred
            // generate looks like a report that rendered.
            let line = ReportEngine.standDownLine(reason: reason)
            print(line)
            recorder?.record(line)
            // A peer writing the report fetches nothing this run left, so it is still told.
            await tellSourcesLeft(config)
            finish(left > 0 ? .partial : .skipped)
            // Nothing rendered: skipped on purpose, like a refusal.
            progress.refused = true
            return 0
        case .proceed(let state, let notes):
            holdsGenerateClaim = state.holdsClaim
            for note in notes {
                print(note)
                recorder?.record(note)
            }
        }
        // Renewed while the report renders, as a collect renews its claim.
        let claimHold = SharedWorkspace.ClaimHold(
            profile: profile, operation: "generate", holds: holdsGenerateClaim,
            ttl: config.sharedWorkspace?.claimTTL ?? SharedWorkspaceConfig().claimTTL)
        defer { claimHold.end() }

        let engine = ReportEngine(config: config, dataDir: dataDir, workspace: workspaceID)
        // A School workspace has no Jamf Pro snapshots: the Pro engine would write a
        // workbook with every sheet skipped.
        let isSchool = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        let outputURL = try engine.resolveOutputURL(
            stem: ExportNaming.reportKind(
                for: .xlsx, schoolMode: isSchool, prefix: config.filePrefix), onLine: onLine)
        // Per-sheet [fail] lines go through onLine, so the recorder keeps them.
        let template = FullInstanceTemplate()
        let generated: GeneratedReport
        if isSchool {
            generated = try await ReportEngine.schoolGenerateReport(
                config: config, dataDir: dataDir, outputURL: outputURL, workspace: workspaceID,
                now: runStart, onLine: onLine)
        } else {
            generated = try await engine.generateReport(
                outputURL: outputURL, template: template, now: runStart, onLine: onLine)
        }
        let failures = generated.failures
        if !failures.isEmpty {
            let partialMsg = partialRunMarker(sheetFailures: failures.count)
            recorder?.record(partialMsg)
        }
        // html.with_workbook: a failure is one [warn] line and leaves this run's result alone; an
        // HTML written without a source it could not read makes the run partial.
        // There is no School HTML report.
        var html: (url: URL?, unreadSources: [UnreadSource]) = (nil, [])
        if !isSchool {
            html = await engine.writeHTMLWithWorkbook(
                besideWorkbook: outputURL, template: template, now: runStart, onLine: onLine)
        }
        // The run manifest (and its timestamp when configured); a failure is one [warn] line.
        await ReportEngine.sealRun(
            artifacts: [outputURL, html.url, generated.csvFolder].compactMap { $0 },
            config: config, profile: profile, onLine: onLine)
        let message = "[ok] scheduled run complete for '\(profile)': \(outputURL.lastPathComponent)"
        print(message)
        recorder?.record(message)
        // Tighten permissions on generated report and any newly written files.
        await WorkspacePermissionHardener.tightenOffMain(profile: profile)
        // Decided before the cards: a collect that landed nothing posts the failure card, not
        // the success card for a report rendered from the cache. A stand-down keeps today's row
        // unless a sheet failed to write.
        let outcome = judged(honesty.reportOutcome(
            sheetFailures: failures.count, reportIncomplete: !html.unreadSources.isEmpty))
        if postsCard, outcome != .failed {
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: mode,
                artifact: outputURL.lastPathComponent,
                sheetFailures: failures.count, unreadSources: html.unreadSources,
                csvFolderMissing: config.output?.writesCSVFolder == true
                    && generated.csvFolder == nil,
                partial: outcome == .partial || left > 0, sourcesNotCollected: left,
                recorder: recorder, now: runStart
            )
        }
        // jamf-cli-only generates from cache without a fresh collect, so its
        // summary isn't "just produced" — skip alerting for it. A collect that
        // stood down for a peer, or whose summary write failed, is the same situation
        // arrived at differently: the report is real (it rendered from cache), but no
        // summary was written this run, so there is nothing new to alert on.
        if ScheduledRunSignals.evaluatesAlertsAfterRun(mode: mode, honesty: honesty) {
            await ScheduledRunSignals.notifyMetricAlerts(
                config: config, profile: profile, workspace: workspace, recorder: recorder,
                now: runStart
            )
        } else if mode != .jamfCLIOnly,
                  let held = ScheduledRunSignals.alertsHeldLine(config: config) {
            recorder?.record(held)
        }
        ScheduledRunSignals.recordConfigHealth(profile: profile, recorder: recorder)
        finish(
            outcome, sheetFailures: failures.count,
            artifacts: [outputURL] + (html.url.map { [$0] } ?? [])
                + (generated.csvFolder.map { [$0] } ?? []))
        if outcome == .failed { await notifyNothingLanded(config) }
        progress.ranToEnd = true
        return 0
    } catch {
        let errorDesc = ConfigLoader.unreadableText(for: error)
        let message = LogRedactor.redact("[error] '\(profile)': \(errorDesc)")
        fputs(message + "\n", stderr)
        recorder?.record(configRefusal: error, or: message)
        finish(.failed, exitCode: 1, failureCause: RunFailureCause(error: error))
        // Post failure digest — best-effort, after recorder is finished so the
        // webhook send latency never blocks the exit path.
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: routingConfig, profile: profile, mode: mode,
            errorDescription: errorDesc, recorder: nil, fallbackNotify: routingNotify,
            scheduleKey: cardKey
        )
        return 1
    }
}

/// The flags the app writes into a schedule's `--scheduled-run` arguments, read in one place.
/// A bad value means a hand-written caller, so it is a usage error (exit 64), not a default.
/// Flags a plist written before 2.8 omits (`--mode`, `--tiers`, `--label`) stay optional.
struct ScheduledRunArguments {
    var modeArg: String?
    var mode: Schedule.RunMode = .jamfCLIOnly
    var tiers: Set<CollectionTier>?
    var label: String?
    var excludeProfiles: String?

    static func parse(_ args: [String], allProfiles: Bool) throws -> ScheduledRunArguments {
        var parsed = ScheduledRunArguments()
        if let raw = try value(of: "--mode", in: args) {
            guard let mode = Schedule.RunMode(stored: raw) else {
                throw ValidationError("--mode '\(raw)' is not a run mode.")
            }
            parsed.modeArg = raw
            parsed.mode = mode
        }
        if let raw = try value(of: "--tiers", in: args) {
            let tiers = try CLIRun.tierTokens(raw)
            parsed.tiers = tiers.isEmpty ? nil : tiers
        }
        if let raw = try value(of: "--label", in: args) {
            guard LaunchAgentWriter.isValidLabel(raw) else {
                throw ValidationError("--label '\(raw)' is not a valid agent label.")
            }
            parsed.label = raw
        }
        if allProfiles, let raw = try value(of: "--exclude-profiles", in: args) {
            if let bad = ProfileService.invalidExclusions(raw).first {
                throw ValidationError("--exclude-profiles name '\(bad)' is not a valid profile.")
            }
            parsed.excludeProfiles = raw
        }
        return parsed
    }

    /// The value after `flag`; nil when the flag is absent, an error when it has none.
    private static func value(of flag: String, in args: [String]) throws -> String? {
        guard let idx = args.firstIndex(of: flag) else { return nil }
        guard idx + 1 < args.count, isFlagValue(args[idx + 1]) else {
            throw ValidationError("\(flag) needs a value.")
        }
        return args[idx + 1]
    }
}

@Sendable
private func scheduledRun(profile: String) async -> Int32 {
    let args = CommandLine.arguments
    let verbose = args.contains("--verbose")
    let allProfiles = args.contains("--all-profiles")
    let parsed: ScheduledRunArguments
    do {
        parsed = try ScheduledRunArguments.parse(args, allProfiles: allProfiles)
    } catch {
        CLIRun.write("error: " + LogRedactor.redact("\(error)") + "\n", to: .standardError)
        return 64
    }
    let (modeArg, mode, tiers, label, excludeArg) =
        (parsed.modeArg, parsed.mode, parsed.tiers, parsed.label, parsed.excludeProfiles)
    let schedule = Schedule(
        name: label ?? mode.rawValue, profile: profile, schedule: "manual", cadence: "custom",
        mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
        launchAgentLabel: label,
        multiTarget: allProfiles ? MultiTarget(scope: .all, sequential: true) : nil,
        tiers: tiers,
        excludedProfiles: allProfiles ? Array(ProfileService.parseExclusions(excludeArg)) : nil,
        retiredCSVAssisted: modeArg == Schedule.RunMode.retiredCSVAssistedRaw
    )
    // The external scheduler sees the exit code alone — retries are the tick's. Under the
    // tick lock like the tick's own runs; a run it turns away is queued, not failed.
    guard let outcome = await runScheduleExclusively(schedule, verbose: verbose) else {
        return TickRunner.queuedExitCode
    }
    // The run's outcome, not the value the tick's retries read (`ScheduleRunOutcome.exitCode`).
    let code = outcome.processExitCode
    // External-scheduler path only: the tick posts its own digest once per wake.
    await notifyOverdueSchedulesHeadless(
        profiles: allProfiles ? ProfileService.discoverLocal().map(\.name) : [profile],
        excluding: Set(schedule.excludedProfiles ?? []))
    return code
}

/// One schedule, start to finish: the body every scheduler shares (`--tick`,
/// `--scheduled-run` from an external cron, Run now). Records under the
/// schedule's label; a multi schedule fans out over discovered profiles minus
/// its exclusions and emits the consolidated fleet report for report modes,
/// and succeeds only when every profile did with none incomplete. The retry
/// flag leaves out sources whose failure a same-day retry would only repeat. `skipping` names
/// profiles of a multi schedule a same-day retry leaves alone (`TickScheduler.DueRun`); the
/// outcome lists each profile that ran. `continuedByTick` is true when the background item will
/// pick up what a stop leaves: only then does a stopped run hold its card.
@Sendable
func runSchedule(
    _ schedule: Schedule, verbose: Bool, skipping: Set<String> = [],
    continuing: SplitDay? = nil, only: Set<String>? = nil, triesBackupAgain: Bool = false,
    startedAt: Date = Date(), continuedByTick: Bool = false
) async -> ScheduleRunOutcome {
    let label = schedule.launchAgentLabel
    let missing = schedule.mode == .jamfCLIOnly
        ? [] : ProfileService.workspacesMissingJamfCLIProfile()
    guard schedule.isMulti else {
        if await skippedForMissingProfile(schedule.profile, missing: missing) {
            let verdict = ScheduleRunOutcome.retireVerdict([(schedule.profile, .refused)])
            return ScheduleRunOutcome(
                exitCode: 0, incomplete: false, notRetiredReason: verdict.reason,
                outcome: .skipped)
        }
        let honesty = CollectHonestyWatcher()
        let progress = ReportEngine.RunProgress(scheduleStart: startedAt)
        let start = Date()
        let code = await scheduledRunSingle(
            profile: schedule.profile, mode: schedule.mode, tiers: schedule.tiers,
            verbose: verbose, label: label, honesty: honesty,
            retiredCSVAssisted: schedule.retiredCSVAssisted, progress: progress,
            continuing: continuing?.profiles[""], triesBackupAgain: triesBackupAgain,
            continuedByTick: continuedByTick)
        let verdict = ScheduleRunOutcome.retireVerdict([(schedule.profile, progress.runEnd)])
        var outcome = ScheduleRunOutcome(
            exitCode: code, incomplete: honesty.incomplete,
            retryCouldHelp: honesty.retryCouldHelp(
                profile: schedule.profile, exitCode: code, since: start),
            stop: SplitCollect.continuableStop(
                progress.stop, mode: schedule.mode, protectOnly: progress.protectOnly),
            planned: progress.planned, left: progress.left,
            failureRetryCouldHelp: honesty.retryCouldHelp(
                profile: schedule.profile, exitCode: code, since: start, countingStop: false),
            ranToEnd: verdict.ranToEnd, notRetiredReason: verdict.reason,
            outcome: progress.outcome)
        outcome.collected = progress.collected ? [""] : []
        outcome.backupRetry = progress.backupRetryAt.map {
            BackupRetry(at: $0, profiles: [schedule.profile])
        }
        outcome.retryCard = progress.retryCard
        return outcome
    }
    let excluded = Set(schedule.excludedProfiles ?? [])
    let discovered = ProfileService.discoverLocal()
    let profiles = ProfileService.runnableWorkspaces(discovered, excluding: excluded)
    let runnable = Set(profiles.map(\.name))
    for p in discovered where !excluded.contains(p.name) && !runnable.contains(p.name) {
        let reason = ProfileService.skippedReason(p)
        fputs("[info] skipping \(ConfigSchema.displayText(p.name)): \(reason)\n", stderr)
        // The background item's stderr goes nowhere; the log keeps the reason.
        AppLogger.schedule.notice(
            "skipping \(p.name, privacy: .private): \(reason, privacy: .private)"
        )
    }
    guard !profiles.isEmpty else {
        fputs("[error] \(label ?? "all-profiles"): no workspaces found\n", stderr)
        return ScheduleRunOutcome(exitCode: 1, incomplete: false, considered: [])
    }
    if !excluded.isEmpty {
        fputs("[info] excluding: \(excluded.sorted().map(ConfigSchema.displayText).joined(separator: ", "))\n", stderr)
    }
    // A continuation runs only the profiles its split day has left, and none when those have
    // gone (removed, excluded): never the run-everything fallback of `profilesToRun`.
    let names = profiles.map(\.name)
    let only = continuing.map { Set($0.profiles.keys) } ?? only
    if let only, only.isDisjoint(with: names) {
        fputs("[info] \(label ?? "all-profiles"): no profile left to "
            + (continuing == nil ? "try again\n" : "continue\n"), stderr)
        return ScheduleRunOutcome(
            exitCode: 0, incomplete: false, considered: Set(names), outcome: .skipped)
    }
    let skip = only.map { Set(names).subtracting($0) } ?? skipping
    var ends: [(profile: String, end: ScheduleRunOutcome.RunEnd)] = []
    var collected: Set<String> = []
    var retries: [String: Date] = [:]
    let result = await TickScheduler.runProfiles(
        names: profiles.map(\.name), skipping: skip,
        leftOutNote: continuing == nil ? nil : "continuing only profiles with sources left"
    ) { name in
        if await skippedForMissingProfile(name, missing: missing) {
            ends.append((name, .refused))
            return nil
        }
        // One watcher per profile: a shared one would carry profile A's
        // stand-down into profile B's completion line.
        let honesty = CollectHonestyWatcher()
        let progress = ReportEngine.RunProgress(scheduleStart: startedAt)
        let start = Date()
        let code = await scheduledRunSingle(
            profile: name, mode: schedule.mode, tiers: schedule.tiers,
            verbose: verbose, label: label, honesty: honesty,
            retiredCSVAssisted: schedule.retiredCSVAssisted, progress: progress,
            continuing: continuing?.profiles[name], triesBackupAgain: triesBackupAgain,
            continuedByTick: continuedByTick)
        ends.append((name, progress.runEnd))
        collected.formUnion(progress.collected ? [name] : [])
        retries[name] = progress.backupRetryAt
        // Sent now, promising nothing: the try is saved once every workspace has run, hours later
        // maybe, and a run that ends before that would take the card with it.
        await progress.retryCard?(false)
        return ProfileOutcome(
            profile: name, exitCode: code, incomplete: honesty.incomplete,
            retryCouldHelp: honesty.retryCouldHelp(profile: name, exitCode: code, since: start),
            started: start, finished: Date(),
            stop: SplitCollect.continuableStop(
                progress.stop, mode: schedule.mode, protectOnly: progress.protectOnly),
            failureRetryCouldHelp: honesty.retryCouldHelp(
                profile: name, exitCode: code, since: start, countingStop: false),
            planned: progress.planned, left: progress.left, outcome: progress.outcome)
    }
    if [.jamfCLIOnly, .jamfCLIFull].contains(schedule.mode) {
        emitConsolidatedReports()
    }
    let verdict = ScheduleRunOutcome.retireVerdict(ends)
    var outcome = ScheduleRunOutcome(
        over: result.ran, ran: result.ran, considered: result.considered,
        ranToEnd: verdict.ranToEnd, notRetiredReason: verdict.reason)
    outcome.collected = collected
    // One later run for all of them, once an hour has passed for the last to fail.
    outcome.backupRetry = retries.values.max().map {
        BackupRetry(at: $0, profiles: Set(retries.keys))
    }
    return outcome
}

// MARK: - check subcommand

@Sendable
func runCheck(profile: String) -> Int32 {
    prepareCheckLines(for: profile)
    guard ProfileService.isValid(profile) else {
        checkLine("[error] Invalid profile '\(ConfigSchema.displayText(profile))'",
                  to: .standardError)
        return 1
    }
    guard let workspace = ProfileService.workspaceURL(for: profile) else {
        checkLine("[error] No workspace for profile '\(ConfigSchema.displayText(profile))'",
                  to: .standardError)
        return 1
    }
    let configURL = workspace.appendingPathComponent("config.yaml")
    guard ConfigLoader.isPresent(configURL) else {
        checkLine(missingConfigLine(profile: profile, workspace: workspace), to: .standardError)
        return 1
    }
    do {
        let config = try ConfigLoader.load(from: configURL)
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        checkLine("[ok] config.yaml decoded successfully")
        // A peer on a shared workspace can write config.yaml, so the value is shown filtered.
        checkLine("[ok] \(environment.isSchool ? "Jamf School" : "Jamf Pro") profile: "
            + (environment.mdm.map(ConfigSchema.displayText) ?? "(not set)"))
        // A data_dir the path rules refuse is reported, not swapped for the default folder.
        var isDir: ObjCBool = false
        let dataDir: URL?
        do {
            dataDir = try WorkspacePaths.dataDir(for: profile)
        } catch {
            dataDir = nil
            checkLine(LogRedactor.redact(
                "[warn] \(WorkspacePaths.dataDirRefusal(error, profile: profile))"),
                to: .standardError)
        }
        if let dataDir, !FileManager.default.fileExists(atPath: dataDir.path, isDirectory: &isDir) {
            checkLine("[warn] data_dir does not exist yet (no collect run): "
                + checkPathText(dataDir))
        } else if let dataDir, !isDir.boolValue {
            checkLine("[warn] data_dir path exists but is not a directory: "
                + checkPathText(dataDir), to: .standardError)
        } else if let dataDir {
            do {
                let snapshotCount = try FileManager.default.contentsOfDirectory(atPath: dataDir.path).count
                checkLine("[ok] cached snapshots in data_dir: \(snapshotCount)")
            } catch {
                checkLine(LogRedactor.redact(
                    "[warn] could not read data_dir: "
                        + ConfigSchema.fullDisplayText(error.englishDescription).text),
                    to: .standardError)
            }
        }

        // The checks above only prove the file parses. Everything an operator
        // actually gets wrong — baselines pointing at absent EAs, malformed alert rules, a workspace
        // on a shared folder with no coordination — lives in the Config Doctor,
        // which the GUI has surfaced since 2.3.0 while `check` did not. Same
        // report, same rules, one implementation.
        return printDoctorReport(ConfigDoctorService.run(profile: profile))
    } catch {
        checkLine(configRefusalLine(error), to: .standardError)
        return 1
    }
}

/// The `check` line for a config.yaml that did not load: the reason in English with no path,
/// as the checkpoint says it (`ConfigLoader.unreadableText`).
func configRefusalLine(_ error: Error) -> String {
    // A key a peer wrote can hold a line break, and the decoder's text quotes it.
    LogRedactor.redact(
        "[error] \(ConfigSchema.fullDisplayText(ConfigLoader.unreadableText(for: error)).text)")
}

/// The line for a workspace with no config.yaml. A profile with no folder at all is a mistyped
/// `--profile`, which "restore a copy of the file" would send after a file that never existed,
/// unless the workspaces folder itself is not there (`workspacesFolderIsMissing`): no spelling
/// finds a workspace then. No path in any line: `check` output is pasted into issues, and the
/// reason is the same one the screens and the run log give.
func missingConfigLine(profile: String, workspace: URL) -> String {
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isFolder),
          isFolder.boolValue
    else {
        let name = ConfigSchema.displayText(profile)
        if ConfigDoctorService.workspacesFolderIsMissing(workspace: workspace) {
            return "[error] The folder that holds the workspaces is not available, so there is "
                + "no workspace for profile '\(name)' to check; check that its volume is mounted"
        }
        return "[error] No workspace for profile '\(name)'; check the spelling of --profile"
    }
    return configRefusalLine(
        ConfigLoader.LoadError.fileNotFound(workspace.appendingPathComponent("config.yaml")))
}

/// A folder from config.yaml for a `check` line: control characters and line breaks removed, so
/// a path a peer wrote cannot start a line that reads as a row of its own. Whole up to the
/// limit a folder can have, since the person reads it to find the folder.
func checkPathText(_ url: URL) -> String {
    ConfigSchema.fullDisplayText(url.path).text
}

/// Prepares the mask for a `check` command's lines, and says before the first one when a
/// name may show in them.
private func prepareCheckLines(for profile: String, showingConfigValues: Bool = false) {
    CheckMasker.shared.prepare(profile: profile, showingConfigValues: showingConfigValues)
    // Unmasked: this app's own words, and a config value could blank one of them.
    if let note = CheckMasker.shared.gapNote {
        CLIRun.write(note + "\n", to: .standardOutput)
    }
}

/// One `check` line. A row's names and a `data_dir` path come from config.yaml, the EA results
/// and the data folder, which a peer on a shared workspace can write, so the line goes through
/// the writer that makes text safe for a terminal. Escaped for a pipe or a file too: `check`
/// is read by a person, and a `check | tee log` or a captured log reaches a terminal later; a
/// script reads its exit code, not its text. The line is also pasted into issues, so it is
/// masked as a shared log is (the home folder's user name, a host, an address, the other
/// workspaces' names) before it is escaped. The entry point prepares the mask for its profile;
/// the profile's own name stays readable, because it is what the person reads `check` for.
private func checkLine(
    _ text: String, names: [String] = [], to stream: FileHandle = .standardOutput
) {
    CLIRun.write(CheckMasker.shared.mask(text, names: names) + "\n", to: stream)
}

/// `jamf-reports treat-as-shared`: lists what this Mac's first pin for a workspace that looks
/// local would hold, and saves it only with `apply`. With `undo` it lists what removing that pin
/// would release, and removes it only with `apply`. Nothing in config.yaml changes.
func runTreatAsShared(
    profile: String, apply: Bool, undo: Bool = false, appSupport: URL = AppSupport.directory()
) -> Int32 {
    // Its lines name the folders and hosts the pin would hold, so the mask knows this run's hosts
    // and the other workspaces' names before the first one prints, and leaves what config.yaml
    // says readable: those values are what the list asks a person to review.
    prepareCheckLines(for: profile, showingConfigValues: true)
    let checkCommand =
        "\(JamfReportsCLI.startedName) check \(ProfileName.profileOption(profile))"
    guard ProfileService.isValid(profile), let workspace = ProfileService.workspaceURL(for: profile)
    else {
        checkLine("[error] No workspace for profile '\(ConfigSchema.displayText(profile))'",
                  to: .standardError)
        return 1
    }
    if undo {
        return runStopTreatingAsShared(
            profile: profile, workspace: workspace, apply: apply, appSupport: appSupport)
    }
    let shown: SharedConfigPin.TreatAsShared?
    do {
        shown = try SharedConfigPin.previewTreatAsShared(profile: profile, appSupport: appSupport)
    } catch {
        checkLine("[error] config.yaml cannot be read, so there is nothing to pin. "
            + "`\(checkCommand)` says why.", to: .standardError)
        return 1
    }
    guard let shown else {
        // A pin file that exists but cannot be read is not "already pinned": say so and fail.
        // Asked of the stored pin itself, not of `check`, which has no pin either while
        // config.yaml is the file that cannot be read.
        if case .unreadable = SharedConfigPin.read(profile: profile, appSupport: appSupport) {
            checkLine("[error] This Mac's pin for \(ConfigSchema.displayText(profile)) cannot be "
                + "read, so nothing was changed. `\(checkCommand)` says why.", to: .standardError)
            return 1
        }
        checkLine("[ok] This Mac already pins \(ConfigSchema.displayText(profile)); nothing to do.")
        return 0
    }
    checkLine(ConfigDoctorService.treatAsSharedLines(shown, workspace: workspace)
        .joined(separator: "\n\n"))
    guard apply else {
        checkLine("Nothing was saved. Run again with --apply to pin this workspace on this Mac: "
            + "config.yaml is not changed, nothing is confirmed, and the pin stays until "
            + "`treat-as-shared --undo`.")
        return 0
    }
    do {
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown, appSupport: appSupport)
    } catch SharedConfigPin.ConfirmError.changedSinceShown {
        checkLine("[error] What would be held changed while this ran; nothing was saved. "
            + "Run it again.", to: .standardError)
        return 1
    } catch {
        checkLine("[error] The pin was not saved: \(error.englishDescription)", to: .standardError)
        return 1
    }
    checkLine("[ok] \(ConfigSchema.displayText(profile)) is pinned on this Mac. Held values "
        + "wait for a Confirm in Config Doctor.")
    return 0
}

/// The `--undo` half of `treat-as-shared`: lists what removing this Mac's pin releases, and
/// removes it only with `apply`, and only while that list is still what would be released.
private func runStopTreatingAsShared(
    profile: String, workspace: URL, apply: Bool, appSupport: URL
) -> Int32 {
    let name = ConfigSchema.displayText(profile)
    let checkCommand =
        "\(JamfReportsCLI.startedName) check \(ProfileName.profileOption(profile))"
    let plan: SharedConfigPin.StopTreatingAsShared?
    do {
        plan = try SharedConfigPin.previewStopTreatingAsShared(
            profile: profile, appSupport: appSupport)
    } catch SharedConfigPin.ConfirmError.configUnreadable {
        checkLine("[error] config.yaml cannot be read, so what stopping would release cannot be "
            + "listed and nothing was changed. `\(checkCommand)` says why.",
            to: .standardError)
        return 1
    } catch {
        checkLine("[error] The pin for \(name) was not stopped: \(error.englishDescription)",
                  to: .standardError)
        return 1
    }
    guard let plan else {
        checkLine("[ok] This Mac holds no pin for \(name); nothing to stop.")
        return 0
    }
    checkLine(ConfigDoctorService.stopTreatingAsSharedLines(plan, workspace: workspace)
        .joined(separator: "\n\n"))
    // A one-shot --apply would release values nobody read first, so values that wait for a
    // Confirm are reviewed in Config Doctor (the row lists them whole, the dialog asks).
    if !plan.released.isEmpty {
        let keys = plan.released.map(\.key.rawValue).joined(separator: ", ")
        checkLine("\(apply ? "[error] " : "")Not stopped: \(keys) would take effect with no "
            + "Confirm. Review them in Config Doctor, Confirm each or put config.yaml back, then "
            + "run this again; --apply stops a pin only when nothing waits for a Confirm.",
            to: apply ? .standardError : .standardOutput)
        return apply ? 1 : 0
    }
    guard apply else {
        checkLine("Nothing was changed. Run again with --undo --apply to stop treating this "
            + "workspace as shared on this Mac: config.yaml is not changed.")
        return 0
    }
    do {
        try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: plan, appSupport: appSupport)
    } catch SharedConfigPin.ConfirmError.changedSinceShown {
        checkLine("[error] What would be released changed while this ran; nothing was changed. "
            + "Run it again.", to: .standardError)
        return 1
    } catch {
        checkLine("[error] The pin for \(name) was not stopped: \(error.englishDescription)",
                  to: .standardError)
        return 1
    }
    checkLine("[ok] \(name) is no longer pinned on this Mac.")
    return 0
}

/// Render a `DoctorReport` as `check` output and turn it into an exit code.
///
/// Passes are summarised as a count rather than listed: a healthy config emits
/// dozens of them and burying three warnings in that list is how a check gets
/// ignored. Only `.fail` sets a non-zero exit — a warning is something to look
/// at, not a reason to fail a scripted run.
func printDoctorReport(_ report: DoctorReport, to stream: FileHandle = .standardOutput) -> Int32 {
    let actionable = report.rows.filter { $0.severity != .pass }

    checkLine("[ok] config checks passed: \(report.passCount)", to: stream)
    for row in actionable.sorted(by: { severityRank($0.severity) < severityRank($1.severity) }) {
        let tag: String
        switch row.severity {
        case .fail: tag = "error"
        case .warn: tag = "warn"
        case .suggest: tag = "info"
        case .pass: continue
        }
        // Every row goes to stdout, failures included. Splitting a report
        // across two streams looked tidier but reordered it on a terminal:
        // stderr is unbuffered and stdout is not, so findings arrived before
        // the header and each "fix:" line detached from the finding it
        // belonged to. The exit code is the machine-readable signal; a
        // readable report is worth more than per-row stream convention.
        let title = CLIRun.rowText(row.title), detail = CLIRun.rowText(row.detail)
        checkLine("[\(tag)] \(title): \(detail)", names: row.names, to: stream)
        if let hint = row.hint {
            checkLine("        fix: \(CLIRun.rowText(hint))", names: row.names, to: stream)
        }
        // Confirming a shared-config change is the operator's look at the values, so the command
        // line has no confirm of its own.
        if row.id.hasPrefix("shared_config.") {
            checkLine("        confirm in the app: Config Doctor", to: stream)
        }
    }

    if report.failCount > 0 {
        fflush(stdout)
        fputs("[error] \(report.failCount) check(s) must be fixed before reports are reliable\n",
              stderr)
        return 1
    }
    if report.warnCount > 0 {
        checkLine("[warn] \(report.warnCount) check(s) need attention", to: stream)
    }
    return 0
}

private func severityRank(_ severity: DoctorSeverity) -> Int {
    switch severity {
    case .fail: return 0
    case .warn: return 1
    case .suggest: return 2
    case .pass: return 3
    }
}

// MARK: - school-check subcommand

@Sendable
func runSchoolCheck(profile: String) -> Int32 {
    prepareCheckLines(for: profile)
    guard ProfileService.isValid(profile) else {
        checkLine("[error] Invalid profile '\(ConfigSchema.displayText(profile))'",
                  to: .standardError)
        return 1
    }
    guard let workspace = ProfileService.workspaceURL(for: profile) else {
        checkLine("[error] No workspace for profile '\(ConfigSchema.displayText(profile))'",
                  to: .standardError)
        return 1
    }
    let configURL = workspace.appendingPathComponent("config.yaml")
    guard ConfigLoader.isPresent(configURL) else {
        checkLine(missingConfigLine(profile: profile, workspace: workspace), to: .standardError)
        return 1
    }
    do {
        let config = try ConfigLoader.load(from: configURL)
        // Without this a Jamf Pro workspace prints a [miss] line per School kind and exits 0.
        guard ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool else {
            checkLine("[error] '\(ConfigSchema.displayText(profile))' is not a Jamf School "
                + "workspace (school_cli.enabled is not set in its config.yaml); use "
                + "`\(JamfReportsCLI.startedName) check` instead", to: .standardError)
            return 1
        }
        checkLine("[ok] config.yaml decoded successfully")
        if let dataDir = try? WorkspacePaths.dataDir(for: profile) {
            schoolCheckLines(profile: profile, dataDir: dataDir).forEach { checkLine($0) }
        }
        return 0
    } catch {
        checkLine(configRefusalLine(error), to: .standardError)
        return 1
    }
}

/// The `school-check` snapshot lines for a workspace: the installed jamf-cli (a source below
/// its floor is skipped, not missing) and the Platform fields come from the machine.
func schoolCheckLines(profile: String, dataDir: URL) -> [String] {
    let missing = ProfileAuthMethod.resolve(profile: profile).map { !$0.hasTenantID }
    return schoolSnapshotLines(
        profile: profile, installedVersion: JamfCLIInstaller.installedVersionProbe(),
        platformFieldsMissing: missing ?? false
    ) { FileManager.default.fileExists(atPath: dataDir.appendingPathComponent($0).path) }
}

/// One `school-check` line per School source. A source collect skips (blueprints on a profile
/// without Platform fields, user groups on a jamf-cli before 1.38.0) reads as skipped with
/// collect's reason, not as missing.
func schoolSnapshotLines(
    profile: String, installedVersion: String?, platformFieldsMissing: Bool,
    exists: (String) -> Bool
) -> [String] {
    ReportEngine.planSchoolCollect(
        profile: profile, tiers: Set(CollectionTier.allCases), force: true,
        installedVersion: installedVersion,
        platformFieldsMissing: platformFieldsMissing) { _ in nil }
        .map { item in
            if exists(item.kind) { return "[ok] snapshot \(item.kind): present" }
            if let skip = item.skip { return "[skip] snapshot \(item.kind): \(skip.planLabel)" }
            return "[miss] snapshot \(item.kind): missing"
        }
}

// MARK: - Included CLI dispatch

/// Run the included `junco` CLI for `arguments` (subcommand + its args,
/// binary name already dropped).
///
/// Isolated in an `@available`-annotated function on purpose: ArgumentParser's
/// async `main`/`run` entry points are gated `@available(macOS 10.15, *)`, and in
/// unannotated top-level executable code overload resolution falls back to the
/// synchronous overloads — which refuse to execute an async root command (they
/// print help and exit). The explicit availability context makes the async
/// overloads win, so `AsyncParsableCommand.run()` is actually awaited.
@available(macOS 14, *)
func runIncludedCLI(_ arguments: [String]) async {
    // A host driven only by the CLI has no GUI launch to import legacy plists
    // or register the background item, so a subcommand does both. Both steps are idempotent.
    // `verify`, help, `--version` and a mistyped word are read-only: they register nothing.
    if JamfReportsCLI.registersBackgroundItem(arguments.first) {
        RenameUpgrade.finishAtLaunch()
        JamfReportsCLI.bootstrapTicker()
    }
    // `main`'s own body, with the error printed through `CLIRun.end`: ArgumentParser would print
    // an error thrown out of `run()` (a decode error quoting a config line) unredacted.
    do {
        var command = try await JamfReportsCLI.asyncParseAsRoot(arguments)
        if var asyncCommand = command as? AsyncParsableCommand {
            try await asyncCommand.run()
        } else {
            try command.run()
        }
    } catch {
        CLIRun.end(with: error)
    }
}

// MARK: - Entry point

/// The process entry point. The `JamfReports` executable's `main.swift` calls this and nothing
/// else, so every screen and service lives in this library, where Xcode can preview it.
@MainActor
package func runJamfReports() async {
    // Run through the `jamf-reports` link, re-exec the bundled executable (same pid, arguments
    // and streams) so every preference read, `--scheduled-run` and the CLI included, uses the
    // app's domain.
    if let realPath = CLIInstaller.relaunchPath(
        bundleIdentifier: Bundle.main.bundleIdentifier,
        executablePath: Bundle.main.executablePath) {
        var argv: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) } + [nil]
        execv(realPath, &argv)
        fputs("[warn] could not run \(realPath): \(String(cString: strerror(errno))); "
            + "preferences are read from the \(JamfReportsCLI.startedName) domain\n", stderr)
    }

    // Every entry resolves the workspace root and AppSupport for the running user, so root would
    // write under /var/root. After the re-exec so the re-executed process is checked too.
    if let status = JamfReportsCLI.refuseRoot(
        effectiveUID: geteuid(), arguments: CommandLine.arguments) {
        exit(status)
    }

    // Install uncaught-exception handler before any UI or CLI work. Crash logs land at
    // ~/Library/Logs/JamfReports/crash_<timestamp>.log.
    CrashReporter.install()

    let cliArgs = CommandLine.arguments
    // Above the first pin read: a workspace first seen by a scheduled run holds its webhook and
    // Protect login until a person confirms them (`SharedConfigPin.firstPin`).
    SharedConfigPin.adoptProcessFirstSightOrigin(arguments: cliArgs)
    // Every headless entry (the tick, a scheduled run, the CLI) ignores SIGPIPE: a reader that goes
    // away (the GUI quitting mid Run now, `| head`) makes a write fail with EPIPE instead of
    // killing the run with 141 mid-collect and the tick lock held. The GUI keeps the default.
    if cliArgs.count > 1, JamfReportsCLI.routesToCLI(cliArgs[1]) { signal(SIGPIPE, SIG_IGN) }
    // Anchored to position (not a whole-array `contains`) so an option VALUE that
    // happens to equal "--scheduled-run" can't divert the process — mirrors
    // LaunchAgentWriter's plist parser (`args[1] == "--scheduled-run"`) and the
    // routesToCLI check below (`cliArgs[1]`).
    if cliArgs.count > 1, cliArgs[1] == "--tick" {
        SystemProxy.installForScheduledRun()
        let code = Task.detached { await runTick(arguments: cliArgs) }
        exit(await code.value)
    } else if cliArgs.count > 1, cliArgs[1] == "--scheduled-run",
       let profile = ProfileService.profileArgument(in: cliArgs) {
        SystemProxy.installForScheduledRun()
        let code = Task.detached { await scheduledRun(profile: profile) }
        let exitCode = await code.value
        exit(exitCode)
    } else if cliArgs.count > 1, cliArgs[1] == "--scheduled-run" {
        // Falling through would open the GUI in an unattended run.
        fputs("error: --scheduled-run needs --profile <slug>\n", stderr)
        exit(64)
    } else if cliArgs.count > 1, JamfReportsCLI.routesToCLI(cliArgs[1]) {
        // Included CLI: `jamf-reports <subcommand> …` (Sources/JamfReports/CLI/). Any word
        // lands here, so ArgumentParser rejects a removed or mistyped subcommand.
        await runIncludedCLI(Array(cliArgs.dropFirst()))
    } else {
        // No arguments, or a launch argument starting with `-` (double-click) → the GUI.
        Localization.useAppLanguage()
        RenameUpgrade.finishAtLaunch()
        JamfReportsApp.main()
    }
}
