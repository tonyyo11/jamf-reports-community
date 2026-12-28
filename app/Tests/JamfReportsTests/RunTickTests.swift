import Synchronization
import XCTest
@testable import JamfReports

/// The real `runTick` end to end: its lock, schedule store, state file, clock, run and exit are
/// the `TickEnvironment`'s stand-ins, so the wiring a copy of its body could not vouch for runs.
final class RunTickTests: XCTestCase {

    private var root: URL!
    private let label = "\(LaunchAgentWriter.labelPrefix).alpha.daily"
    /// Tuesday 2026-09-08 10:00, after the schedule's 06:00 fire.
    private let now: Date = {
        var c = DateComponents()
        c.year = 2026; c.month = 9; c.day = 8; c.hour = 10
        return Calendar.current.date(from: c)!
    }()

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-RunTick-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent("alpha"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent("beta"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            TimedProcessBox.reopen()   // the give-up test latches the exit path
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func environment(
        clock: @escaping @Sendable () -> Date? = { nil },
        heartbeatLimit: Duration = .seconds(60),
        perform: @escaping @Sendable (TickScheduler.DueRun) async -> ScheduleRunOutcome,
        exit: @escaping @Sendable (Int32) -> Void = { _ in }
    ) throws -> TickEnvironment {
        let schedule = Schedule(
            name: "daily", profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, launchAgentLabel: label)
        let store = ScheduleStore(url: root.appendingPathComponent("schedules.json"))
        try store.save([try XCTUnwrap(ScheduleRecord(schedule: schedule))])
        let alpha = JamfCLIProfile(name: "alpha", url: "", schedules: 0, status: .ok)
        let beta = JamfCLIProfile(name: "beta", url: "", schedules: 0, status: .ok)
        var made = TickEnvironment(
            lock: TickLock(url: root.appendingPathComponent(".tick.lock")),
            blockedURL: root.appendingPathComponent(".tick.blocked"),
            stateURL: root.appendingPathComponent("tick-state.json"),
            markerDir: root.appendingPathComponent("run-now"), scheduleStore: store,
            profiles: { [alpha, beta] }, policy: { AutomationPolicy() },
            clock: { [now] in clock() ?? now },
            summaryIsMissing: { _, _, _ in false }, perform: perform,
            heartbeatEvery: .milliseconds(10), heartbeatLimit: heartbeatLimit, exit: exit)
        made.itemIsRunning = { true }
        return made
    }

    func testADueScheduleRunsAndItsStartIsStamped() async throws {
        let ran = Counter()
        let env = try environment(perform: { run in
            ran.add(run.schedule.launchAgentLabel ?? "")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })

        let exit = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(exit, 0)
        XCTAssertEqual(ran.values, [label])
        let state = TickState.load(url: env.stateURL)
        XCTAssertEqual(state.lastStarted[label], now)
        XCTAssertEqual(state.lastSucceeded[label], now)
        XCTAssertEqual(state.lastTick, now)
    }

    /// A due run holds the Mac awake while it runs, and a wake with nothing due asks for nothing.
    func testADueRunHoldsTheMacAwakeAndAnIdleWakeAsksForNothing() async throws {
        let log = recordRunActivity()
        let during = RunActivityLog()
        let ran = Counter()
        let env = try environment(perform: { _ in
            ran.add("run")
            during.add(contentsOf: log.values)
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })

        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(during.values, ["begin: Scheduled run in progress"])
        XCTAssertEqual(log.values, ["begin: Scheduled run in progress", "end"])

        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(ran.values, ["run"], "the second wake had nothing due")
        XCTAssertEqual(log.values.count, 2, "and asked for nothing")
    }

    /// A run hands back the card that says how it went: the background item is what posts it.
    func testARunsCardIsPostedByTheWake() async throws {
        let posted = Counter()
        let env = try environment(perform: { _ in
            var outcome = ScheduleRunOutcome(exitCode: 0, incomplete: false)
            outcome.retryCard = { _ in posted.add("card") }
            return outcome
        })

        _ = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(posted.values, ["card"])
    }

    /// The background item's own wake looks for backups that stopped arriving; a Run now does not.
    func testAWakeSendsTheMissingBackupCardAndARunNowDoesNot() async throws {
        try await assertOnlyAWakeSendsTheCard(scheduledForAll: false)
    }

    /// A schedule for every workspace names none: the wake has to say which ones there are.
    func testAWakeSendsTheCardForAScheduleOfEveryWorkspace() async throws {
        try await assertOnlyAWakeSendsTheCard(scheduledForAll: true)
    }

    private func assertOnlyAWakeSendsTheCard(scheduledForAll all: Bool) async throws {
        WebhookCapture.start()
        addTeardownBlock { WebhookCapture.stop() }
        try """
            notify:
              enabled: true
              provider: teams
              url: "\(WebhookCapture.webhookURL)"
            """.write(
                to: try XCTUnwrap(ProfileService.workspaceURL(for: "alpha"))
                    .appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try scheduleABackupThatKeepsNothing(for: "alpha", all: all)
        let env = try environment(perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        let cards = { WebhookCapture.posted.filter { $0.contains("No recent backup") } }

        _ = await runTick(arguments: ["--tick", "--now", label], environment: env)
        XCTAssertEqual(cards().count, 0)
        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(cards().count, 1, "\(WebhookCapture.posted)")
    }

    /// `lastWake` is the agent's own evidence: a plain wake stamps it, a Run now does not.
    func testOnlyAWakeWithoutNowStampsLastWake() async throws {
        let env = try environment(perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })

        _ = await runTick(arguments: ["--tick", "--now", label], environment: env)
        let afterRunNow = TickState.load(url: env.stateURL)
        XCTAssertEqual(afterRunNow.lastTick, now)
        XCTAssertNil(afterRunNow.lastWake)

        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(TickState.load(url: env.stateURL).lastWake, now)
    }

    /// launchd skips a firing while this job runs, so a long wake stamps again as it ends.
    func testTheItemsOwnRunStampsTheWakeAgainWhenItEnds() async throws {
        let time = Time(now)
        let env = try environment(clock: { time.value }, perform: { _ in
            time.value = time.value.addingTimeInterval(1_200)
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })

        _ = await runTick(arguments: ["--tick"], environment: env)

        let state = TickState.load(url: env.stateURL)
        XCTAssertEqual(state.lastWake, now.addingTimeInterval(1_200))
        XCTAssertEqual(state.lastTick, now, "the start, which the off period is read from")
    }

    /// The next run to take the lock consumes the refusal, and a Run now stamps no wake of its
    /// own: without this, the wake a long app collect turned away would be lost.
    func testARunNowKeepsTheWakeThatWasTurnedAway() async throws {
        let env = try environment(perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        TickLock.noteBlocked(url: env.blockedURL, now: now.addingTimeInterval(-120))

        _ = await runTick(arguments: ["--tick", "--now", label], environment: env)

        XCTAssertEqual(
            TickState.load(url: env.stateURL).lastWake, now.addingTimeInterval(-120))
    }

    /// A `--now` with no label is still a Run now, not the agent waking.
    func testABareNowStampsNoWake() async throws {
        let env = try environment(perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })

        _ = await runTick(arguments: ["--tick", "--now"], environment: env)

        let state = TickState.load(url: env.stateURL)
        XCTAssertEqual(state.lastTick, now)
        XCTAssertNil(state.lastWake)
    }

    func testTickerLineWarnsOnlyWhenNoWakeFollowsAnOldStore() {
        func line(wake: TimeInterval?, tick: TimeInterval?, store: TimeInterval?) -> String {
            var state = TickState()
            state.lastWake = wake.map { now.addingTimeInterval(-$0) }
            state.lastTick = tick.map { now.addingTimeInterval(-$0) }
            return TickerWakeCheck.line(
                status: .enabled, state: state,
                storeModified: store.map { now.addingTimeInterval(-$0) }, now: now)
        }
        let old = 3_600.0
        // Upgrade: no lastWake, but wakes keep lastTick fresh.
        XCTAssertFalse(line(wake: nil, tick: 120, store: old).contains("[warn]"))
        // A new store has had no chance to wake.
        XCTAssertEqual(
            line(wake: nil, tick: nil, store: 60), "ticker: enabled, no wake recorded yet")
        // Old store, nothing recorded or both stale: warn.
        XCTAssertTrue(line(wake: nil, tick: nil, store: old).hasPrefix("[warn] ticker: enabled"))
        XCTAssertTrue(line(wake: old, tick: old, store: old).contains("last wake"))
        XCTAssertTrue(line(wake: old, tick: old, store: old).hasPrefix("[warn]"))
        // A fresh wake never warns.
        XCTAssertTrue(
            line(wake: 100, tick: nil, store: old).hasPrefix("ticker: enabled, last wake"))
        // Managed only (no store): neither recorded is no warn; both stale warns.
        XCTAssertFalse(line(wake: nil, tick: nil, store: nil).contains("[warn]"))
        XCTAssertTrue(line(wake: old, tick: old, store: nil).hasPrefix("[warn]"))
        // A Run now stamps `lastTick` and no wake: it does not vouch for an agent whose last
        // wake is old.
        XCTAssertTrue(line(wake: old, tick: 120, store: old).hasPrefix("[warn]"))
        XCTAssertTrue(line(wake: old, tick: 120, store: nil).hasPrefix("[warn]"))
    }

    /// A run holding the lock past ten minutes turns every wake away; those stamp only
    /// `.tick.blocked`, which still counts as a wake.
    func testAWakeALongRunTurnedAwayIsAWake() throws {
        var state = TickState()
        state.lastWake = now.addingTimeInterval(-3_600)
        state.lastTick = state.lastWake
        let text = TickerWakeCheck.line(
            status: .enabled, state: state, storeModified: now.addingTimeInterval(-7_200),
            now: now, blocked: now.addingTimeInterval(-120))
        XCTAssertTrue(text.hasPrefix("ticker: enabled, last wake"), text)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("blocked-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(TickLock.latestBlocked(url: url))
        TickLock.noteBlocked(url: url, now: now.addingTimeInterval(-600))
        TickLock.noteBlocked(url: url, now: now)
        XCTAssertEqual(TickLock.latestBlocked(url: url), now)
        XCTAssertNotNil(TickLock.takeBlockedSince(url: url), "the reader leaves the stamp")
    }

    func testSchedulesAddPromisesAWakeOnlyFromAnEnabledItem() {
        XCTAssertTrue(Schedules.Add.statusLine(.enabled).contains("within 5 minutes"))
        for status in [TickerStatus.requiresApproval, .notRegistered, .unavailable] {
            XCTAssertEqual(
                Schedules.Add.statusLine(status), "[info] background item: \(status.rawValue)")
        }
    }

    /// A due run holds the tick's lock, so the workspace passes inside it may rewrite files.
    func testADueRunSeesTheLockHeld() async throws {
        let seen = Counter()
        let env = try environment(perform: { _ in
            seen.add("\(TickLock.bodyHoldsLock)")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(seen.values, ["true"])
    }

    /// The per-Mac cleanup runs once, after the due runs, with the wake's time.
    func testThePerMacCleanupRunsAfterTheRuns() async throws {
        let order = Counter()
        var env = try environment(perform: { _ in
            order.add("run")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        env.perMacCleanup = { [now] in order.add($0 == now ? "cleanup" : "cleanup at \($0)") }

        let exit = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(exit, 0)
        XCTAssertEqual(order.values, ["run", "cleanup"])
    }

    /// R5: the wake's retire closure gets the schedule a run finished, before the cleanup.
    func testAScheduleRunToTheEndAsksToRetireItsPlist() async throws {
        let order = Counter()
        var env = try environment(perform: { _ in
            order.add("run")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false, ranToEnd: true)
        })
        env.retireLegacyPlist = { schedule, _ in
            order.add("retire \(schedule.launchAgentLabel ?? "")")
        }
        env.perMacCleanup = { _ in order.add("cleanup") }

        _ = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(order.values, ["run", "retire \(label)", "cleanup"])
    }

    /// A Run now works with the background item off, when the old file is all that would run
    /// the schedule again: only the item's own wake retires it.
    func testARunNowNeverAsksToRetireAPlist() async throws {
        let order = Counter()
        var env = try environment(perform: { _ in
            order.add("run")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false, ranToEnd: true)
        })
        env.retireLegacyPlist = { _, _ in order.add("retire") }

        _ = await runTick(arguments: ["--tick", "--now", label], environment: env)

        XCTAssertEqual(order.values, ["run"])
    }

    /// A `--tick` run by hand with the item off: nothing would run the schedule again.
    func testTheTickAsksWhetherTheBackgroundItemRuns() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/App/Tick.swift")
        XCTAssertTrue(try String(contentsOf: source, encoding: .utf8).contains(
            "LoginItemsCall.run { SMAppServiceRegistrar().status }?.isRunning == true"))
    }

    func testAnOldPlistIsKeptWhileTheBackgroundItemIsOff() async throws {
        let order = Counter()
        var env = try environment(perform: { _ in
            order.add("run")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false, ranToEnd: true)
        })
        env.itemIsRunning = { false }
        env.retireLegacyPlist = { _, _ in order.add("retire") }

        _ = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(order.values, ["run"])
    }

    /// A Run now (the GUI, `schedules run`) does not wait on the cleanup; the next wake runs it.
    func testARunNowSkipsThePerMacCleanup() async throws {
        let order = Counter()
        var env = try environment(perform: { _ in
            order.add("run")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        env.perMacCleanup = { _ in order.add("cleanup") }

        _ = await runTick(arguments: ["--tick", "--now", label], environment: env)

        XCTAssertEqual(order.values, ["run"])
    }

    /// A run that held the lock past its limit gave it up: nothing more runs on that wake.
    func testThePerMacCleanupDoesNotRunOnceTheLockIsGivenUp() async throws {
        let order = Counter()
        var env = try environment(
            heartbeatLimit: .milliseconds(60),
            perform: { _ in
                for _ in 0..<500 where !order.values.contains("exit") {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                return ScheduleRunOutcome(exitCode: 1, incomplete: false)
            },
            exit: { _ in order.add("exit") })
        env.perMacCleanup = { _ in order.add("cleanup") }

        _ = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertFalse(order.values.contains("cleanup"), "\(order.values)")
    }

    /// A policy a suite left in the shared defaults must not run managed schedules in a tick.
    func testATestProcessTickIgnoresAStoredManagedPolicy() {
        let key = AutomationPolicy.storageKey
        let defaults = AppSupport.defaults
        let saved = defaults.string(forKey: key)
        var managed = AutomationPolicy()
        managed.isManaged = true
        defaults.set(managed.serialize(), forKey: key)
        addTeardownBlock { defaults.set(saved, forKey: key) }

        XCTAssertTrue(AutomationPolicy.current().isManaged)
        XCTAssertFalse(TickEnvironment().policy().isManaged)
        XCTAssertFalse(TickEnvironment.storedPolicy().isManaged)
    }

    /// The schedules a Run now marker names are in the store. With the store unreadable they are
    /// not in the list, and that must not read as "no schedule carries this marker".
    func testAnUnreadableStoreKeepsTheRunNowMarkersAndRunsNothingHandBuilt() async throws {
        let ran = Counter()
        let env = try environment(perform: { run in
            ran.add(run.schedule.launchAgentLabel ?? "")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        try TickRunner.requestRunNow(label: label, dir: env.markerDir)
        // A workspace with a config is one the record is written to.
        try Data("jamf_cli:\n  profile: alpha\n".utf8).write(to: root
            .appendingPathComponent("Jamf-Reports/alpha/config.yaml"))
        let url = env.scheduleStore.url
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        let exit = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(exit, 0)
        XCTAssertTrue(ran.values.isEmpty)
        XCTAssertEqual(TickRunner.pendingRunNowLabels(dir: env.markerDir), [label])
        let run = try XCTUnwrap(RunHistoryService.list(profile: "alpha").first)
        XCTAssertEqual(run.name, "Background item")
        let text = RunHistoryService.loadLog(run.logURL).map(\.text)
        XCTAssertTrue(text.contains { $0.hasPrefix("[error] tick: schedules.json cannot be read") },
                      "\(text)")
        XCTAssertFalse(text.contains { $0.contains(url.path) }, "no path in the record")
    }

    /// A Run now for a hand-built schedule whose store cannot be read runs nothing, so it is not
    /// an exit 0: the Schedules screen prints that code as the run's result.
    func testARunNowOfAHandBuiltScheduleFailsWhileTheStoreIsUnreadable() async throws {
        let ran = Counter()
        let env = try environment(perform: { run in
            ran.add(run.schedule.launchAgentLabel ?? "")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        try TickRunner.requestRunNow(label: label, dir: env.markerDir)
        let url = env.scheduleStore.url
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        let exit = await runTick(arguments: ["--tick", "--now", label], environment: env)

        XCTAssertEqual(exit, 1)
        XCTAssertTrue(ran.values.isEmpty)
        XCTAssertEqual(TickRunner.pendingRunNowLabels(dir: env.markerDir), [label])
    }

    /// A store that stays unreadable overnight: the background item wakes every five minutes, and
    /// each wake finds it unreadable. Run History, the schedules' status pills and the webhook
    /// are what a repeated failure could fill, so each is read after the wakes.
    func testAnUnreadableStoreAcrossWakesFillsNothingAndSendsNoCard() async throws {
        WebhookCapture.start()
        addTeardownBlock { WebhookCapture.stop() }
        let wake = Mutex(now)
        let env = try environment(clock: { wake.withLock { $0 } }, perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        for name in ["alpha", "beta"] {
            try Data(("jamf_cli:\n  profile: \(name)\nnotify:\n  enabled: true\n"
                + "  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n").utf8)
                .write(to: root.appendingPathComponent("Jamf-Reports/\(name)/config.yaml"))
        }
        let url = env.scheduleStore.url
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        for step in 0..<12 {
            wake.withLock { $0 = now.addingTimeInterval(Double(step) * 300) }
            let exit = await runTick(arguments: ["--tick"], environment: env)
            XCTAssertEqual(exit, 0)
        }
        for name in ["alpha", "beta"] {
            // The day stamp is this Mac's: a workspace on shared storage carries none, or one
            // Mac's stamp would silence every other Mac's record.
            let automation = root.appendingPathComponent("Jamf-Reports/\(name)/automation").path
            XCTAssertFalse(
                ((try? FileManager.default.contentsOfDirectory(atPath: automation)) ?? [])
                    .contains { $0.contains("tick-store-unreadable") },
                "\(name): no stamp in the workspace")
            XCTAssertEqual(RunHistoryService.list(profile: name).count, 1,
                           "\(name): one record for the day, not one per wake")
            XCTAssertEqual(
                Set(RunHistoryService.newestFinishedRuns(profile: name).keys),
                [AutomationHealth.tickerLabel], "\(name): no schedule's status is touched")
        }
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "\(WebhookCapture.posted)")

        // The next day is a new day: one more record, and no more.
        for step in 0..<3 {
            wake.withLock { $0 = now.addingTimeInterval(86_400 + Double(step) * 300) }
            _ = await runTick(arguments: ["--tick"], environment: env)
        }
        XCTAssertEqual(RunHistoryService.list(profile: "alpha").count, 2)
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "\(WebhookCapture.posted)")
    }

    /// A run record goes to a workspace that can run, which one with no config.yaml cannot.
    private func configureBoth() throws {
        for name in ["alpha", "beta"] {
            try Data("jamf_cli:\n  profile: \(name)\n".utf8).write(
                to: root.appendingPathComponent("Jamf-Reports/\(name)/config.yaml"))
        }
    }

    private func stateCopies() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("tick-state.json.broken-") }
    }

    /// A damaged state reads as "no schedule ever ran", so the wake runs what collects once more.
    /// That goes on, and the wake keeps the old file, owner-only, and says so once.
    func testADamagedStateIsKeptAndSaidOnceAndTheScheduleRuns() async throws {
        try configureBoth()
        let ran = Counter()
        let wake = Mutex(now)
        let env = try environment(clock: { wake.withLock { $0 } }, perform: { _ in
            ran.add("ran")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        let damaged = Data(#"{"lastStarted": {"daily""#.utf8)
        try damaged.write(to: env.stateURL)

        for step in 0..<3 {
            wake.withLock { $0 = now.addingTimeInterval(Double(step) * 300) }
            let exit = await runTick(arguments: ["--tick"], environment: env)
            XCTAssertEqual(exit, 0)
        }

        XCTAssertEqual(ran.values, ["ran"], "once, not on every wake")
        XCTAssertEqual(TickState.load(url: env.stateURL).lastStarted[label], now)
        let copies = try stateCopies()
        XCTAssertEqual(copies.count, 1)
        let copy = try XCTUnwrap(copies.first)
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o600)
        for name in ["alpha", "beta"] {
            let runs = RunHistoryService.list(profile: name)
            XCTAssertEqual(runs.count, 1, "\(name): one record, not one per wake")
            let log = try String(contentsOf: XCTUnwrap(runs.first?.logURL), encoding: .utf8)
            XCTAssertTrue(log.contains("tick-state.json") && log.contains("runs once more"), log)
            XCTAssertFalse(log.contains(root.path), "the record can sit on shared storage")
        }
    }

    /// No file yet, a sound one, and one that cannot be read (which the save replaces, or no
    /// schedule could run) leave no copy and no record.
    func testAnAbsentSoundOrUnreadableStateIsNotSaidToBeDamaged() async throws {
        try configureBoth()
        let env = try environment(perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        for prepare in [
            {}, {},
            { try FileManager.default.setAttributes(
                [.posixPermissions: 0], ofItemAtPath: env.stateURL.path) },
        ] as [() throws -> Void] {
            try prepare()
            let exit = await runTick(arguments: ["--tick"], environment: env)
            XCTAssertEqual(exit, 0)
            XCTAssertEqual(TickState.load(url: env.stateURL).lastStarted[label], now)
            XCTAssertEqual(try stateCopies(), [])
            XCTAssertEqual(RunHistoryService.list(profile: "alpha").count, 0)
        }
    }

    /// A damaged file that cannot be replaced is met again by every wake: no copy piles up.
    func testADamagedStateThatCannotBeReplacedLeavesNoCopies() async throws {
        try configureBoth()
        let wake = Mutex(now)
        let env = try environment(clock: { wake.withLock { $0 } }, perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        let damaged = Data("not a record".utf8)
        try damaged.write(to: env.stateURL)
        let files = FileManager.default
        try files.setAttributes([.immutable: true], ofItemAtPath: env.stateURL.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.immutable: false], ofItemAtPath: env.stateURL.path)
        }
        for step in 0..<2 {
            wake.withLock { $0 = now.addingTimeInterval(Double(step) * 300) }
            _ = await runTick(arguments: ["--tick"], environment: env)
        }
        XCTAssertEqual(try Data(contentsOf: env.stateURL), damaged)
        XCTAssertEqual(try stateCopies(), [])
        let logs = try RunHistoryService.list(profile: "alpha").map {
            try String(contentsOf: $0.logURL, encoding: .utf8)
        }
        XCTAssertTrue(logs.contains { $0.contains("was damaged") }, "\(logs)")
    }

    /// The wake's first save fails and the one before the run works (a disk that was full): the
    /// damaged file is replaced after all, so its copy stays.
    func testADamagedStateReplacedByALaterSaveOfTheWakeKeepsItsCopy() async throws {
        try configureBoth()
        let url = root.appendingPathComponent("tick-state.json")
        let asked = Mutex(0)
        let env = try environment(clock: {
            // Asked first for the wake itself, then for the start of the run it saves next.
            if asked.withLock({ $0 += 1; return $0 }) == 2 {
                try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
            }
            return nil
        }, perform: { _ in ScheduleRunOutcome(exitCode: 0, incomplete: false) })
        let damaged = Data("not a record".utf8)
        try damaged.write(to: url)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(TickState.load(url: url).lastStarted[label], now)
        let copies = try stateCopies()
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try copies.first.map { try Data(contentsOf: $0) }, damaged)
    }

    func testAHeldLockExitsQueuedKeepsTheMarkerAndRunsNothing() async throws {
        let ran = Counter()
        let env = try environment(perform: { _ in
            ran.add("ran")
            return ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        let hold: TickLockHold
        guard case .acquired(let held) = env.lock.claim() else { return XCTFail("no lock") }
        hold = held
        defer { hold.release() }

        let exit = await runTick(arguments: ["--tick", "--now", label], environment: env)

        XCTAssertEqual(exit, TickRunner.queuedExitCode)
        XCTAssertTrue(ran.values.isEmpty)
        XCTAssertEqual(TickRunner.pendingRunNowLabels(dir: env.markerDir), [label])
    }

    /// A wake the lock turned away is evidence the agent woke; a Run now (`schedules run`, the
    /// GUI's button) turned away is not one, so it must not stamp `.tick.blocked`: that file
    /// feeds the `ticker:` line and the off-gap and non-catch-up measures (as `lastWake` is
    /// only stamped without `--now`).
    func testOnlyAPlainWakeTheLockTurnedAwayStampsBlocked() async throws {
        let env = try environment(perform: { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false)
        })
        guard case .acquired(let held) = env.lock.claim() else { return XCTFail("no lock") }
        defer { held.release() }

        _ = await runTick(arguments: ["--tick", "--now", label], environment: env)
        XCTAssertNil(TickLock.latestBlocked(url: env.blockedURL), "a Run now is not a wake")

        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(TickLock.latestBlocked(url: env.blockedURL), now)
    }

    /// Nothing in the store or the policy wants a ticker, so a silent one is not a fault: no
    /// log-out advice for a Mac whose last schedule was removed (a removal does not unregister).
    func testTickerLineDoesNotWarnWhenNoScheduleWantsATicker() {
        var state = TickState()
        state.lastWake = now.addingTimeInterval(-3_600)
        state.lastTick = state.lastWake
        let old = now.addingTimeInterval(-7_200)
        XCTAssertTrue(TickerWakeCheck.line(
            status: .enabled, state: state, storeModified: old, now: now).hasPrefix("[warn]"))
        XCTAssertEqual(
            TickerWakeCheck.line(
                status: .enabled, state: state, storeModified: old, now: now,
                wantsTicker: false),
            "ticker: enabled")
        XCTAssertEqual(
            TickerWakeCheck.line(
                status: .notRegistered, state: TickState(), storeModified: nil, now: now,
                wantsTicker: false),
            "ticker: notRegistered")
    }

    /// `report` is the line's one caller: it asks the policy and the stored schedules whether
    /// anything needs a ticker, so the warning goes only where the silence is a fault.
    func testTheTickerTextAsksThePolicyAndTheStoredSchedules() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ticker-text-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("schedules.json")
        var state = TickState()
        state.lastWake = now.addingTimeInterval(-3_600)
        state.lastTick = state.lastWake
        // The store is older than two intervals, so a silent ticker would warn.
        try Data("[]".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-7_200)], ofItemAtPath: url.path)
        func text(managed: Bool) -> String {
            var policy = AutomationPolicy()
            policy.isManaged = managed
            return TickerWakeCheck.reading(
                registrar: StubTickerRegistrar(status: .enabled), state: state, storeURL: url,
                blocked: nil, now: now, policy: policy).line
        }
        XCTAssertEqual(text(managed: false), "ticker: enabled", "no schedule, nothing needs it")
        XCTAssertTrue(text(managed: true).hasPrefix("[warn]"), "managed automation needs it")

        let schedule = Schedule(
            name: "n", profile: "alpha", schedule: "Daily 06:20", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true)
        try ScheduleStore(url: url).save([try XCTUnwrap(ScheduleRecord(schedule: schedule))])
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-7_200)], ofItemAtPath: url.path)
        XCTAssertTrue(text(managed: false).hasPrefix("[warn]"), "a hand-built schedule needs it")
    }

    /// A run that outlasts the heartbeat limit gives the lock up and the tick ends itself,
    /// leaving the reason in the Run History of the workspace the stalled schedule is for, and
    /// of no other workspace.
    func testARunPastTheHeartbeatLimitExitsAndRecordsWhy() async throws {
        let exits = Counter()
        let env = try environment(
            heartbeatLimit: .milliseconds(60),
            perform: { _ in
                for _ in 0..<500 where exits.values.isEmpty {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                return ScheduleRunOutcome(exitCode: 1, incomplete: false)
            },
            exit: { exits.add("\($0)") })

        _ = await runTick(arguments: ["--tick"], environment: env)

        XCTAssertEqual(exits.values.first, "1")
        let run = try XCTUnwrap(RunHistoryService.list(profile: "alpha").first)
        XCTAssertEqual(run.name, "Background item")
        let text = RunHistoryService.loadLog(run.logURL).map(\.text)
        XCTAssertTrue(text.contains { $0.contains("-hour limit and was stopped") }, "\(text)")
        XCTAssertTrue(text.contains { $0.hasPrefix("[error] tick: ") }, "\(text)")
        XCTAssertTrue(RunHistoryService.list(profile: "beta").isEmpty,
                      "the other workspace's history is untouched")
    }
}

private final class Time: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var value: Date {
        get { lock.withLock { date } }
        set { lock.withLock { date = newValue } }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var values: [String] { lock.withLock { recorded } }
    func add(_ value: String) { lock.withLock { recorded.append(value) } }
}
