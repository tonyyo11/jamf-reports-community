import XCTest
@testable import JamfReports

/// `refreshDataFreshness` and `refreshAutomationHealth` read off the main actor and publish what
/// they find. A read for profile A that lands after a switch to B, or after a newer request,
/// described something else: the banner's "Collect now" then drove the wrong profile's tiers.
@MainActor
final class StaleHealthReadTests: XCTestCase {

    private func useTemporaryRoot(creating profiles: [String]) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stale-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for profile in profiles {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(profile, isDirectory: true),
                withIntermediateDirectories: true)
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeStore(
        registrar: any TickerRegistrar = StubTickerRegistrar(), discovering: [String] = []
    ) -> WorkspaceStore {
        _ = useTemporaryTickLock()
        pinTickLockReleasedAt(nil)
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: registrar,
            jamfCLIProfileNames: { [] },
            discoverProfiles: {
                discovering.map { JamfCLIProfile(name: $0, url: "", schedules: 0, status: .idle) }
            },
            jamfCLIInstallation: { nil })
        store.resolveAuthMethod = { _ in nil }
        AutomationHealthModel.shared.freshnessIssues = []
        AutomationHealthModel.shared.issues = []
        addTeardownBlock { @MainActor in
            AutomationHealthModel.shared.freshnessIssues = []
            AutomationHealthModel.shared.issues = []
        }
        return store
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A switch empties every per-workspace field of the banner's model at once, before the
    /// new workspace's evaluation lands: the last workspace's failing sources stayed on screen.
    func testASwitchClearsTheLastWorkspacesBannerState() throws {
        try useTemporaryRoot(creating: ["alpha", "beta"])
        try StateFileStore(directory: WorkspacePaths.stateDir(for: "alpha"))
            .record(.landed, report: "overview", at: Date())
        let store = makeStore()
        store.profile = "alpha"
        let model = AutomationHealthModel.shared
        model.freshnessIssues = WorkspaceStore.evaluateFreshness(
            profile: "alpha", resolveAuth: { _ in nil })
        XCTAssertFalse(model.freshnessIssues.isEmpty, "precondition: alpha has issues")
        model.evaluatedProfile = "alpha"
        model.nextScheduledRun = Date()
        model.scheduleCovered = true
        model.sharedConfigKeys = ["k"]
        model.sharedConfigUnreadable = "config.yaml is missing, so it was not read."
        model.firstSightReviewKeys = ["k"]
        model.automationFolderRefused = true
        addTeardownBlock { @MainActor in AutomationHealthModel.shared.clearWorkspaceState() }

        store.setProfile("beta")
        XCTAssertTrue(model.freshnessIssues.isEmpty)
        XCTAssertNil(model.evaluatedProfile)
        XCTAssertNil(model.nextScheduledRun)
        XCTAssertFalse(model.scheduleCovered)
        XCTAssertTrue(model.sharedConfigKeys.isEmpty)
        XCTAssertNil(model.sharedConfigUnreadable)
        XCTAssertTrue(model.firstSightReviewKeys.isEmpty)
        XCTAssertFalse(model.automationFolderRefused)
        XCTAssertTrue(model.attentionItems.isEmpty)
    }

    // MARK: - Data freshness

    /// Alpha has collected once, so its other kinds read as never landed; beta has never
    /// collected and reads clean.
    func testAFreshnessReadForAnotherProfileIsDropped() async throws {
        try useTemporaryRoot(creating: ["alpha", "beta"])
        try StateFileStore(directory: WorkspacePaths.stateDir(for: "alpha"))
            .record(.landed, report: "overview", at: Date())
        let alpha = WorkspaceStore.evaluateFreshness(profile: "alpha", resolveAuth: { _ in nil })
        XCTAssertFalse(alpha.isEmpty, "precondition: alpha has issues to publish")

        let store = makeStore()
        let gate = Gate()
        store.resolveAuthMethod = { profile in
            if profile == "alpha" { gate.holdHere() }
            return nil
        }
        store.profile = "alpha"
        let slow = Task { @MainActor in await store.refreshDataFreshness() }
        try await waitUntil { gate.hasStarted }

        store.profile = "beta"
        await store.refreshDataFreshness()
        XCTAssertTrue(AutomationHealthModel.shared.freshnessIssues.isEmpty)

        gate.release()
        await slow.value
        XCTAssertTrue(AutomationHealthModel.shared.freshnessIssues.isEmpty,
                      "alpha's late answer must not replace beta's")
    }

    func testAFreshnessReadStillPublishesWhenNothingOvertookIt() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        try StateFileStore(directory: WorkspacePaths.stateDir(for: "alpha"))
            .record(.landed, report: "overview", at: Date())
        let store = makeStore()
        store.profile = "alpha"
        await store.refreshDataFreshness()
        XCTAssertFalse(AutomationHealthModel.shared.freshnessIssues.isEmpty)
    }

    /// No run raises the missing-backup item, so the refresh has to put it in the list.
    func testARefreshListsABackupThatStoppedArriving() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        addTeardownBlock { @MainActor in AutomationHealthModel.shared.clearWorkspaceState() }
        try "profiles:\n  jamf_pro: alpha\n".write(
            to: try XCTUnwrap(ProfileService.workspaceURL(for: "alpha"))
                .appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try scheduleABackupThatKeepsNothing(for: "alpha")
        let store = makeStore()
        store.profile = "alpha"
        await store.refreshDataFreshness()
        XCTAssertEqual(
            AutomationHealthModel.shared.attentionItems.filter { $0.code == .backupStale }.count, 1)
    }

    /// Dismiss hides what the banner named; what it only counted is named next.
    func testDismissLeavesTheItemsTheBannerDidNotName() throws {
        addTeardownBlock { @MainActor in
            AutomationHealthModel.shared.clearWorkspaceState()
            AppSupport.defaults.removeObject(forKey: AttentionDismissals.key)
        }
        let codes: [AttentionCode] = [
            .webhookRejected, .protectBackupSkipped, .siteLimitedLogin, .snapshotNotRead,
            .runLogNotWritten,
        ]
        let open = codes.map {
            AttentionItem(
                code: $0, message: $0.rawValue, firstSeen: .testNoon, lastSeen: .testNoon,
                count: 1, profile: "alpha")
        }
        AutomationHealthModel.shared.attentionItems = open
        let store = makeStore()
        /// What the banner's button hands over.
        func dismiss() {
            let banner = GlobalHealthBanner(
                freshnessIssues: [], automationIssues: [], isRemediating: false,
                onOpenAutomation: {},
                attentionItems: AutomationHealthModel.shared.attentionItems,
                onDismissAttention: { store.dismissAttention($0) })
            banner.dismissNamed()
        }
        dismiss()
        let left = AutomationHealthModel.shared.attentionItems
        XCTAssertEqual(left, Array(open.suffix(2)))
        XCTAssertEqual(
            open.map { AttentionDismissals.isDismissed($0) }, [true, true, true, false, false])
        XCTAssertEqual(
            GlobalHealthBanner.headline(freshness: [], automation: [], attention: left)?.detail,
            "snapshotNotRead; runLogNotWritten")
        dismiss()
        XCTAssertTrue(AutomationHealthModel.shared.attentionItems.isEmpty)
    }

    /// What a refresh no longer finds is no longer dismissed: the same thing back is listed again.
    func testARefreshEndsTheDismissalOfWhatWasPutRight() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        addTeardownBlock { @MainActor in
            AutomationHealthModel.shared.clearWorkspaceState()
            AppSupport.defaults.removeObject(forKey: AttentionDismissals.key)
        }
        AppSupport.defaults.removeObject(forKey: AttentionDismissals.key)
        try scheduleABackupThatKeepsNothing(for: "alpha")
        let store = makeStore()
        store.profile = "alpha"
        let logins = [JamfCLIProfile(name: "alpha", url: "", schedules: 0, status: .idle)]
        func listed(_ block: String) async throws -> Bool {
            try block.write(
                to: try XCTUnwrap(ProfileService.workspaceURL(for: "alpha"))
                    .appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
            await store.refreshDataFreshness()
            return AutomationHealthModel.shared.attentionItems
                .contains { $0.code == .environmentCannotRun }
        }
        let first = try await listed("profiles: {}\n")
        store.dismissAttention(AutomationHealthModel.shared.attentionItems)
        store.profiles = []
        _ = try await listed("profiles:\n  jamf_pro: alpha\n")
        store.profiles = logins
        // No login was listed at the refresh between, so nothing was known to be put right. Nor
        // is it while the folder is away.
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: "alpha"))
        let away = folder.deletingLastPathComponent().appendingPathComponent("away")
        try FileManager.default.moveItem(at: folder, to: away)
        await store.refreshDataFreshness()
        try FileManager.default.moveItem(at: away, to: folder)
        let dismissed = try await listed("profiles: {}\n")
        let right = try await listed("profiles:\n  jamf_pro: alpha\n")
        let again = try await listed("profiles: {}\n")
        XCTAssertEqual([first, dismissed, right, again], [true, false, false, true])
    }

    /// One schedule can cover every workspace, so the list names the others too, whichever is open.
    func testARefreshListsAnotherWorkspacesMissingBackup() async throws {
        try useTemporaryRoot(creating: ["alpha", "beta"])
        addTeardownBlock { @MainActor in AutomationHealthModel.shared.clearWorkspaceState() }
        for name in ["alpha", "beta"] {
            try "profiles:\n  jamf_pro: \(name)\n".write(
                to: try XCTUnwrap(ProfileService.workspaceURL(for: name))
                    .appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        }
        try scheduleABackupThatKeepsNothing(for: "alpha", all: true)
        AutomationHealthModel.shared.clearWorkspaceState()
        let store = makeStore()
        store.profile = "beta"
        store.profiles = ["alpha", "beta"].map {
            JamfCLIProfile(name: $0, url: "", schedules: 0, status: .idle)
        }
        await store.refreshDataFreshness()
        XCTAssertTrue(
            AutomationHealthModel.shared.attentionItems
                .contains { $0.code == .backupStale && $0.profile == "alpha" })
    }

    // MARK: - First-sight review

    private func writeSharedConfig(profile: String) throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(
            at: AppSupport.directory(), withIntermediateDirectories: true)
        try """
        shared_workspace:
          enabled: true
        notify:
          enabled: true
          url: "https://hooks.example.com/a"
        """.write(to: workspace.appendingPathComponent("config.yaml"),
                  atomically: true, encoding: .utf8)
        addTeardownBlock { @MainActor in AutomationHealthModel.shared.clearWorkspaceState() }
    }

    func testARefreshPublishesTheKeysWaitingForFirstSightReviewAndNoHeldKeys() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        try writeSharedConfig(profile: "alpha")
        let store = makeStore()
        store.profile = "alpha"
        await store.refreshDataFreshness()
        XCTAssertEqual(AutomationHealthModel.shared.firstSightReviewKeys,
                       ["notify.detail", "notify.url"], "an absent detail is full")
        XCTAssertTrue(AutomationHealthModel.shared.sharedConfigKeys.isEmpty)

        let entries = SharedConfigPin.check(profile: "alpha").review
        try SharedConfigPin.acknowledgeFirstSightReview(profile: "alpha", shown: entries)
        await store.refreshDataFreshness()
        XCTAssertTrue(AutomationHealthModel.shared.firstSightReviewKeys.isEmpty)
    }

    func testAHeldKeyIsInTheHeldListNotTheReviewList() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        try writeSharedConfig(profile: "alpha")
        SharedConfigPin.withFirstSightOrigin(.unattended) {
            _ = SharedConfigPin.check(profile: "alpha")
        }
        let store = makeStore()
        store.profile = "alpha"
        await store.refreshDataFreshness()
        XCTAssertEqual(AutomationHealthModel.shared.sharedConfigKeys, ["notify.url"])
        XCTAssertEqual(AutomationHealthModel.shared.firstSightReviewKeys, ["notify.detail"],
                       "the held webhook is in the held list only; its detail level is reviewed")
    }

    func testDemoModeShowsNoFirstSightReview() async throws {
        AutomationHealthModel.shared.firstSightReviewKeys = ["notify.url"]
        AutomationHealthModel.shared.sharedConfigUnreadable = "config.yaml is missing."
        addTeardownBlock { @MainActor in AutomationHealthModel.shared.clearWorkspaceState() }
        let store = WorkspaceStore(demoMode: true)
        await store.refreshDataFreshness()
        XCTAssertTrue(AutomationHealthModel.shared.firstSightReviewKeys.isEmpty)
        XCTAssertNil(AutomationHealthModel.shared.sharedConfigUnreadable, "a demo has no file")
    }

    /// A pinned workspace whose config.yaml stops reading: the refresh stores the reason the
    /// strip shows, and the next refresh that can read the file drops it again.
    func testARefreshStoresWhyConfigYamlCannotBeReadAndDropsItOnceItReads() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        try writeSharedConfig(profile: "alpha")
        let store = makeStore()
        store.profile = "alpha"
        await store.refreshDataFreshness()
        XCTAssertNil(AutomationHealthModel.shared.sharedConfigUnreadable, "it reads, and is pinned")

        let config = try XCTUnwrap(ProfileService.workspaceURL(for: "alpha"))
            .appendingPathComponent("config.yaml")
        let readable = try String(contentsOf: config, encoding: .utf8)
        try FileManager.default.removeItem(at: config)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        await store.refreshDataFreshness()
        XCTAssertEqual(
            AutomationHealthModel.shared.sharedConfigUnreadable,
            ConfigLoader.screenText(for: ConfigLoader.LoadError.notRegularFile(config)))
        XCTAssertFalse(AutomationHealthModel.shared.sharedConfigKeys.isEmpty, "the keys stay held")

        try FileManager.default.removeItem(at: config)
        try readable.write(to: config, atomically: true, encoding: .utf8)
        await store.refreshDataFreshness()
        XCTAssertNil(AutomationHealthModel.shared.sharedConfigUnreadable)
        XCTAssertTrue(AutomationHealthModel.shared.sharedConfigKeys.isEmpty)
    }

    // MARK: - Automation health

    /// Past any window an earlier test's hold left behind: the release time is per process,
    /// so each test that reads health starts with it cleared.
    private var afterTheWindow: Date { .testNoonAfterTheLockWindow }

    func testAHealthReadForAnotherProfileIsDropped() async throws {
        try useTemporaryRoot(creating: [])
        let gate = Gate()
        let registrar = BlockingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]
        store.profile = "alpha"
        let now = afterTheWindow
        let slow = Task { @MainActor in await store.refreshAutomationHealth(now: now) }
        try await waitUntil { gate.hasStarted }

        store.profile = "beta"
        await store.refreshAutomationHealth(now: now)
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])

        gate.release()
        await slow.value
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [],
                       "alpha's late answer must not replace beta's")
    }

    func testAnOlderHealthReadFinishingLastIsDropped() async throws {
        try useTemporaryRoot(creating: [])
        let gate = Gate()
        let store = makeStore(registrar: BlockingRegistrar(gate: gate))
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]
        store.profile = "alpha"
        let now = afterTheWindow
        let slow = Task { @MainActor in await store.refreshAutomationHealth(now: now) }
        try await waitUntil { gate.hasStarted }

        // The schedule is gone by the time the newer request reads, and it publishes first.
        store.schedules = []
        await store.refreshAutomationHealth(now: now)
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])

        gate.release()
        await slow.value
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [],
                       "the older request's answer must not replace the newer one's")
    }

    func testAHealthReadStillPublishesWhenNothingOvertookIt() async throws {
        try useTemporaryRoot(creating: [])
        let store = makeStore()
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]
        store.profile = "alpha"
        await store.refreshAutomationHealth(now: afterTheWindow)
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [.overdue])
    }

    /// The pass hands each schedule row its next fire by label, across every workspace's rows
    /// (the Schedules list shows them all), and takes the date from a row that no longer
    /// qualifies: the join between the health inputs and `store.schedules` that Next Run reads.
    func testAHealthReadGivesEachScheduleRowItsNextFire() async throws {
        try useTemporaryRoot(creating: [])
        let store = makeStore()
        let mine = dailyScheduleFiringAtTen(profile: "alpha")
        var off = dailyScheduleFiringAtTen(profile: "alpha")
        off.launchAgentLabel = "\(LaunchAgentWriter.labelPrefix).alpha.off"
        off.enabled = false
        off.next = "Dec 1, 10:00"
        off.nextDate = Date(timeIntervalSince1970: 1_800_000_000)
        let theirs = dailyScheduleFiringAtTen(profile: "beta")
        store.schedules = [mine, off, theirs]
        store.profile = "alpha"
        let now = afterTheWindow

        await store.refreshAutomationHealth(now: now)

        let fire = try XCTUnwrap(store.schedules[0].nextDate)
        XCTAssertGreaterThan(fire, now)
        XCTAssertEqual(store.schedules[0].next, FileDisplay.shortDate(fire))
        XCTAssertNil(store.schedules[1].nextDate, "a disabled row loses the date it had")
        XCTAssertEqual(store.schedules[1].next, "—")
        XCTAssertNotNil(store.schedules[2].nextDate, "another workspace's row is dated too")
    }

    /// Refresh, a schedule toggle and a finished Run all end in `reloadFromDisk()`, which
    /// rebuilds the rows from the policy and the schedule file: rows with no next run. On the
    /// same workspace nothing else dated them again, so Next Run read "—" until some other
    /// screen started a health pass. A row that stops qualifying must not keep an old date.
    func testASameWorkspaceReloadDatesTheScheduleRowsAgain() async throws {
        try useTemporaryRoot(creating: ["alpha"])
        let defaults = AppSupport.defaults
        let savedImport = defaults.object(forKey: ScheduleImport.defaultsKey)
        defaults.set(true, forKey: ScheduleImport.defaultsKey)
        addTeardownBlock { defaults.set(savedImport, forKey: ScheduleImport.defaultsKey) }
        let mine = dailyScheduleFiringAtTen(profile: "alpha")
        var record = try XCTUnwrap(ScheduleRecord(schedule: mine))
        _ = try ScheduleStore().upsert(record)
        let store = makeStore(discovering: ["alpha"])
        store.profile = "alpha"
        func row() -> Schedule? {
            store.schedules.first { $0.launchAgentLabel == mine.launchAgentLabel }
        }

        store.reloadFromDisk()
        try await waitUntil { row()?.nextDate != nil }
        XCTAssertEqual(row()?.next, row()?.nextDate.map(FileDisplay.shortDate))

        record.enabled = false
        _ = try ScheduleStore().upsert(record)
        store.reloadFromDisk()
        await store.refreshAutomationHealth()
        XCTAssertNil(row()?.nextDate, "a disabled schedule has no next run")
        XCTAssertEqual(row()?.next, "—")
    }
}

/// Holds a detached read at a known point until the test lets it go. The first caller blocks;
/// later ones pass, so a second request can run while the first is held.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var open = false

    var hasStarted: Bool { lock.withLock { started } }

    func release() { lock.withLock { open = true } }

    func holdHere() {
        let first = lock.withLock { () -> Bool in
            defer { started = true }
            return !started
        }
        guard first else { return }
        // Bounded: a test that failed before it opened the gate must not leave this thread here.
        let end = ContinuousClock.now + .seconds(30)
        while !lock.withLock({ open }), ContinuousClock.now < end { usleep(5_000) }
    }
}

/// `status` is read off the main actor by the health pass; the first read waits at the gate.
private final class BlockingRegistrar: TickerRegistrar, @unchecked Sendable {
    private let gate: Gate
    init(gate: Gate) { self.gate = gate }
    func register() throws {}
    func unregister() throws {}
    var status: TickerStatus {
        gate.holdHere()
        return .enabled
    }
    func openLoginItems() {}
}
