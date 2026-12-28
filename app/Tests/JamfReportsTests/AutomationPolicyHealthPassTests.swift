import XCTest
@testable import JamfReports

/// `applyAutomationPolicy` registers or unregisters the background item, then reads its own
/// health. A pass that reads the item while the registration is still running sees it off and
/// would send the daily "Automation is off" card, which cannot be withdrawn and whose day
/// stamp keeps a later real overdue card from going out. And the pass its own reload used to
/// start made the awaited one a second read that published nothing.
///
/// A pass that finds the item unregistered with nothing acted on yet (a launch whose apply is
/// still queued, a policy written and not yet applied, leaving demo mode) registers it before
/// it reports anything, unless the user turned it off in Login Items.
@MainActor
final class AutomationPolicyHealthPassTests: XCTestCase {
    private var workspace: URL!

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-policy-pass-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try ("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n")
            .write(to: workspace.appendingPathComponent("config.yaml"),
                   atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let defaults = AppSupport.defaults
        let savedImport = defaults.object(forKey: ScheduleImport.defaultsKey)
        let savedPolicy = defaults.object(forKey: AutomationPolicy.storageKey)
        defaults.set(true, forKey: ScheduleImport.defaultsKey)
        defaults.removeObject(forKey: AutomationPolicy.storageKey)
        // A stored hand-built schedule makes the ticker wanted; disabled, so no run is overdue.
        var off = dailyScheduleFiringAtTen(profile: "alpha")
        off.enabled = false
        _ = try ScheduleStore().upsert(XCTUnwrap(ScheduleRecord(schedule: off)))
        WebhookCapture.start()
        addTeardownBlock {
            WebhookCapture.stop()
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            defaults.set(savedImport, forKey: ScheduleImport.defaultsKey)
            defaults.set(savedPolicy, forKey: AutomationPolicy.storageKey)
            try? FileManager.default.removeItem(at: root)
            AutomationHealthModel.shared.issues = []
            AutomationHealthModel.shared.evaluatedProfile = nil
            // A test that left the list unreadable would hide every later test's coverage.
            AutomationHealthModel.shared.scheduleStoreUnreadable = nil
            AutomationHealthModel.shared.scheduleCovered = false
        }
    }

    private func makeStore(registrar: any TickerRegistrar) -> WorkspaceStore {
        _ = useTemporaryTickLock()
        pinTickLockReleasedAt(nil)
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: registrar, discoverProfiles: {
                [JamfCLIProfile(name: "alpha", url: "", schedules: 0, status: .idle)]
            },
            jamfCLIInstallation: { nil })
        store.resolveAuthMethod = { _ in nil }
        store.importLegacySchedules = {}
        store.profile = "alpha"
        AutomationHealthModel.shared.issues = []
        AutomationHealthModel.shared.evaluatedProfile = nil
        return store
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out waiting") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Waits for the registration a pass handed over and then for the pass that follows it,
    /// which this call overtakes or follows: either way the state it leaves is the one asserted.
    private func settle(_ store: WorkspaceStore) async throws {
        try await waitUntil { store.policyOperationsInFlight == 0 && store.appliedWantsTicker }
        await store.refreshAutomationHealth()
    }

    /// The day the "Automation is off" card claimed; the overdue digest has its own stamp.
    private var stampedDay: String? {
        DayMarker(name: "ticker-off-notify").lastStampedDay(in: workspace)
    }

    /// The registration is held, so the item still reads as not registered: a pass now is
    /// reading a state the operation is about to change. The card waits for the pass the
    /// operation runs itself once the status is in.
    func testAHealthPassDuringRegistrationSendsNoAutomationIsOffCard() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { gate.hasStarted }

        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 1, "the pass leaves the registration to the call")
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [.tickerDisabled],
                       "the banner may show what the pass read; only the card is held back")
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "no card while the registration runs")
        XCTAssertNil(stampedDay, "and no day claimed")

        gate.release()
        await applying.value
        XCTAssertEqual(registrar.status, .enabled)
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "settled on, so there is nothing to report")
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])
    }

    /// A registration that never answers is itself "Automation is off": the hold has a limit,
    /// so the card is not kept back for the rest of the run.
    func testARegistrationThatNeverAnswersStopsHoldingTheCard() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { gate.hasStarted }

        await store.refreshAutomationHealth()
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "inside the limit the card is held")

        store.policyOperationHoldLimit = 0
        await store.refreshAutomationHealth()
        XCTAssertEqual(WebhookCapture.posted.count, 1, "past it, the item that is off is reported")
        XCTAssertNotNil(stampedDay)
        XCTAssertEqual(registrar.registerCalls, 1, "and no second registration is started")

        gate.release()
        await applying.value
    }

    /// The hold is only for the operation's own window: an item that stays off after it is
    /// reported by the pass the operation ends with, and by any pass after it.
    func testAnItemLeftOffAfterTheOperationStillSendsItsCard() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        registrar.registerError = NSError(domain: "SMAppService", code: 1)
        let store = makeStore(registrar: registrar)

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "the operation's own pass reports it")
        XCTAssertNotNil(stampedDay)
    }

    /// A removed copy can leave the item unregistered. A registration by the policy makes it
    /// again from this app, so nothing is still owed.
    func testARegistrationByThePolicyEndsTheWaitForARemovedCopy() async {
        let store = makeStore(registrar: StubTickerRegistrar(status: .notRegistered))
        store.otherCopyTrashed(removedCopy, registered: false)

        await store.applyAutomationPolicy()

        XCTAssertNil(store.copyAwaitingTickerMove)
    }

    /// `register()` does not move an item that is already registered, so the warning stays.
    func testRegisteringAnItemAlreadyOnKeepsTheWaitForARemovedCopy() async {
        let registrar = StubTickerRegistrar(status: .enabled)
        let store = makeStore(registrar: registrar)
        store.otherCopyTrashed(removedCopy, registered: false)

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(store.copyAwaitingTickerMove, removedCopy)
    }

    /// With automation off there are no scheduled runs to move.
    func testTurningAutomationOffEndsTheWaitForARemovedCopy() async throws {
        for record in try ScheduleStore().read() {
            _ = try ScheduleStore().remove(label: record.label)
        }
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        store.otherCopyTrashed(removedCopy, registered: false)

        await store.applyAutomationPolicy()

        XCTAssertNil(store.copyAwaitingTickerMove)
    }

    /// The item is still registered, perhaps to the copy in the Trash, so the warning stays.
    func testAnUnregistrationThatFailsKeepsTheWaitForARemovedCopy() async throws {
        for record in try ScheduleStore().read() {
            _ = try ScheduleStore().remove(label: record.label)
        }
        let store = makeStore(registrar: StaysRegisteredRegistrar())
        store.otherCopyTrashed(removedCopy, registered: false)

        await store.applyAutomationPolicy()

        XCTAssertEqual(store.copyAwaitingTickerMove, removedCopy)
    }

    /// A copy removed while a registration is under way is newer than what that registration
    /// read, so its warning stays.
    func testARegistrationUnderWayKeepsTheWaitForACopyRemovedAfterItBegan() async throws {
        let gate = RegistrationGate()
        let store = makeStore(registrar: SettlingRegistrar(gate: gate))
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { gate.hasStarted }

        store.otherCopyTrashed(removedCopy, registered: false)
        gate.release()
        await applying.value

        XCTAssertEqual(store.copyAwaitingTickerMove, removedCopy)
    }

    /// An unreadable status is not "nothing left registered": an app outside its bundle does
    /// not ask Login Items.
    func testAnUnreadableStatusKeepsTheWaitForARemovedCopy() async throws {
        for record in try ScheduleStore().read() {
            _ = try ScheduleStore().remove(label: record.label)
        }
        let store = makeStore(registrar: UnbundledRegistrar())
        store.otherCopyTrashed(removedCopy, registered: false)

        await store.applyAutomationPolicy()

        XCTAssertEqual(store.copyAwaitingTickerMove, removedCopy)
    }

    private var removedCopy: URL { URL(fileURLWithPath: "/Applications/JamfReports.app") }

    /// Left set, the next command-line run would take it for a move still to finish and
    /// register the item the user had just turned off.
    func testTurningAutomationOffForgetsAnUnfinishedRegistration() async throws {
        for record in try ScheduleStore().read() {
            _ = try ScheduleStore().remove(label: record.label)
        }
        AppSupport.defaults.set(true, forKey: RenameUpgrade.pendingKey)
        addTeardownBlock { AppSupport.defaults.removeObject(forKey: RenameUpgrade.pendingKey) }
        let registrar = StubTickerRegistrar(status: .enabled)

        await makeStore(registrar: registrar).applyAutomationPolicy()

        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertFalse(AppSupport.defaults.bool(forKey: RenameUpgrade.pendingKey))
    }

    /// macOS refuses to unregister an item that is not registered, which is the state an
    /// unfinished move leaves.
    func testTurningAutomationOffForgetsItWhenThereIsNothingToUnregister() async throws {
        for record in try ScheduleStore().read() {
            _ = try ScheduleStore().remove(label: record.label)
        }
        AppSupport.defaults.set(true, forKey: RenameUpgrade.pendingKey)
        addTeardownBlock { AppSupport.defaults.removeObject(forKey: RenameUpgrade.pendingKey) }

        await makeStore(registrar: UnregisteredRegistrar()).applyAutomationPolicy()

        XCTAssertFalse(AppSupport.defaults.bool(forKey: RenameUpgrade.pendingKey))
    }

    /// The apply is a registration step like the hand-over: an item the user turned off in
    /// Login Items is not registered over, at launch or on any policy change, and the pass the
    /// call ends with reports it.
    func testApplyingThePolicyOverAnItemDisabledInLoginItemsDoesNotRegister() async throws {
        let registrar = StubTickerRegistrar(status: .requiresApproval)
        let store = makeStore(registrar: registrar)

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(registrar.status, .requiresApproval)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertNotNil(stampedDay)
    }

    /// The guard reads the status next to `register()`, not the pass's earlier read: the user
    /// turns the item off between the two.
    func testAnItemTurnedOffAfterThePassReadItIsNotRegisteredOver() async throws {
        let registrar = FlippingRegistrar()
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()
        try await settle(store)

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "a real off, reported by the next pass")
        XCTAssertNotNil(stampedDay)
    }

    // MARK: - A pass that finds the item unregistered registers it first

    private var today: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// The screens ask whether this workspace has a schedule that can run, and a hand-built
    /// one covers it with no automation policy.
    func testAPassCountsTheWorkspacesOwnRunnableSchedule() async throws {
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))

        await store.refreshAutomationHealth()
        XCTAssertFalse(AutomationHealthModel.shared.scheduleCovered, "the one stored is off")

        let on = dailyScheduleFiringAtTen(profile: "alpha")
        _ = try ScheduleStore().upsert(XCTUnwrap(ScheduleRecord(schedule: on)))
        await store.refreshAutomationHealth()
        XCTAssertTrue(AutomationHealthModel.shared.scheduleCovered)
    }

    /// Nothing is scheduled, so an unregistered item is the right state.
    private func scheduleNothing() throws { try ScheduleStore().save([]) }

    /// The policy alone wants the item: a screen wrote it and its apply has not run.
    private func writeManagedPolicy() {
        var policy = AutomationPolicy()
        policy.isManaged = true
        AppSupport.defaults.set(policy.serialize(), forKey: AutomationPolicy.storageKey)
    }

    private var issueKinds: [AutomationHealthIssue.Kind] {
        AutomationHealthModel.shared.issues.map(\.kind)
    }

    func testAPassThatFindsTheItemUnregisteredRegistersItAndSendsNoCard() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        let pass = Task { @MainActor in await store.refreshAutomationHealth() }
        try await waitUntil { gate.hasStarted }

        XCTAssertEqual(issueKinds, [.tickerDisabled], "the banner shows what the pass read")
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
        gate.release()
        await pass.value
        try await waitUntil { AutomationHealthModel.shared.issues.isEmpty }

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.status, .enabled)
        XCTAssertEqual(issueKinds, [], "cleared by the pass the registration ends with")
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
        XCTAssertNil(stampedDay)
    }

    /// The user's own choice is not undone, and it is a real "off": card and banner together.
    func testAnItemDisabledInLoginItemsIsReportedWithoutRegistering() async throws {
        let registrar = StubTickerRegistrar(status: .requiresApproval)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(issueKinds, [.tickerDisabled])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertNotNil(stampedDay)
    }

    func testARegistrationThatThrowsIsReportedOnceAfterTheAttempt() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        registrar.registerError = NSError(domain: "SMAppService", code: 1)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()
        try await settle(store)

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(issueKinds, [.tickerDisabled])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertNotNil(stampedDay)
    }

    func testLaterPassesOverAnItemDisabledInLoginItemsAreQuiet() async throws {
        let registrar = StubTickerRegistrar(status: .requiresApproval)
        let store = makeStore(registrar: registrar)
        for _ in 0..<4 { await store.refreshAutomationHealth() }

        XCTAssertEqual(WebhookCapture.posted.count, 1, "one card a day")
        XCTAssertEqual(registrar.registerCalls, 0)
    }

    func testLaterPassesAfterAFailedRegistrationAreQuiet() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        registrar.registerError = NSError(domain: "SMAppService", code: 1)
        let store = makeStore(registrar: registrar)
        for _ in 0..<4 { await store.refreshAutomationHealth() }
        try await settle(store)

        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertEqual(registrar.registerCalls, 1, "acted on once; the next passes do not retry")
    }

    func testAnItemTheUserTurnsOffAfterRegistrationIsReportedNotRegisteredAgain() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        await store.applyAutomationPolicy()
        XCTAssertEqual(registrar.status, .enabled)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)

        registrar.status = .requiresApproval
        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 1, "the apply's own call only")
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    func testAnUnregisteredItemNothingWantsIsNotAFault() async throws {
        try scheduleNothing()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// A dev build with no bundled agent: registration does not apply there.
    func testAnUnavailableItemIsNeitherReportedNorRegistered() async throws {
        let registrar = StubTickerRegistrar(status: .unavailable)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The older pass's answer is dropped, so only the newer one starts a registration.
    func testTwoPassesAtOnceRegisterTheItemOnce() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)

        let first = Task { @MainActor in await store.refreshAutomationHealth() }
        let second = Task { @MainActor in await store.refreshAutomationHealth() }
        await first.value
        await second.value
        try await settle(store)

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The hand-over comes before the webhook's own guards: a workspace that sends nothing
    /// still gets its item registered.
    func testTheItemIsRegisteredInAWorkspaceWithNoWebhook() async throws {
        try "".write(to: workspace.appendingPathComponent("config.yaml"),
                     atomically: true, encoding: .utf8)
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()
        try await settle(store)

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The two cards claim their own day (d9786078 pinned one shared stamp as a limit): an
    /// overdue digest earlier today does not keep a real off back, and the off card's stamp
    /// leaves the digest's untouched.
    func testARealOffIsSentOnADayAnOverdueDigestAlreadyClaimed() async throws {
        DayMarker(name: "overdue-notify").stamp(day: today, in: workspace)
        let registrar = StubTickerRegistrar(status: .requiresApproval)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()

        XCTAssertEqual(issueKinds, [.tickerDisabled])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertEqual(stampedDay, today)
        XCTAssertEqual(registrar.registerCalls, 0)
    }

    /// The other way round: the digest is not kept back by the off card's day.
    func testAnOverdueDigestIsSentOnADayTheOffCardAlreadyWent() async throws {
        DayMarker(name: "ticker-off-notify").stamp(day: today, in: workspace)
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]

        await store.refreshAutomationHealth(now: .overdueTestNow())

        XCTAssertEqual(issueKinds, [.overdue])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertEqual(DayMarker(name: "overdue-notify").lastStampedDay(in: workspace), today)
    }

    /// A screen wrote the policy and its debounced apply was cancelled: no call ever runs.
    func testAPolicyWrittenWithNoApplyAfterItIsRegisteredByThePass() async throws {
        try scheduleNothing()
        writeManagedPolicy()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)

        await store.refreshAutomationHealth()
        try await settle(store)

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// What an apply acted on is what the next pass compares, not the policy as it stands
    /// when the call answers: this one unregistered, and the policy turned on meanwhile.
    func testAPolicyThatTurnsOnDuringAnApplyIsRegisteredByTheNextPass() async throws {
        try scheduleNothing()
        let gate = RegistrationGate()
        let registrar = UnregisterGateRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { gate.hasStarted }
        writeManagedPolicy()
        gate.release()
        await applying.value
        try await settle(store)

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.status, .enabled)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    func testADemoSessionRegistersNothing() async throws {
        writeManagedPolicy()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        store.demoMode = true

        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    func testLeavingDemoModeWithAutomationOnRegistersTheItem() async throws {
        let defaults = AppSupport.defaults
        let savedForced = defaults.object(forKey: WorkspaceStore.forceDemoModeKey)
        addTeardownBlock { defaults.set(savedForced, forKey: WorkspaceStore.forceDemoModeKey) }
        writeManagedPolicy()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        store.demoMode = true

        store.setDemoMode(false)
        try await waitUntil {
            registrar.registerCalls == 1 && AutomationHealthModel.shared.issues.isEmpty
        }

        XCTAssertFalse(store.demoMode)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
        XCTAssertNil(stampedDay)
    }

    /// The hold is only for the missing registration: a schedule that is overdue while the item
    /// is enabled goes out on the pass that finds it, with nothing applied yet.
    func testAnOverdueScheduleIsReportedWhileNothingHasBeenApplied() async throws {
        let registrar = StubTickerRegistrar(status: .enabled)
        let store = makeStore(registrar: registrar)
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]

        await store.refreshAutomationHealth(now: .overdueTestNow())

        XCTAssertEqual(issueKinds, [.overdue])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertEqual(registrar.registerCalls, 0)
    }

    /// The next launch is a new store: what the last one acted on is not remembered, because
    /// an update can drop the registration.
    func testANewStoreStartsWithNothingActedOn() async throws {
        let first = StubTickerRegistrar(status: .notRegistered)
        await makeStore(registrar: first).applyAutomationPolicy()
        XCTAssertEqual(first.registerCalls, 1)

        let second = StubTickerRegistrar(status: .notRegistered)
        let secondStore = makeStore(registrar: second)
        await secondStore.refreshAutomationHealth()
        try await settle(secondStore)

        XCTAssertEqual(second.registerCalls, 1)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The hand-over ends the pass that started it: the one that follows the registration
    /// reads the data freshness, so it is read once, not twice.
    func testAHandedOverPassReadsDataFreshnessOnce() async throws {
        let store = makeStore(registrar: StubTickerRegistrar(status: .notRegistered))
        let before = store.freshnessRequests

        await store.refreshAutomationHealth()
        try await waitUntil { store.policyOperationsInFlight == 0 && store.appliedWantsTicker }
        try await waitUntil { store.freshnessRequests > before }
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(store.freshnessRequests - before, 1)
    }

    // MARK: - One registration at a time, and a pass never waits for one

    /// The periodic re-check awaits each pass before it collects and remediates: a pass that
    /// waited for a registration that never answers would stop that loop with it. The pass
    /// starts the registration and returns; a later pass past the hold limit still reports the
    /// item and sends the alert, and starts no second registration.
    func testAPassReturnsWhileTheRegistrationItStartedNeverAnswers() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { gate.release() }
        let returned = Flag()
        let pass = Task { @MainActor in
            await store.refreshAutomationHealth()
            returned.set()
        }
        try await waitUntil { gate.hasStarted }
        try await waitUntil { returned.isSet }

        XCTAssertTrue(WebhookCapture.posted.isEmpty, "inside the limit the card is held")
        store.policyOperationHoldLimit = 0
        await store.refreshAutomationHealth()
        XCTAssertEqual(WebhookCapture.posted.count, 1, "past it, the item that is off is reported")
        XCTAssertNotNil(stampedDay)
        XCTAssertEqual(registrar.registerCalls, 1)

        gate.release()
        await pass.value
        try await waitUntil { AutomationHealthModel.shared.issues.isEmpty }
        XCTAssertEqual(registrar.registerCalls, 1)
    }

    /// A hand-over still registering and an apply that finds nothing wants the item: the
    /// unregistration waits for the registration, so the item ends as the apply left it.
    func testRegistrationAndUnregistrationNeverOverlap() async throws {
        let gate = RegistrationGate()
        let registrar = ExclusiveRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { gate.release() }
        let pass = Task { @MainActor in await store.refreshAutomationHealth() }
        try await waitUntil { gate.hasStarted }
        try scheduleNothing()
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(registrar.unregisterCalls, 0, "waits for the registration to answer")
        XCTAssertEqual(registrar.mostAtOnce, 1)

        gate.release()
        await pass.value
        await applying.value
        try await waitUntil { registrar.unregisterCalls == 1 }
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.mostAtOnce, 1)
        XCTAssertEqual(registrar.status, .notRegistered)
    }

    /// The pass its own reload started made the awaited one the older request: it read for
    /// nothing and returned before anything was published.
    func testApplyingThePolicyRunsOneHealthPassAndPublishesIt() async throws {
        let store = makeStore(registrar: StubTickerRegistrar())
        let before = store.healthRequests

        await store.applyAutomationPolicy()

        XCTAssertEqual(AutomationHealthModel.shared.evaluatedProfile, "alpha",
                       "published by the time the call returns")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.healthRequests - before, 1)
    }

    /// The reload lands on another workspace when the open one is gone: its own refresh of the
    /// health strip is the second pass here.
    func testApplyingThePolicyAfterTheOpenWorkspaceVanishedRunsOneHealthPass() async throws {
        let store = makeStore(registrar: StubTickerRegistrar())
        store.profile = "gone"
        let before = store.healthRequests

        await store.applyAutomationPolicy()

        XCTAssertEqual(store.profile, "alpha")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.healthRequests - before, 1)
    }

    /// Everything else that reloads keeps the pass that dates the schedule rows again.
    func testAReloadOnItsOwnStillStartsAHealthPass() async throws {
        let store = makeStore(registrar: StubTickerRegistrar())
        let before = store.healthRequests

        store.reloadFromDisk()
        try await waitUntil { store.healthRequests - before == 1 }
    }

    // MARK: - A step decides at the write; the apply's wait has a limit

    /// Puts a first step in the queue that the next registration step must wait behind, so a
    /// test can change the policy while that step is queued. `release` lets it go.
    private func holdTheQueue(_ store: WorkspaceStore) -> (task: Task<Void, Never>, release: Flag) {
        let release = Flag()
        let task = Task {
            while !release.isSet { try? await Task.sleep(for: .milliseconds(10)) }
        }
        store.tickerQueue = task
        addTeardownBlock { release.set() }
        return (task, release)
    }

    /// A hand-over queued behind slow work reads the policy when it runs: a policy turned off
    /// meanwhile is not registered over, and the item it never registered is not unregistered.
    func testAHandOverQueuedBehindSlowWorkSkipsARegistrationTheNewPolicyDoesNotWant() async throws {
        try scheduleNothing()
        writeManagedPolicy()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        let held = holdTheQueue(store)

        await store.refreshAutomationHealth()
        XCTAssertEqual(store.policyOperationsInFlight, 1, "the pass handed over")
        AppSupport.defaults.removeObject(forKey: AutomationPolicy.storageKey)
        held.release.set()
        try await waitUntil { store.policyOperationsInFlight == 0 }
        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertFalse(store.appliedWantsTicker, "nothing acted")
        XCTAssertEqual(issueKinds, [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// A directory where `schedules.json` should be: the store exists and cannot be read.
    private func makeScheduleStoreUnreadable() throws {
        let url = ScheduleStore().url
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    }

    /// A store that cannot be read does not say that no hand-built schedule wants the item: the
    /// apply leaves it registered, and counts as no registration step.
    func testAnApplyWithAnUnreadableScheduleStoreLeavesTheBackgroundItemAlone() async throws {
        let registrar = StubTickerRegistrar(status: .enabled)
        let store = makeStore(registrar: registrar)
        try makeScheduleStoreUnreadable()

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(registrar.status, .enabled)
        XCTAssertFalse(store.appliedWantsTicker, "no step was taken")
    }

    /// An upgrade whose store is unreadable at launch, with the item already registered: the
    /// launch pass neither unregisters it nor reports it off, and the tick runs managed
    /// schedules only (`RunTickTests`).
    func testALaunchPassWithAnUnreadableStoreAndARegisteredItemChangesNothing() async throws {
        let registrar = StubTickerRegistrar(status: .enabled)
        let store = makeStore(registrar: registrar)
        try makeScheduleStoreUnreadable()

        await store.applyAutomationPolicy()
        await store.refreshAutomationHealth()

        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(registrar.status, .enabled)
    }

    /// The policy alone wants the item, so a hand-built list nobody could read changes nothing:
    /// the apply registers it all the same.
    func testAManagedPolicyRegistersTheItemWhateverAnUnreadableStoreHolds() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        writeManagedPolicy()
        try makeScheduleStoreUnreadable()

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.unregisterCalls, 0)
    }

    /// A file that does not decode is also not "no schedules": the apply leaves the item
    /// registered and the file where it is (a writer moves it aside, a reader never does).
    func testAnApplyWithACorruptScheduleStoreLeavesTheItemAndTheFileAlone() async throws {
        let registrar = StubTickerRegistrar(status: .enabled)
        let store = makeStore(registrar: registrar)
        let url = ScheduleStore().url
        try Data("not json".utf8).write(to: url)

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8), "not moved aside")
    }

    /// A list that is not valid data and a replacement the store refuses (over the limit): the
    /// refusal leaves the file in place, so the apply still reads the list as unknown and keeps
    /// the item. A file moved aside before the refusal reads as no schedules, and with no managed
    /// policy the apply then unregisters the item.
    func testARefusedWriteOverACorruptScheduleStoreLeavesTheItemRegistered() async throws {
        let registrar = StubTickerRegistrar(status: .enabled)
        let store = makeStore(registrar: registrar)
        let url = ScheduleStore().url
        try Data("not json".utf8).write(to: url)
        let huge = try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: String(repeating: "x", count: ScheduleStore.readLimit), profile: "alpha",
            schedule: "Daily 06:20", cadence: "daily", mode: .jamfCLIFull, next: "—", last: "—",
            lastStatus: .ok, artifacts: [], enabled: true, tiers: [.refresh, .scan])))
        XCTAssertThrowsError(try ScheduleStore().upsert(huge))
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8), "still in place")
        XCTAssertNil(ScheduleStore().readLogged(), "unknown, not an empty list")

        await store.applyAutomationPolicy()

        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertEqual(registrar.registerCalls, 0)
    }

    /// What the screens read: the pass publishes why the list could not be read, and clears it
    /// once the file reads again.
    func testAHealthPassPublishesAndClearsWhyTheScheduleListCouldNotBeRead() async throws {
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        let model = AutomationHealthModel.shared
        let url = ScheduleStore().url
        let saved = try? Data(contentsOf: url)
        try makeScheduleStoreUnreadable()
        model.scheduleStoreUnreadable = nil

        await store.refreshAutomationHealth()
        XCTAssertEqual(
            model.scheduleStoreUnreadable,
            "schedules.json is not a regular file, so it was not read. "
                + "Restore a copy of the file.")
        XCTAssertNil(model.scheduleCoveredIfKnown)

        try FileManager.default.removeItem(at: url)
        if let saved { try saved.write(to: url) }
        await store.refreshAutomationHealth()
        XCTAssertNil(model.scheduleStoreUnreadable)
        XCTAssertNotNil(model.scheduleCoveredIfKnown)
    }

    /// A guard for the one above: the step that could not decide is not a step taken, so once
    /// the file reads again the hand-over registers an item that is wanted and unregistered.
    func testAnItemLeftAloneForAnUnreadableStoreIsRegisteredOnceItReads() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        let url = ScheduleStore().url
        let saved = try Data(contentsOf: url)
        try makeScheduleStoreUnreadable()
        await store.applyAutomationPolicy()
        XCTAssertEqual(registrar.registerCalls, 0)

        try FileManager.default.removeItem(at: url)
        try saved.write(to: url)
        await store.refreshAutomationHealth()

        try await waitUntil { registrar.registerCalls == 1 }
    }

    /// The apply is the same kind of step: it used to decide before it joined the queue.
    func testAnApplyQueuedBehindSlowWorkActsOnThePolicyAsItIsWhenItRuns() async throws {
        try scheduleNothing()
        writeManagedPolicy()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        let held = holdTheQueue(store)

        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { store.tickerQueue != held.task }
        AppSupport.defaults.removeObject(forKey: AutomationPolicy.storageKey)
        held.release.set()
        await applying.value

        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertEqual(registrar.unregisterCalls, 1, "turned off while it waited")
        XCTAssertEqual(registrar.status, .notRegistered)
        XCTAssertFalse(store.appliedWantsTicker)
    }

    /// A registration that does not answer stops holding the apply that asked for it. The
    /// operation stays counted until the step ends, so the apply's own pass hands nothing over,
    /// and the pass past the limit reports the item that is off.
    func testAnApplyStopsWaitingForARegistrationThatDoesNotAnswer() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { gate.release() }
        store.policyOperationHoldLimit = 0.3
        let before = store.healthRequests
        let returned = Flag()
        let applying = Task { @MainActor in
            await store.applyAutomationPolicy()
            returned.set()
        }
        try await waitUntil { returned.isSet }

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(store.policyOperationsInFlight, 1, "the registration is still out")
        XCTAssertEqual(WebhookCapture.posted.count, 1, "reported once past the limit")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.healthRequests - before, 1, "one pass, and no hand-over after it")

        gate.release()
        try await waitUntil { store.policyOperationsInFlight == 0 }
        try await waitUntil { AutomationHealthModel.shared.issues.isEmpty }
        XCTAssertEqual(registrar.registerCalls, 1)
        await applying.value
    }

    /// The hold on the "Automation is off" card is for the registration, not the legacy import
    /// before it: a slow import must not use the limit up and let a pass send the card while the
    /// registration is still out.
    func testASlowImportDoesNotUseUpTheHoldOnTheCard() async throws {
        let importGate = RegistrationGate()
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { importGate.release(); gate.release() }
        store.importLegacySchedules = { importGate.holdHere() }
        // Long enough that a pass on a busy machine still falls inside the hold, short enough to
        // be used up by the import.
        store.policyOperationHoldLimit = 2
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { importGate.hasStarted }
        try await Task.sleep(for: .milliseconds(2300))
        importGate.release()
        try await waitUntil { gate.hasStarted }

        await store.refreshAutomationHealth()

        XCTAssertEqual(store.policyOperationsInFlight, 1, "the registration is still out")
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "the card waits for the registration")
        gate.release()
        await applying.value
    }

    /// The limit is read when the wait starts: a test or a later change that sets it to 0 does
    /// not end a wait that began with 30 seconds.
    func testTheWaitKeepsTheLimitItStartedWith() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { gate.release() }
        store.policyOperationHoldLimit = 30
        let returned = Flag()
        let applying = Task { @MainActor in
            await store.applyAutomationPolicy()
            returned.set()
        }
        try await waitUntil { gate.hasStarted }
        store.policyOperationHoldLimit = 0
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(returned.isSet)

        gate.release()
        await applying.value
    }

    /// A removal queued behind the stalled registration is not lost: it runs when the call
    /// answers, never beside it.
    func testARemovalQueuedBehindAStalledRegistrationRunsWhenItAnswers() async throws {
        let gate = RegistrationGate()
        let registrar = ExclusiveRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { gate.release() }
        store.policyOperationHoldLimit = 0.3

        await store.applyAutomationPolicy()
        XCTAssertEqual(registrar.registerCalls, 1)
        try scheduleNothing()
        await store.applyAutomationPolicy()
        XCTAssertEqual(registrar.unregisterCalls, 0, "waits for the registration to answer")

        gate.release()
        try await waitUntil {
            registrar.unregisterCalls == 1 && store.policyOperationsInFlight == 0
        }
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.mostAtOnce, 1)
        XCTAssertEqual(registrar.status, .notRegistered)
        XCTAssertFalse(store.appliedWantsTicker)
    }

    /// The settings screen cancels an apply when the policy is edited again. The wait ends with
    /// the cancellation; the registration it asked for still finishes and is published.
    func testACancelledApplyReturnsAndItsRegistrationStillFinishes() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        addTeardownBlock { gate.release() }
        let returned = Flag()
        let applying = Task { @MainActor in
            await store.applyAutomationPolicy()
            returned.set()
        }
        try await waitUntil { gate.hasStarted }
        applying.cancel()
        try await waitUntil { returned.isSet }
        XCTAssertEqual(store.policyOperationsInFlight, 1)

        gate.release()
        try await waitUntil { store.policyOperationsInFlight == 0 && store.appliedWantsTicker }
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.status, .enabled)
    }

    /// The foreground and periodic checks remediate on what the pass left published: a pass
    /// that hands over has read the freshness by the time it returns.
    func testAHandedOverPassPublishesFreshnessBeforeItReturns() async throws {
        try scheduleNothing()
        writeManagedPolicy()
        try StateFileStore(directory: WorkspacePaths.stateDir(for: "alpha"))
            .record(.landed, report: "overview", at: Date())
        let store = makeStore(registrar: StubTickerRegistrar(status: .notRegistered))
        AutomationHealthModel.shared.freshnessIssues = []
        addTeardownBlock { AutomationHealthModel.shared.freshnessIssues = [] }

        await store.refreshAutomationHealth()
        XCTAssertFalse(AutomationHealthModel.shared.freshnessIssues.isEmpty)

        let attempted = await store.remediateStaleDataIfNeeded { _, _, _ in }
        XCTAssertTrue(attempted, "the remediation that follows the pass acts on a fresh result")
    }

    /// The foreground and periodic checks remediate on what is published, and the pass that
    /// overtook this one has not published its own freshness when this call returns, so the call
    /// reads it itself.
    func testAnOvertakenPassStillReadsFreshnessBeforeItReturns() async throws {
        try StateFileStore(directory: WorkspacePaths.stateDir(for: "alpha"))
            .record(.landed, report: "overview", at: Date())
        let gate = RegistrationGate()
        let store = makeStore(registrar: StatusGateRegistrar(gate: gate))
        AutomationHealthModel.shared.freshnessIssues = []
        addTeardownBlock { AutomationHealthModel.shared.freshnessIssues = [] }
        let pass = Task { @MainActor in await store.refreshAutomationHealth() }
        try await waitUntil { gate.hasStarted }
        store.healthRequests += 1
        gate.release()

        await pass.value

        XCTAssertFalse(AutomationHealthModel.shared.freshnessIssues.isEmpty)
    }

    /// The pass that follows a registration reads the clock again: the first pass's value is
    /// from before the registration, and here a day nobody has reached.
    func testTheCheckAfterAHandOverTakesAFreshClock() async throws {
        let registrar = StubTickerRegistrar(status: .notRegistered)
        let store = makeStore(registrar: registrar)
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]
        let before = store.healthRequests

        await store.refreshAutomationHealth(now: .overdueTestNow())
        try await waitUntil { store.healthRequests - before >= 2 }
        try await waitUntil { store.policyOperationsInFlight == 0 }
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(issueKinds, [], "not overdue at the real time")
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The hold is for the one card an in-flight registration can still change. An overdue
    /// digest does not depend on it and goes out at once.
    func testAnOverdueDigestIsNotHeldByARegistrationInFlight() async throws {
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        store.schedules = [dailyScheduleFiringAtTen(profile: "alpha")]
        store.policyOperationsInFlight = 1
        store.policyOperationsSince = Date()

        await store.refreshAutomationHealth(now: .overdueTestNow())

        XCTAssertEqual(issueKinds, [.overdue])
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// A Login Items service that never answers the status read. `applyAutomationPolicy` stops
    /// waiting for its registration step after the hold limit, and the pass it ends with reads
    /// the status too: that read has its own limit, so the call returns, publishes nothing
    /// from a read that did not happen, and sends no "Automation is off" card for an item it
    /// could not read.
    func testApplyReturnsWhenTheStatusReadNeverAnswers() async throws {
        let registrar = NeverAnsweringRegistrar(holdsStatus: true)
        addTeardownBlock { registrar.release() }
        let store = makeStore(registrar: registrar)
        store.policyOperationHoldLimit = 0.3
        store.loginItemsReadLimit = 0.3
        let began = ContinuousClock.now

        await store.applyAutomationPolicy()

        XCTAssertLessThan(began.duration(to: .now), .seconds(LoginItemsCall.limit - 5), "the read is bounded")
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "an item that was not read is not off")
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])
        XCTAssertEqual(store.tickerStatus, .unavailable, "no status was read, none is published")
        XCTAssertNil(AutomationHealthModel.shared.evaluatedProfile)
        // The step the apply stopped waiting for finishes once the service answers, and its
        // follow-up pass lands before the next test starts.
        registrar.release()
        try await settle(store)
    }

    /// A pass that got no status answer leaves what an earlier pass published as it was: it
    /// reports neither an item that is off nor one that is on.
    func testAPassWithNoStatusAnswerLeavesWhatWasPublished() async throws {
        let hung = NeverAnsweringRegistrar(holdsStatus: true)
        addTeardownBlock { hung.release() }
        let store = makeStore(registrar: hung)
        store.loginItemsReadLimit = 0.3
        store.tickerStatus = .enabled
        AutomationHealthModel.shared.evaluatedProfile = "alpha"

        await store.refreshAutomationHealth()

        XCTAssertEqual(store.tickerStatus, .enabled)
        XCTAssertEqual(AutomationHealthModel.shared.evaluatedProfile, "alpha")
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The data freshness is a file read that needs no status: a pass with no answer still
    /// reads it for the checks that act on it, unless its caller reads it itself.
    func testAPassWithNoStatusAnswerReadsFreshnessOnlyWhenAsked() async throws {
        try StateFileStore(directory: WorkspacePaths.stateDir(for: "alpha"))
            .record(.landed, report: "overview", at: Date())
        let hung = NeverAnsweringRegistrar(holdsStatus: true)
        addTeardownBlock { hung.release() }
        let store = makeStore(registrar: hung)
        store.loginItemsReadLimit = 0.3
        AutomationHealthModel.shared.freshnessIssues = []
        addTeardownBlock { AutomationHealthModel.shared.freshnessIssues = [] }

        await store.refreshAutomationHealth(readsFreshness: false)
        XCTAssertTrue(AutomationHealthModel.shared.freshnessIssues.isEmpty)

        await store.refreshAutomationHealth()
        XCTAssertFalse(AutomationHealthModel.shared.freshnessIssues.isEmpty)
    }

    /// A read that never answered does not stop the next pass on the same store, and the late
    /// no-answer of the first does not undo what the second published.
    func testAPassAfterAnUnansweredReadPublishesTheStatusItReads() async throws {
        let registrar = FirstStatusReadHangsRegistrar()
        addTeardownBlock { registrar.release() }
        let store = makeStore(registrar: registrar)
        store.loginItemsReadLimit = 0.3
        let first = Task { @MainActor in await store.refreshAutomationHealth() }
        try await waitUntil { registrar.reads == 1 }

        await store.refreshAutomationHealth()
        XCTAssertEqual(store.tickerStatus, .enabled)

        await first.value
        XCTAssertEqual(store.tickerStatus, .enabled, "the first pass's no-answer is not a status")
    }

    /// The same read, on a pass of its own (the launch, the foreground and the periodic checks
    /// all start one): it ends, and a status that answers is published as before.
    func testAHealthPassEndsOnAStatusThatNeverAnswersAndReadsOneThatDoes() async throws {
        let hung = NeverAnsweringRegistrar(holdsStatus: true)
        addTeardownBlock { hung.release() }
        let store = makeStore(registrar: hung)
        store.loginItemsReadLimit = 0.3
        let began = ContinuousClock.now
        await store.refreshAutomationHealth()
        XCTAssertLessThan(began.duration(to: .now), .seconds(LoginItemsCall.limit - 5))

        let answering = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        await answering.refreshAutomationHealth()
        XCTAssertEqual(answering.tickerStatus, .enabled)
    }

    /// Setup tells the operator to allow the item in Login Items when it reads as not
    /// registered. While the registration step it queued is still running (the apply stopped
    /// waiting for it) that read is not its answer: the step may enable the item, and the
    /// health banner reports where it ends.
    func testSetupDoesNotAskForLoginItemsWhileTheRegistrationIsPending() async throws {
        let gate = RegistrationGate()
        let registrar = SettlingRegistrar(gate: gate)
        let store = makeStore(registrar: registrar)
        store.policyOperationHoldLimit = 0.3
        await store.applyAutomationPolicy()
        XCTAssertEqual(store.tickerStatus, .notRegistered, "the read answered, the step has not")

        store.warnIfTickerNeedsApproval()

        XCTAssertNil(store.toast, "no advice while the step may still enable the item")
        gate.release()
        try await waitUntil { store.policyOperationsInFlight == 0 }
    }

    /// With nothing pending, an item the operator turned off in Login Items still gets the toast.
    func testSetupStillAsksForLoginItemsWhenTheItemIsOffAndNothingIsPending() async throws {
        let store = makeStore(registrar: StubTickerRegistrar(status: .requiresApproval))
        await store.applyAutomationPolicy()
        XCTAssertEqual(store.policyOperationsInFlight, 0)

        store.warnIfTickerNeedsApproval()

        XCTAssertEqual(store.toast?.style, .warning)
        let message = try XCTUnwrap(store.toast?.message)
        // The old name is written out: Login Items keeps the name its record was made with.
        XCTAssertTrue(message.contains(
            "for \(ProductName.display) (Login Items may list it as JamfReports)"), message)
    }

    /// The webhook card's "Automation" fact names both the same way.
    func testTheDisabledItemFactNamesBothNames() throws {
        let issue = AutomationHealthIssue(
            label: AutomationHealth.tickerLabel, displayName: "d", kind: .tickerDisabled,
            isMulti: true, profile: "", expectedFire: nil, lastRunFinishedAt: nil)
        let fact = try XCTUnwrap(WorkspaceStore.overdueFacts(
            detail: .full, profile: "p", overdue: [issue]).first)
        XCTAssertEqual(fact.label, "Automation")
        XCTAssertTrue(fact.value.hasPrefix("\(ProductName.display) is not allowed"), fact.value)
        XCTAssertTrue(fact.value.contains("(Login Items may list it as JamfReports)"), fact.value)
    }

    /// The window warns only once it has watched: the first pass starts the watch, and a pass
    /// ten awake minutes later says it, without the "Automation is off" card.
    func testAPassSaysRunsAreNotStartingOnlyAfterTheWatchAndSendsNoCard() async throws {
        let defaults = AppSupport.defaults
        let registered = defaults.object(forKey: TickerWakeCheck.registeredKey)
        defaults.removeObject(forKey: TickerWakeCheck.registeredKey)
        addTeardownBlock { @MainActor in
            defaults.set(registered, forKey: TickerWakeCheck.registeredKey)
            AutomationHealthModel.shared.tickerWatch = TickerSilenceWatch()
            AutomationHealthModel.shared.tickerLook?.cancel()
            AutomationHealthModel.shared.tickerLook = nil
        }
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3_600)],
            ofItemAtPath: ScheduleStore.defaultURL.path)
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        AutomationHealthModel.shared.tickerWatch = TickerSilenceWatch()

        await store.refreshAutomationHealth()
        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])

        var watched = TickerSilenceWatch()
        _ = watched.observe(
            .silent, newest: nil, awake: SuspendingClock().now.advanced(by: .seconds(-700)),
            wall: ContinuousClock().now.advanced(by: .seconds(-700)))
        AutomationHealthModel.shared.tickerWatch = watched
        await store.refreshAutomationHealth()

        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [.tickerSilent])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// A turned-off item has one issue, whatever its record says.
    func testATurnedOffItemGetsNoSecondIssueFromAnUnreadableRecord() async throws {
        let state = TickState.defaultURL
        try Data("not a state file".utf8).write(to: state)
        addTeardownBlock { try? FileManager.default.removeItem(at: state) }
        let store = makeStore(registrar: StubTickerRegistrar(status: .requiresApproval))

        await store.refreshAutomationHealth()

        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [.tickerDisabled])
    }

    private var queuedPassWasCancelled: Bool?

    /// The pass a queued look runs may queue the next look, which cancels the first: the pass
    /// must not be cancelled with it, or what it is sending is.
    func testAPassAQueuedLookRunsMayQueueTheNextLook() async throws {
        let model = AutomationHealthModel.shared
        addTeardownBlock { @MainActor in
            model.tickerLook?.cancel()
            model.tickerLook = nil
        }
        model.queueTickerLook(after: .zero) { [weak self] in
            model.queueTickerLook(after: .seconds(600)) {}
            self?.queuedPassWasCancelled = Task.isCancelled
        }
        try await waitUntil { queuedPassWasCancelled != nil }
        XCTAssertEqual(queuedPassWasCancelled, false)
    }

    func testApplyingAPolicyNotesTheRegistrationTime() async throws {
        let defaults = AppSupport.defaults
        let saved = defaults.object(forKey: TickerWakeCheck.registeredKey)
        addTeardownBlock { @MainActor in
            defaults.set(saved, forKey: TickerWakeCheck.registeredKey)
        }
        defaults.removeObject(forKey: TickerWakeCheck.registeredKey)
        let store = makeStore(registrar: StubTickerRegistrar(status: .notRegistered))
        writeManagedPolicy()

        await store.applyAutomationPolicy()

        XCTAssertNotNil(TickerWakeCheck.registeredAt())
    }

    /// An upgrade launch registers the item and reads quiet, and the next timed pass is half an
    /// hour off: a look is queued all the same.
    func testTheFirstPassQueuesALookEvenWhenItReadsQuiet() async throws {
        let defaults = AppSupport.defaults
        let registered = defaults.object(forKey: TickerWakeCheck.registeredKey)
        defaults.set(Date(), forKey: TickerWakeCheck.registeredKey)
        addTeardownBlock { @MainActor in
            defaults.set(registered, forKey: TickerWakeCheck.registeredKey)
            AutomationHealthModel.shared.tickerWatch = TickerSilenceWatch()
            AutomationHealthModel.shared.tickerLook?.cancel()
            AutomationHealthModel.shared.tickerLook = nil
        }
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3_600)],
            ofItemAtPath: ScheduleStore.defaultURL.path)
        let store = makeStore(registrar: StubTickerRegistrar(status: .enabled))
        AutomationHealthModel.shared.tickerWatch = TickerSilenceWatch()
        AutomationHealthModel.shared.tickerLook = nil

        await store.refreshAutomationHealth()

        XCTAssertEqual(AutomationHealthModel.shared.issues.map(\.kind), [])
        XCTAssertNotNil(AutomationHealthModel.shared.tickerLook)
    }
}

/// Holds `register()` at a known point until the test lets it go.
private final class RegistrationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var open = false

    var hasStarted: Bool { lock.withLock { started } }

    func release() { lock.withLock { open = true } }

    func holdHere() {
        lock.withLock { started = true }
        // Bounded: a test that failed before it opened the gate must not leave this thread here.
        let end = Date().addingTimeInterval(30)
        while Date() < end, !lock.withLock({ open }) { Thread.sleep(forTimeInterval: 0.01) }
    }
}

/// Reads as not registered until `register()` has finished, which waits at the gate.
private final class SettlingRegistrar: TickerRegistrar, @unchecked Sendable {
    private let gate: RegistrationGate
    private let lock = NSLock()
    private var current: TickerStatus = .notRegistered
    private var registers = 0

    init(gate: RegistrationGate) { self.gate = gate }

    var status: TickerStatus { lock.withLock { current } }
    var registerCalls: Int { lock.withLock { registers } }

    func register() throws {
        lock.withLock { registers += 1 }
        gate.holdHere()
        lock.withLock { current = .enabled }
    }

    func unregister() throws {}
    func openLoginItems() {}
}

/// Reads as enabled once the gate lets the status read go.
private final class StatusGateRegistrar: TickerRegistrar, @unchecked Sendable {
    private let gate: RegistrationGate

    init(gate: RegistrationGate) { self.gate = gate }

    var status: TickerStatus {
        gate.holdHere()
        return .enabled
    }

    func register() throws {}
    func unregister() throws {}
    func openLoginItems() {}
}

/// Reads as enabled; `unregister()` waits at the gate and `register()` answers at once.
private final class UnregisterGateRegistrar: TickerRegistrar, @unchecked Sendable {
    private let gate: RegistrationGate
    private let lock = NSLock()
    private var current: TickerStatus = .enabled
    private var registers = 0

    init(gate: RegistrationGate) { self.gate = gate }

    var status: TickerStatus { lock.withLock { current } }
    var registerCalls: Int { lock.withLock { registers } }

    func register() throws { lock.withLock { registers += 1; current = .enabled } }

    func unregister() throws {
        gate.holdHere()
        lock.withLock { current = .notRegistered }
    }

    func openLoginItems() {}
}

/// Reads as not registered once, then as turned off in Login Items, whatever happens after.
private final class FlippingRegistrar: TickerRegistrar, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private var registers = 0

    var status: TickerStatus {
        lock.withLock {
            reads += 1
            return reads == 1 ? .notRegistered : .requiresApproval
        }
    }
    var registerCalls: Int { lock.withLock { registers } }

    func register() throws { lock.withLock { registers += 1 } }
    func unregister() throws {}
    func openLoginItems() {}
}

/// What the real registrar answers outside a bundle.
private struct UnbundledRegistrar: TickerRegistrar {
    var status: TickerStatus { .unavailable }
    func register() throws {}
    func unregister() throws {}
    func openLoginItems() {}
}

/// An item that is on and cannot be unregistered.
private struct StaysRegisteredRegistrar: TickerRegistrar {
    var status: TickerStatus { .enabled }
    func register() throws {}
    func unregister() throws { throw NSError(domain: "SMAppService", code: 1) }
    func openLoginItems() {}
}

/// A flag a task sets and the test reads.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Counts the register and unregister calls that run at the same moment; `register()` waits at
/// the gate and `unregister()` answers at once.
private final class ExclusiveRegistrar: TickerRegistrar, @unchecked Sendable {
    private let gate: RegistrationGate
    private let lock = NSLock()
    private var current: TickerStatus = .notRegistered
    private var active = 0
    private var most = 0
    private var registers = 0
    private var unregisters = 0

    init(gate: RegistrationGate) { self.gate = gate }

    var status: TickerStatus { lock.withLock { current } }
    var registerCalls: Int { lock.withLock { registers } }
    var unregisterCalls: Int { lock.withLock { unregisters } }
    var mostAtOnce: Int { lock.withLock { most } }

    private func enter() {
        lock.withLock {
            active += 1
            most = max(most, active)
        }
    }

    private func leave() { lock.withLock { active -= 1 } }

    func register() throws {
        enter()
        lock.withLock { registers += 1 }
        gate.holdHere()
        lock.withLock { current = .enabled }
        leave()
    }

    func unregister() throws {
        enter()
        lock.withLock {
            unregisters += 1
            current = .notRegistered
        }
        leave()
    }

    func openLoginItems() {}
}

/// A Login Items service whose first status read does not answer until the test lets it go
/// (bounded at 30 seconds), and that answers `enabled` afterwards.
private final class FirstStatusReadHangsRegistrar: TickerRegistrar, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var open = false

    var reads: Int { lock.withLock { count } }
    func release() { lock.withLock { open = true } }

    var status: TickerStatus {
        if lock.withLock({ count += 1; return count == 1 }) {
            let end = Date().addingTimeInterval(30)
            while Date() < end, !lock.withLock({ open }) { Thread.sleep(forTimeInterval: 0.01) }
        }
        return .enabled
    }

    func register() throws {}
    func unregister() throws {}
    func openLoginItems() {}
}

private struct UnregisteredRegistrar: TickerRegistrar {
    var status: TickerStatus { .notRegistered }
    func register() throws {}
    func unregister() throws { throw NSError(domain: "SMAppService", code: 6) }
    func openLoginItems() {}
}
