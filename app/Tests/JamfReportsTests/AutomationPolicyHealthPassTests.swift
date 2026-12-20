import XCTest
@testable import JamfReports

/// `applyAutomationPolicy` registers or unregisters the background item, then reads its own
/// health. A pass that reads the item while the registration is still running sees it off and
/// would send the daily "Automation is off" card, which cannot be withdrawn and whose day
/// stamp keeps a later real overdue card from going out. And the pass its own reload used to
/// start made the awaited one a second read that published nothing.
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
        let defaults = UserDefaults.standard
        let savedImport = defaults.object(forKey: ScheduleImport.defaultsKey)
        let savedPolicy = defaults.object(forKey: AutomationPolicy.storageKey)
        defaults.set(true, forKey: ScheduleImport.defaultsKey)
        defaults.removeObject(forKey: AutomationPolicy.storageKey)
        // A stored hand-built schedule makes the ticker wanted; disabled, so no run is overdue.
        var off = dailyScheduleFiringAtTen(profile: "alpha")
        off.enabled = false
        try ScheduleStore().upsert(XCTUnwrap(ScheduleRecord(schedule: off)))
        WebhookCapture.start()
        addTeardownBlock {
            WebhookCapture.stop()
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            defaults.set(savedImport, forKey: ScheduleImport.defaultsKey)
            defaults.set(savedPolicy, forKey: AutomationPolicy.storageKey)
            try? FileManager.default.removeItem(at: root)
            AutomationHealthModel.shared.issues = []
            AutomationHealthModel.shared.evaluatedProfile = nil
        }
    }

    private func makeStore(registrar: any TickerRegistrar) -> WorkspaceStore {
        _ = useTemporaryTickLock()
        pinTickLockReleasedAt(nil)
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: registrar, jamfCLIProfileNames: { [] },
            discoverProfiles: {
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

    private var stampedDay: String? {
        DayMarker(name: "overdue-notify").lastStampedDay(in: workspace)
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
        let store = makeStore(registrar: SettlingRegistrar(gate: gate))
        let applying = Task { @MainActor in await store.applyAutomationPolicy() }
        try await waitUntil { gate.hasStarted }

        await store.refreshAutomationHealth()
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "inside the limit the card is held")

        store.policyOperationHoldLimit = 0
        await store.refreshAutomationHealth()
        XCTAssertEqual(WebhookCapture.posted.count, 1, "past it, the item that is off is reported")
        XCTAssertNotNil(stampedDay)

        gate.release()
        await applying.value
    }

    /// The hold is only for the operation's own window: an item that stays off after it is
    /// reported by the pass the operation ends with, and by any pass after it.
    func testAnItemLeftOffAfterTheOperationStillSendsItsCard() async throws {
        let registrar = StubTickerRegistrar(status: .requiresApproval)
        registrar.registerError = NSError(domain: "SMAppService", code: 1)
        let store = makeStore(registrar: registrar)

        await store.applyAutomationPolicy()

        XCTAssertEqual(WebhookCapture.posted.count, 1, "the operation's own pass reports it")
        XCTAssertNotNil(stampedDay)
    }

    func testAHealthPassWithNoOperationInFlightSendsTheCard() async throws {
        let store = makeStore(registrar: StubTickerRegistrar(status: .notRegistered))

        await store.refreshAutomationHealth()

        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertNotNil(stampedDay)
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

    init(gate: RegistrationGate) { self.gate = gate }

    var status: TickerStatus { lock.withLock { current } }

    func register() throws {
        gate.holdHere()
        lock.withLock { current = .enabled }
    }

    func unregister() throws {}
    func openLoginItems() {}
}
