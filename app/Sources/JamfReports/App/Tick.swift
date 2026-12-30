import Foundation

/// What `runTick` touches outside its own logic. The defaults are the real files, clock, runs
/// and exit; a test swaps them so the real function runs end to end.
struct TickEnvironment: Sendable {
    var lock = TickLock(url: TickLock.defaultURL)
    var blockedURL = TickLock.defaultBlockedURL
    var stateURL = TickState.defaultURL
    var markerDir = TickRunner.runNowMarkerDir
    var scheduleStore = ScheduleStore()
    var profiles: @Sendable () -> [JamfCLIProfile] = { ProfileService.discoverLocal() }
    var policy: @Sendable () -> AutomationPolicy = { TickEnvironment.storedPolicy() }
    var clock: @Sendable () -> Date = { Date() }
    /// Seconds this Mac has been awake since it started, which sleep does not add to.
    var awakeClock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var summaryIsMissing: @Sendable (Schedule, [JamfCLIProfile], Date) -> Bool = {
        summaryMissing(for: $0, profiles: $1, now: $2)
    }
    var perform: @Sendable (TickScheduler.DueRun) async -> ScheduleRunOutcome = { run in
        // A scheduled run, its retries and continuations are never answered by the once-a-day
        // collect guard: each source's cadence limits what is refetched. A Run now keeps it.
        await ReportEngine.$isSameDayRetry.withValue(run.reason != .runNow) {
            await runSchedule(
                run.schedule, verbose: false, skipping: run.skipProfiles,
                continuing: run.continuing, only: run.onlyProfiles,
                triesBackupAgain: run.mayRetryBackup,
                continuedByTick: run.reason != .runNow)
        }
    }
    /// This Mac's own cleanup after the due runs (`perMacCleanup(now:)`), under the tick's lock.
    var perMacCleanup: @Sendable (Date) -> Void = { TickEnvironment.perMacCleanup(now: $0) }
    /// R5: a schedule `runDue` ran to the end retires its pre-2.8 plist, under the tick's lock.
    var retireLegacyPlist: @Sendable (Schedule, String?) -> Void = {
        TickEnvironment.retireLegacyPlist($0, keptBecause: $1)
    }
    /// Whether the background item is on; asked before a plist is retired.
    var itemIsRunning: @Sendable () -> Bool = {
        LoginItemsCall.run { SMAppServiceRegistrar().status }?.isRunning == true
    }
    var heartbeatEvery: Duration = TickLock.heartbeatInterval
    var heartbeatLimit: Duration = TickLock.heartbeatLimit
    var exit: @Sendable (Int32) -> Void = { Darwin.exit($0) }

    /// The workspace migration, at most once a local day, then the per-Mac legacy-residue sweep.
    /// A test process does neither unless it injects them: the default root is the real
    /// `~/Jamf-Reports` there too.
    static func perMacCleanup(now: Date) {
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil { return }
        #endif
        WorkspaceMigration.runIfNeededAtMostDaily(
            day: SummaryJSONParser.dateFormatter.string(from: now))
        LegacyResidueCleanup.sweepPerMac()
    }

    /// `LegacyResidueCleanup.retireAfterSuccess` for the schedule's label. A test process does
    /// nothing unless it injects it: the live agents folder is the real `~/Library/LaunchAgents`.
    static func retireLegacyPlist(_ schedule: Schedule, keptBecause: String?) {
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil { return }
        #endif
        guard let label = schedule.launchAgentLabel else { return }
        LegacyResidueCleanup.retireAfterSuccess(
            label: label, enabled: schedule.enabled, cadence: schedule.schedule,
            keptBecause: keptBecause, deps: .live)
    }

    /// The stored policy. A test process shares its preferences across suites, so a policy one
    /// left behind would run managed schedules another never asked for; there a tick reads the
    /// default policy unless the test injects one through `policy`.
    static func storedPolicy() -> AutomationPolicy {
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil { return AutomationPolicy() }
        #endif
        return AutomationPolicy.current()
    }
}

/// The bundled agent's entry: `Junco --tick [--now <label>]`.
/// Exit 0 unless the lock or a tick-state stamp cannot be written, 75 when another run holds
/// the lock. Each schedule's own outcome lands in its Run History record, and a lock or stamp
/// failure in a "Background item" record (`TickFailureLog`). With `--now` the code is the named
/// label's outcome code instead of 0, so `schedules run` and Run now see how the run ended.
@Sendable
func runTick(
    arguments: [String],
    environment: TickEnvironment = TickEnvironment()
) async -> Int32 {
    let now = environment.clock()
    let awakeAtStart = environment.awakeClock()
    let lock = environment.lock
    // A Run now is not the agent waking, with a label or without one (a bare `--now`).
    let isRunNow = arguments.contains("--now")
    var nowLabel: String?
    if let idx = arguments.firstIndex(of: "--now"), idx + 1 < arguments.count,
       !arguments[idx + 1].hasPrefix("--") {
        nowLabel = arguments[idx + 1]
        do {
            try TickRunner.requestRunNow(label: arguments[idx + 1], dir: environment.markerDir)
        } catch {
            fputs("[error] could not queue run-now: \(error.englishDescription)\n", stderr)
            return 1
        }
    }
    // Read before `claim` rewrites it: the pid and last heartbeat of whoever held the lock. Used
    // only once the lock is taken, and then only if it names the wake that left `busy`.
    let lastHolder = lock.lastHolder()
    let hold: TickLockHold
    switch lock.claim() {
    case .acquired(let held):
        hold = held
    case .heldElsewhere:
        // Stamp the refusal before returning: the non-catch-up window and the off gap for the
        // wake that eventually gets in are measured from here, not from that wake's own clock.
        // Only a wake: a Run now turned away is not the agent waking (as `lastWake` below).
        if !isRunNow { TickLock.noteBlocked(url: environment.blockedURL, now: now) }
        fputs("[info] tick: another run holds the lock — queued markers run on the next wake\n",
              stderr)
        return TickRunner.queuedExitCode
    case .writeFailed:
        // Not a queue: nobody holds the lock. Running without it is pointless, since
        // `TickState.save` writes beside it, and a blocked stamp would hide the overdue warning.
        // The record lands in every workspace's Run History, which can sit on shared storage:
        // it names the file, and the full path stays on stderr and in the private log.
        reportTickError("lock file not writable (\(lock.url.path))")
        let failures = TickFailureLog(
            profiles: environment.profiles(), now: now,
            stampRoot: environment.stateURL.deletingLastPathComponent())
        failures.recordInEveryWorkspaceOncePerDay(
            "lock file not writable (\(lock.url.lastPathComponent))",
            marker: "tick-lock-unwritable")
        failures.finish()
        return 1
    }
    defer { hold.release() }
    let blocked = TickLock.takeBlockedSince(url: environment.blockedURL)

    // Listed before the schedules load: Run now only queues a label whose schedule
    // already exists, so the load below sees every schedule a listed marker names.
    let runNowLabels = TickRunner.pendingRunNowLabels(dir: environment.markerDir)
    let policy = environment.policy()
    let profiles = environment.profiles()
    let base = ManagedAutomation.managedBaseProfile(profiles: profiles, policy: policy)
    let managed = ManagedAutomation.desiredSchedules(for: policy, baseProfile: base)
    // Nil when the store cannot be read: only the managed schedules run this wake.
    let stored = environment.scheduleStore.readLogged()
    let handBuilt = (stored ?? []).map { $0.toSchedule() }
        .sorted { ($0.launchAgentLabel ?? "") < ($1.launchAgentLabel ?? "") }
    let schedules = managed + handBuilt
    // A marker no schedule carries can never run: drop it now, as the old
    // read-and-delete did. The rest are cleared one by one as their runs start. With the
    // store unreadable the schedules a marker names are not in the list, so none is dropped.
    let known = Set(schedules.compactMap(\.launchAgentLabel))
    for label in runNowLabels.subtracting(known) where stored != nil {
        TickRunner.clearRunNowMarker(label: label, dir: environment.markerDir)
    }

    let read = TickState.read(url: environment.stateURL)
    var state = read.state
    // A wake that was killed left `busy`: its run lasted as far as the last heartbeat. (A wake
    // that gave the lock up emptied the file, so it is not recovered.) As at a clean end, no span
    // if the Mac slept more than `offGap` since; a lower awake reading means a restart.
    if let busy = state.busy, let lastHolder, lastHolder.pid == busy.pid,
       let awake = busy.awake, awakeAtStart >= awake,
       now.timeIntervalSince(busy.since) - (awakeAtStart - awake) <= TickScheduler.offGap {
        state.busySpan = BusySpan(
            start: busy.since.addingTimeInterval(TickLock.wakeInterval), end: lastHolder.touched)
    }
    let refusals = TickScheduler.folding(state.busySpan, into: blocked, now: now)
    let due = TickScheduler.due(
        schedules: schedules, state: state, runNowLabels: runNowLabels, now: now,
        nonCatchUpAnchor: TickScheduler.nonCatchUpAnchor(refusals: refusals, now: now),
        wasOff: TickScheduler.wasOff(lastTick: state.lastTick, refusals: refusals, now: now),
        summaryMissingToday: { environment.summaryIsMissing($0, profiles, now) })
    // After the decision, which reads the previous wake. Best-effort: without it a daily
    // schedule just waits for its fire. A wake a long run turns away stamps `.tick.blocked`,
    // so the run's own length never reads as the Mac being off.
    state.lastTick = now
    // Every wake that takes the lock spends the span and the mark, as it does the refusal stamp.
    state.busySpan = nil
    state.busy = nil
    if !isRunNow {
        state.lastWake = now
        // This wake's own runs are marked until it ends.
        if !due.isEmpty { state.busy = BusyWake(since: now, pid: getpid(), awake: awakeAtStart) }
    } else if let latest = blocked?.latest, latest <= now {
        // A wake that was turned away is consumed here, and a Run now stamps none of its own.
        state.lastWake = max(state.lastWake ?? .distantPast, latest)
    }
    let copy = read.damaged.flatMap { copyDamagedState($0, of: environment.stateURL) }
    // At the end of the wake, and only while the file still holds what was copied: saves that all
    // fail would add a copy a wake, and one that fails here can be followed by one that works.
    defer { if let copy { AtomicInstall.discardCopy(copy, of: environment.stateURL) } }
    saveLastTick(state, to: environment.stateURL)
    let failures = TickFailureLog(
        profiles: profiles, now: now, stampRoot: environment.stateURL.deletingLastPathComponent())
    defer { failures.finish() }
    if read.damaged != nil {
        let message = "tick-state.json, the record of when each schedule last ran, was damaged; "
            + "every schedule that collects runs once more"
        reportTickError(message)
        failures.recordInEveryWorkspaceOncePerDay(message, marker: "tick-state-damaged")
    }
    if stored == nil {
        let message = "schedules.json cannot be read; hand-built schedules did not run this wake"
        reportTickError(message)
        failures.recordInEveryWorkspaceOncePerDay(message, marker: "tick-store-unreadable")
    }
    func tellSplit(
        _ split: SplitDay, label: String, schedule: Schedule?, card: Bool
    ) async -> SplitClose.Result {
        await hold.keepingAlive(
            every: environment.heartbeatEvery, limit: environment.heartbeatLimit,
            onGiveUp: { exitAfterLockGiveUp(profiles: profiles, exit: environment.exit) }
        ) {
            await SplitClose(
                stampRoot: environment.stateURL.deletingLastPathComponent(), failures: failures
            ).tell(split, label: label, schedule: schedule, card: card)
        }
    }
    // A split nothing will finish is told before it goes: its schedule switched off or removed
    // (no card, the admin did that), or left past the day's length it is continued for.
    var told = false
    for (label, split) in state.splitDay.sorted(by: { $0.key < $1.key }) where split.hasLeft {
        let schedule = schedules.first { $0.launchAgentLabel == label }
        // A store that cannot be read is not a removed schedule.
        if schedule == nil, stored == nil { continue }
        let runs = schedule.map { $0.enabled && $0.mode.runsAtLoad } ?? false
        if runs, split.isOpen(on: now) { continue }
        if await tellSplit(split, label: label, schedule: schedule, card: runs) == .told {
            state.splitDay[label] = nil
            told = true
        }
    }
    if told { saveLastTick(state, to: environment.stateURL) }
    // One request for the runs, the gaps between them and the digest after them; a wake with
    // nothing due asks for none.
    if !due.isEmpty { RunActivity.begin("Scheduled run") }
    defer { if !due.isEmpty { RunActivity.end() } }
    let result = await TickLoop.runDue(
        due, state: state, runNowLabels: runNowLabels, nowLabel: nowLabel,
        clock: environment.clock,
        save: { try $0.save(url: environment.stateURL) },
        clearRunNowMarker: { TickRunner.clearRunNowMarker(label: $0, dir: environment.markerDir) },
        perform: { run in
            hold.touch()
            // A due run holds this lock, so a workspace pass inside it may rewrite files.
            return await TickLock.$bodyHold.withValue(hold) {
                await hold.keepingAlive(
                    every: environment.heartbeatEvery, limit: environment.heartbeatLimit,
                    onGiveUp: {
                        // The stalled run is this schedule's, so its record goes to the workspaces
                        // the schedule is for.
                        exitAfterLockGiveUp(
                            workspaces: { workspaces(of: run.schedule, among: { profiles }) },
                            exit: environment.exit)
                    }
                ) {
                    await environment.perform(run)
                }
            }
        },
        recordFailure: failures.record,
        holdsLock: { hold.isHeld },
        closeSplit: {
            await tellSplit($1, label: $0.launchAgentLabel ?? "", schedule: $0, card: true)
        },
        // Inside the heartbeat like the runs: two bounded launchctl calls can take a minute.
        retireLegacyPlist: { schedule, kept in
            // A Run now starts with the background item off too, when the old file may be all
            // that would run the schedule again: only the item's own wake retires it.
            guard !isRunNow else { return }
            await hold.keepingAlive(
                every: environment.heartbeatEvery, limit: environment.heartbeatLimit,
                onGiveUp: { exitAfterLockGiveUp(profiles: profiles, exit: environment.exit) }
            ) {
                // A `--tick` run by hand works with the item off too.
                guard environment.itemIsRunning() else { return }
                environment.retireLegacyPlist(schedule, kept)
            }
        },
        // It reads the workspace, which may be on a share that stalls.
        sendCard: { card, retrySaved in
            await hold.keepingAlive(
                every: environment.heartbeatEvery, limit: environment.heartbeatLimit,
                onGiveUp: { exitAfterLockGiveUp(profiles: profiles, exit: environment.exit) }
            ) {
                await card(retrySaved)
            }
        },
        // Once per wake, after all runs, so a schedule that just fired is not
        // reported overdue by the same process. Inside the heartbeat like the runs, so a slow
        // webhook send cannot let the lock read as stale.
        notifyOverdue: {
            await hold.keepingAlive(
                every: environment.heartbeatEvery, limit: environment.heartbeatLimit,
                onGiveUp: { exitAfterLockGiveUp(profiles: profiles, exit: environment.exit) }
            ) {
                await notifyOverdueSchedulesHeadless(
                    profiles: profiles.map(\.name), excluding: Set(policy.excludedWorkspaces),
                    policy: policy, tickState: TickState.load(url: environment.stateURL),
                    now: environment.clock(), runsNextWakeFrom: now)
                // A Run now (the GUI, `schedules run`) is not the background item's own wake.
                guard !isRunNow else { return }
                await ScheduledRunSignals.notifyHeartbeats(
                    profiles: profiles.map(\.name), excluding: Set(policy.excludedWorkspaces),
                    handBuiltUnreadable: stored == nil)
                // Last: a backups folder on a share that stalls must not hold the heartbeat.
                await ScheduledRunSignals.notifyStaleBackups(
                    profiles: profiles.map(\.name), excluding: Set(policy.excludedWorkspaces),
                    check: BackupFreshness.checker(for: profiles))
            }
        })
    // After the runs and the digest, so a schedule never waits on it. A run that outlasted the
    // lock gave it up: then nothing more is done on this wake. A Run now leaves it to the next
    // wake, so the GUI's streamed run does not wait on it.
    if hold.isHeld, !isRunNow {
        await hold.keepingAlive(
            every: environment.heartbeatEvery, limit: environment.heartbeatLimit,
            onGiveUp: { exitAfterLockGiveUp(profiles: profiles, exit: environment.exit) }
        ) {
            environment.perMacCleanup(now)
        }
    }
    // launchd skips a firing while this job runs, so a long wake would read as silence until the
    // next one. Not once the lock is lost: another wake may be writing the file.
    if hold.isHeld, !isRunNow {
        stampWake(
            environment.clock(), awake: environment.awakeClock() - awakeAtStart,
            in: environment.stateURL)
    }
    // A Run now of a hand-built schedule the unreadable store hides ran nothing: the Schedules
    // screen prints this code as its result, so it is not a 0.
    if let nowLabel, stored == nil, !known.contains(nowLabel), result == 0 {
        reportTickError("\(nowLabel) did not run: schedules.json cannot be read")
        return 1
    }
    return result
}

/// True when a run of `schedule` is meant to write today's summary for a workspace that has
/// none. Jamf Pro and Jamf School collects both write one; only a collect that reaches the
/// refresh or inventory tier is meant to, not the weekly scan or a run from cache.
func summaryMissing(for schedule: Schedule, profiles: [JamfCLIProfile], now: Date) -> Bool {
    guard schedule.mode.runsAtLoad,
          schedule.tiers.map({ !$0.isDisjoint(with: [.refresh, .inventory]) }) ?? true
    else { return false }
    let names = schedule.isMulti
        ? ProfileService.runnableWorkspaces(
            profiles, excluding: Set(schedule.excludedProfiles ?? [])).map(\.name)
        : [schedule.profile]
    return names.contains { !SummaryJSONParser.hasSummary(profile: $0, on: now) }
}

/// Who held the tick lock when its heartbeat gave it up; names the process in the log line and
/// the Run History record.
enum LockHolder: Sendable {
    case tick, scheduledRun, command

    var label: String {
        switch self {
        case .tick: "tick"
        case .scheduledRun: "scheduled run"
        case .command: "command"
        }
    }
}

/// The heartbeat gave the lock up after `TickLock.heartbeatLimit`, so a call that never
/// answered is still running with no lock. The next wake would start a second run beside it, so
/// the process ends, which ends the call; the run's own record is left without a footer and
/// reads as interrupted, and this adds the reason to the Run History of `workspaces` (the ones
/// the run was for). `workspaces` runs after the children are stopped: discovering profiles can
/// launch `config list`, and the stalled call must not keep running while it does.
func exitAfterLockGiveUp(
    caller: LockHolder = .tick,
    workspaces: () -> [String],
    exit: @Sendable (Int32) -> Void
) {
    let hours = TickLock.heartbeatLimit.components.seconds / 3600
    let message = "a run passed the tick lock's \(hours)-hour limit and was stopped so it "
        + "cannot run beside the next wake"
    reportTickError(message, caller: caller)
    // Ending this process does not end the jamf-cli call it started, so stop that first. It also
    // latches the exit path, so a probe the lookup below launches is stopped at its own site.
    CLIBridge.terminateRunningChildren()
    let failures = TickFailureLog(profiles: [])
    failures.record(message, in: workspaces(), as: caller)
    failures.finish()
    // A launch that slipped in during the writes above is stopped by its own site; this catches
    // any that were already running.
    CLIBridge.terminateRunningChildren()
    exit(1)
}

/// The tick's give-up: its record goes to every runnable workspace, since any of them may be the
/// one an operator opens.
func exitAfterLockGiveUp(profiles: [JamfCLIProfile], exit: @Sendable (Int32) -> Void) {
    exitAfterLockGiveUp(
        workspaces: { ProfileService.runnableWorkspaces(profiles, excluding: []).map(\.name) },
        exit: exit)
}

/// The give-up for a process that holds the tick lock through `holdingForRun` (`--scheduled-run`,
/// the included CLI): the tick's own, so a stalled jamf-cli call there cannot run beside the
/// next wake either.
func lockGiveUp(
    _ caller: LockHolder,
    workspaces: @escaping @Sendable () -> [String],
    exit: @escaping @Sendable (Int32) -> Void = { Darwin.exit($0) }
) -> @Sendable () -> Void {
    { exitAfterLockGiveUp(caller: caller, workspaces: workspaces, exit: exit) }
}

/// The workspaces a scheduled run is for: its profile, or for a multi-profile schedule the
/// runnable ones it fans out over. For a multi schedule `among` defaults to discovery, which in a
/// give-up runs after the exit path is latched, so it is folder-based at that point.
func workspaces(
    of schedule: Schedule,
    among profiles: () -> [JamfCLIProfile] = { ProfileService.discoverLocal() }
) -> [String] {
    guard schedule.isMulti else { return [schedule.profile] }
    return ProfileService.runnableWorkspaces(
        profiles(), excluding: Set(schedule.excludedProfiles ?? [])
    ).map(\.name)
}

/// Best effort: the wake goes on without a copy, since the schedules must run either way.
private func copyDamagedState(_ bytes: Data, of url: URL) -> URL? {
    do { return try AtomicInstall.copyAside(bytes, of: url) } catch {
        AppLogger.schedule.error(
            "tick: no copy of the damaged state: \(error.englishDescription, privacy: .private)")
        return nil
    }
}

/// Stamps `lastWake`, on what the file holds now: the runs have saved over the state this wake
/// started from. A file that cannot be read is left alone. A wake whose runs outlasted the next
/// wake's time leaves their span, unless the Mac slept through more of it than a gap that reads
/// as off (`awake` is the seconds it was awake); a shorter one leaves none.
private func stampWake(_ date: Date, awake: TimeInterval, in url: URL) {
    guard var state = TickerWakeCheck.readState(at: url) else { return }
    state.lastWake = date
    if let busy = state.busy {
        let lasted = date.timeIntervalSince(busy.since)
        if lasted >= TickLock.wakeInterval, lasted - awake <= TickScheduler.offGap {
            state.busySpan = BusySpan(
                start: busy.since.addingTimeInterval(TickLock.wakeInterval), end: date)
        }
        state.busy = nil
    }
    saveLastTick(state, to: url)
}

private func saveLastTick(_ state: TickState, to url: URL) {
    do { try state.save(url: url) } catch {
        logStateWriteFailure(error)
        AppLogger.schedule.warning(
            "tick: wake time not recorded: \(error.englishDescription, privacy: .private)")
    }
}

/// `runSchedule` for a process that is not the tick: `--scheduled-run` from an external
/// scheduler. It holds the tick lock as the tick does, so it cannot overlap a GUI collect or
/// report, a tick or a CLI command. Nil, with one line on stderr and nothing run, when another
/// live process holds the lock; the caller exits `TickRunner.queuedExitCode`, as a tick does.
@Sendable
func runScheduleExclusively(
    _ schedule: Schedule,
    verbose: Bool,
    lock: TickLock = TickLock(url: TickLock.defaultURL),
    limit: Duration = TickLock.heartbeatLimit,
    onGiveUp: (@Sendable () -> Void)? = nil
) async -> ScheduleRunOutcome? {
    let giveUp = onGiveUp ?? lockGiveUp(.scheduledRun, workspaces: { workspaces(of: schedule) })
    let outcome = await lock.holdingForRun(
        limit: limit, onGiveUp: giveUp, activity: "Scheduled run"
    ) {
        // A scheduled run like the tick's fire: the once-a-day collect guard does not answer it.
        await ReportEngine.$isSameDayRetry.withValue(true) {
            await runSchedule(schedule, verbose: verbose)
        }
    }
    if outcome == nil {
        fputs("[info] scheduled-run: \(TickLock.busyMessage)\n", stderr)
    }
    return outcome
}

/// The per-schedule half of a tick. Its effects are passed in so the stamp and
/// marker ordering can be tested without the lock, the state file or a real run.
enum TickLoop {
    /// Runs `due` in order, then the overdue digest. Returns 1 when any tick-state
    /// stamp could not be written, else `nowLabel`'s outcome code when it ran (a `--tick
    /// --now`), else 0. Other schedules on the same wake report only through their records.
    ///
    /// A start that cannot be stamped skips only that schedule: a run the state
    /// file cannot remember would repeat on every wake. The in-memory state goes
    /// back to what it was, so a later save cannot record a start that never
    /// happened, and a run-now marker stays for the next wake. A success that
    /// cannot be stamped is logged and the loop carries on: the run happened, a
    /// later save in this tick still records it, and at worst a same-day retry
    /// repeats it. Neither failure stops the schedules after it or the digest, and
    /// both go to `recordFailure` with their schedule for Run History.
    ///
    /// A Run now writes nothing to the state, but its start is still saved first so a marker is
    /// never cleared on a state file that cannot be written. A marker is cleared whichever
    /// reason its label runs under. `clock` is the start time each run is stamped with.
    static func runDue(
        _ due: [TickScheduler.DueRun],
        state initial: TickState,
        runNowLabels: Set<String>,
        nowLabel: String? = nil,
        clock: () -> Date = Date.init,
        save: (TickState) throws -> Void,
        clearRunNowMarker: (String) -> Void,
        perform: (TickScheduler.DueRun) async -> ScheduleRunOutcome,
        recordFailure: (Schedule, String) -> Void,
        holdsLock: () -> Bool = { true },
        closeSplit: (Schedule, SplitDay) async -> SplitClose.Result = { _, _ in .told },
        retireLegacyPlist: (Schedule, String?) async -> Void = { _, _ in },
        sendCard: (RetryCard, _ retrySaved: Bool) async -> Void = { await $0($1) },
        notifyOverdue: () async -> Void
    ) async -> Int32 {
        var state = initial
        var failed = false
        var labelCode: Int32?
        for run in due {
            guard holdsLock() else {
                // A run that outlasted the lock's time limit gave it up: the rest wait, still
                // due, for the next wake rather than start beside whatever took it.
                fputs("[warn] tick: the lock was given up mid-wake — remaining schedules wait\n",
                      stderr)
                break
            }
            guard let label = run.schedule.launchAgentLabel else { continue }
            // Stamped BEFORE the run so a crash mid-collect still counts as an
            // attempt and cannot re-run on every wake.
            let before = state
            // A fire or catch-up replaces the split it finds, so what it left is told first. With
            // no stamp to write nothing can be said, so the run waits and the split is kept.
            if run.reason == .fire || run.reason == .catchUp, let split = state.splitDay[label],
               split.hasLeft, await closeSplit(run.schedule, split) == .unstamped {
                failed = true
                let message = "skipped \(label): what an earlier collect left could not be recorded"
                reportTickError(message)
                recordFailure(run.schedule, message)
                continue
            }
            let startedAt = clock()
            state.noteStarted(label, at: startedAt, reason: run.reason, paid: run.paid)
            do {
                try save(state)
            } catch {
                state = before
                failed = true
                let text = stateWriteFailure(
                    "skipped \(label): its start could not be recorded", error)
                reportTickError(text.log)
                recordFailure(run.schedule, text.record)
                continue
            }
            // The start is on disk, so the request is honoured. Cleared before the
            // run, never after: see `TickRunner.clearRunNowMarker`.
            if runNowLabels.contains(label) { clearRunNowMarker(label) }
            let ran = await perform(run)
            // A Run now pays no day and ends no retries, but a backup it made leaves nothing for
            // the planned retry to do.
            let scheduled = run.reason != .runNow
            var retrySaved = ran.backupRetry != nil
            if !scheduled, ran.outcome == .ok, state.backupRetry[label] != nil {
                state.backupRetry[label] = nil
                do { try save(state) } catch {
                    AppLogger.schedule.warning("""
                        tick: \(label, privacy: .private) planned retry not dropped: \
                        \(error.englishDescription, privacy: .private)
                        """)
                }
            }
            let outcomesChanged = state.noteProfileOutcomes(
                label, ran.profiles, considered: ran.considered, reason: run.reason)
            // A retry of some profiles still answers for all of them, one that ran none included.
            // Only a multi-profile run answers for stored outcomes; any other result stands alone.
            let merged = scheduled && ran.considered != nil
                ? state.profileOutcomes[label] ?? [] : []
            let outcome = merged.isEmpty
                ? ran : ScheduleRunOutcome(over: merged, ran: ran.profiles)
            let had = state.splitDay[label]
            let splitChanged = state.noteSplitDay(
                label, outcome: ran, failed: outcome.failureRetryCouldHelp, reason: run.reason,
                startedAt: startedAt, finishedAt: clock(),
                workspace: run.schedule.isMulti ? nil : run.schedule.profile)
            // A part dropped by a run that neither collected nor told it (stood down, refused, its
            // workspace gone from the schedule) is told now.
            if scheduled, var dropped = had {
                let kept = state.splitDay[label]?.profiles ?? [:]
                let own = ran.considered == nil ? ["": ran.outcome] : Dictionary(
                    ran.profiles.map { ($0.profile, $0.resolvedOutcome) }) { $1 }
                dropped.profiles = dropped.profiles.filter {
                    kept[$0.key] == nil && !ran.collected.contains($0.key)
                        && (own[$0.key] ?? .skipped) == .skipped
                }
                // Nothing was said: keep the parts so a later run of them tells it.
                if dropped.hasLeft, await closeSplit(run.schedule, dropped) == .unstamped {
                    var restored = state.splitDay[label] ?? dropped
                    restored.profiles.merge(dropped.profiles) { current, _ in current }
                    state.splitDay[label] = restored
                }
            }
            // A budget stop with no failure is continued, not retried: no retry is counted.
            let continuing = state.splitDay[label].map {
                $0.isOpen(on: startedAt) && !$0.failed } ?? false
            if scheduled, continuing {
                if splitChanged || outcomesChanged {
                    do { try save(state) } catch {
                        failed = true
                        let text = stateWriteFailure(
                            "\(label) stopped early, but what is left could not be recorded", error)
                        reportTickError(text.log)
                        recordFailure(run.schedule, text.record)
                    }
                }
            } else if scheduled, outcome.endsRetries {
                state.noteSucceeded(label, startedAt: startedAt)
                do {
                    try save(state)
                } catch {
                    failed = true
                    let text = stateWriteFailure(
                        "\(label) succeeded, but the success could not be recorded", error)
                    reportTickError(text.log)
                    recordFailure(run.schedule, text.record)
                }
            } else if scheduled {
                state.backupRetry[label] = ran.backupRetry
                let verdictChanged = state.noteRetry(label, couldHelp: outcome.retryCouldHelp)
                    || ran.backupRetry != nil
                // Best-effort: unrecorded, the hourly retries run as if a retry could help and
                // a retry runs every profile.
                if verdictChanged || outcomesChanged || splitChanged {
                    do { try save(state) } catch {
                        logStateWriteFailure(error)
                        AppLogger.schedule.warning("""
                            tick: \(label, privacy: .private) retry verdict not recorded: \
                            \(error.englishDescription, privacy: .private)
                            """)
                        retrySaved = false
                        // Run History says that it will not run, so a later save must not keep it.
                        state.backupRetry[label] = nil
                        if ran.backupRetry != nil {
                            failed = true
                            let text = stateWriteFailure(
                                "\(label): the second try of its backup today could not be "
                                    + "recorded, so it will not run", error)
                            reportTickError(text.log)
                            recordFailure(run.schedule, text.record)
                        }
                    }
                }
            }
            if let card = ran.retryCard {
                await sendCard(card, retrySaved && state.backupRetry[label] != nil)
            }
            // R5: the tick ran this schedule to the end, so a pre-2.8 plist launchd still fires
            // for the label is a second copy. Not after a stop (the day goes on), a refusal or a
            // run that outlasted the lock.
            let stopped = ran.stop != nil || ran.profiles.contains { $0.stop != nil }
                || state.splitDay[label]?.isOpen(on: startedAt) == true
            // A run that did not do its work keeps the plist, and its reason is logged.
            if outcome.succeeded, !stopped, holdsLock() {
                await retireLegacyPlist(
                    run.schedule,
                    ran.ranToEnd ? nil : ran.notRetiredReason ?? "the run did not finish")
            }
            print(tickResultLine(
                label: label, reason: run.reason, outcome: outcome,
                retries: state.retryCount[label] ?? 0))
            if label == nowLabel { labelCode = outcome.processExitCode }
        }
        await notifyOverdue()
        // A stamp that could not be saved wins: the tick's own state is wrong.
        return failed ? 1 : labelCode ?? 0
    }
}

/// `[info] tick: <label>[ retry N] exit <code>[ (incomplete|failed|skipped)]` — the
/// line the GUI's Run now streams back, so it names the attempt and the verdict. The code is the
/// outcome's process code (7 for partial), not the value the retries read.
func tickResultLine(
    label: String, reason: TickScheduler.Reason, outcome: ScheduleRunOutcome, retries: Int
) -> String {
    let attempt = reason == .retry ? " retry \(retries)"
        : reason == .continuation ? " continuation" : ""
    let verdict: String
    switch outcome.outcome {
    case .ok: verdict = ""
    case .partial: verdict = " (incomplete)"
    case .failed: verdict = " (failed)"
    case .skipped: verdict = " (skipped)"
    }
    return "[info] tick: \(label)\(attempt) exit \(outcome.processExitCode)\(verdict)"
}

/// Tells a split collect nothing will finish, before it is cleared: a Run History line in each
/// workspace with sources left and, with `card`, a partial card where a webhook can take one.
/// Both are stamped once per split under `stampRoot`, so neither a start save that keeps failing
/// nor a killed wake repeats them.
struct SplitClose {
    /// Where the stamps are kept: beside the tick state.
    let stampRoot: URL
    let failures: TickFailureLog

    enum Result: Equatable {
        case told
        /// The line or the card did not go: the split is kept and the next wake tries again.
        case cardUnsent
        /// No stamp can be written, so nothing was said; it would otherwise repeat every wake.
        case unstamped
    }

    func tell(
        _ split: SplitDay, label: String, schedule: Schedule?, card: Bool
    ) async -> Result {
        let started = split.opened ?? split.day
        let key = ISO8601Time.string(started)
        let day = SummaryJSONParser.dateFormatter.string(from: started)
        var result = Result.told
        for (profile, progress) in split.profiles.sorted(by: { $0.key < $1.key })
        where !progress.left.isEmpty {
            guard let name = profile.isEmpty ? schedule?.profile ?? split.workspace : profile else {
                reportTickError("\(label): sources left by a stopped collect name no workspace")
                continue
            }
            let folder = stampRoot.appendingPathComponent("split-cards", isDirectory: true)
                .appendingPathComponent(
                    ProfileName.labelComponent("\(label).\(name)"), isDirectory: true)
            // The claim: nothing is said unless its stamps can be written.
            do {
                try AutomationStateFile.write(
                    Data(key.utf8),
                    to: AutomationStateFile.url(named: ".split-claim-last", in: folder))
            } catch {
                AppLogger.schedule.warning("""
                    tick: \(label, privacy: .private) split not told: \
                    \(error.englishDescription, privacy: .private)
                    """)
                return .unstamped
            }
            let line = DayMarker(name: "split-line")
            if !line.isStamped(key, in: folder) {
                if failures.notePartial(
                    "\(schedule?.name ?? label): sources not collected: \(progress.left.count). "
                        + "The collect started \(day) stopped early and nothing will continue it",
                    in: name) {
                    line.stamp(day: key, in: folder)
                } else {
                    result = .cardUnsent
                }
            }
            guard card, let schedule else { continue }
            if await !Self.send(
                name, mode: schedule.mode, left: progress.left.count, key: key, folder: folder) {
                result = .cardUnsent
            }
        }
        return result
    }

    /// True when the card has gone, now or earlier, or there is no webhook to take it.
    private static func send(
        _ workspace: String, mode: Schedule.RunMode, left: Int, key: String, folder: URL
    ) async -> Bool {
        let configured = ProfileService.workspaceURL(for: workspace).flatMap {
            NotifyConfigLoader.effective(at: $0.appendingPathComponent("config.yaml"))
        }
        guard let notify = SharedConfigPin.effectiveNotify(configured, profile: workspace),
              notify.isUsable else { return true }
        let facts = successFacts(
            detail: notify.resolvedDetail, profile: workspace, mode: mode, artifact: nil,
            sheetFailures: 0, partial: true, sourcesNotCollected: left)
        let marker = DayMarker(name: "split-card")
        let outcome = await marker.sendOnce(day: key, in: [folder]) {
            await WebhookNotifier.send(
                config: notify, title: "Scheduled collect stopped early — \(workspace)",
                facts: facts, tone: .warning,
                organization: WebhookNotifier.organization(profile: workspace))
        }
        return outcome == .sent || marker.isStamped(key, in: folder)
    }
}

/// Run History for tick-level failures: one record per workspace per wake, under the
/// background item's own label, in every workspace the affected schedule runs for.
final class TickFailureLog {
    /// Workspaces whose record holds a failure; the others' holds only what was left partial.
    private var failedIn: Set<String> = []

    /// Tick records a workspace keeps. A tick-state file that stays unwritable adds one
    /// every wake; without a cap they would push schedule runs out of the recorder's window.
    static let keptRecords = 5

    private let profiles: [JamfCLIProfile]
    private let now: Date
    private let stampRoot: URL
    private var recorders: [String: ScheduledRunRecorder] = [:]

    /// `profiles` are this wake's discovered profiles, which a multi schedule fans out over;
    /// `now` is the wake's clock, which names each record; `stampRoot` is this Mac's folder for
    /// the day stamps of `recordInEveryWorkspaceOncePerDay`.
    init(
        profiles: [JamfCLIProfile], now: Date = Date(),
        stampRoot: URL = AppSupport.directory()
    ) {
        self.profiles = profiles
        self.now = now
        self.stampRoot = stampRoot
    }

    func record(_ schedule: Schedule, _ message: String) {
        let names = schedule.isMulti
            ? ProfileService.runnableWorkspaces(
                profiles, excluding: Set(schedule.excludedProfiles ?? [])).map(\.name)
            : [schedule.profile]
        for name in names {
            failedIn.insert(name)
            recorder(for: name)?.record("[error] tick: \(message)")
        }
    }

    /// Something a schedule did not do, told once: a Partial record unless a failure joins it.
    func notePartial(_ message: String, in name: String) -> Bool {
        recorder(for: name)?.recordWritten("[partial] tick: \(message)") ?? false
    }

    /// A condition that holds on every wake until someone fixes it (a lock or a store that stays
    /// unusable): at most one record per workspace per local day, kept in the day stamp `marker`
    /// names. The wakes after the first only log, which the caller has already done, so a file
    /// that stays bad overnight does not fill the five tick records Run History keeps. The
    /// failure belongs to no schedule, so the record goes to every runnable workspace, since any
    /// of them may be the one an operator opens. A record that could not be written leaves no
    /// stamp, so the next wake tries again. The stamps are this Mac's, under `stampRoot`: the
    /// failures are of this Mac's own files, and a stamp in a shared workspace would silence
    /// every other Mac's record of its own.
    func recordInEveryWorkspaceOncePerDay(_ message: String, marker name: String) {
        let day = SummaryJSONParser.dateFormatter.string(from: now)
        let marker = DayMarker(name: name)
        for workspace in ProfileService.runnableWorkspaces(profiles, excluding: []).map(\.name) {
            let stamps = stampRoot.appendingPathComponent("tick-failure-days", isDirectory: true)
                .appendingPathComponent(ProfileName.labelComponent(workspace), isDirectory: true)
            guard !marker.isStamped(day, in: stamps),
                  let recorder = recorder(for: workspace),
                  recorder.recordWritten("[error] tick: \(message)") else { continue }
            failedIn.insert(workspace)
            marker.stamp(day: day, in: stamps)
        }
    }

    /// A failure of the process `caller` names, recorded in the workspaces it was for.
    func record(_ message: String, in names: [String], as caller: LockHolder = .tick) {
        for name in names {
            failedIn.insert(name)
            recorder(for: name)?.record("[error] \(caller.label): \(message)")
        }
    }

    /// Ends each record: failed, or partial where nothing in it failed.
    func finish() {
        for (name, recorder) in recorders {
            if failedIn.contains(name) {
                recorder.finish(outcome: .failed, exitCode: 1)
            } else {
                recorder.finish(outcome: .partial)
            }
        }
        recorders = [:]
        failedIn = []
    }

    private func recorder(for profile: String) -> ScheduledRunRecorder? {
        if let open = recorders[profile] { return open }
        guard let workspace = ProfileService.workspaceURL(for: profile),
              let recorder = ScheduledRunRecorder(
                  workspace: workspace, label: AutomationHealth.tickerLabel, now: now)
        else { return nil }
        // After the record is open, sparing it: a workspace the recorder refused loses no log.
        if let logs = try? WorkspacePaths.runHistoryDir(for: profile) {
            ScheduledRunRecorder.pruneRunLogs(
                in: logs, keep: Self.keptRecords - 1, label: AutomationHealth.tickerLabel,
                sparing: recorder.logURL)
        }
        recorders[profile] = recorder
        return recorder
    }
}

/// The unified log holds a failed write's description as private, which reads as hidden unless
/// private logging is on, and the bundled agent's stderr goes nowhere: every failed tick-state.json
/// write also logs the error's domain and code unredacted. The buffer is this process's own, as
/// for every line `AppLogger.event` keeps: the background item's never reaches the app's log
/// viewer, which is another process, so for that one the unified log is the record.
private func logStateWriteFailure(_ error: Error) {
    let ns = error as NSError
    let line = "tick-state.json could not be written (\(ns.domain) \(ns.code))"
    AppLogger.schedule.error("\(line, privacy: .public)")
    LogBuffer.shared.append(
        LogEntry(date: Date(), category: "schedule", level: .error, message: line))
}

/// The text for a tick-state write that failed, and the log line for it. Run History sits in the
/// workspace, which other Macs can read, and Foundation's description of a failed write can name
/// a folder of this Mac's, so the record gets the error's domain and code; stderr gets the
/// description.
private func stateWriteFailure(
    _ lead: String, _ error: Error
) -> (log: String, record: String) {
    logStateWriteFailure(error)
    let ns = error as NSError
    let what = "\(lead) — could not write tick-state.json"
    return ("\(what): \(error.englishDescription)", "\(what) (\(ns.domain) \(ns.code))")
}

/// stderr reaches only a Run now caller that streams the tick's output; the bundled
/// agent's stderr goes nowhere, so OSLog and `TickFailureLog` are the lasting record.
private func reportTickError(_ message: String, caller: LockHolder = .tick) {
    fputs("[error] \(caller.label): \(message)\n", stderr)
    AppLogger.schedule.error("\(caller.label, privacy: .private): \(message, privacy: .private)")
}
