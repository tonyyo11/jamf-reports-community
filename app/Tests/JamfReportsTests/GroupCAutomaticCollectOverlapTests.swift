import XCTest
@testable import JamfReports

/// The automatic collects — hourly self-remediation and catch-up-on-wake — must
/// never start while another collect is running: not one this process started
/// (Initialize on a tenant of several hundred Macs was still collecting when remediation began
/// a second fan-out) and not a `--tick` process holding the tick lock. Standing
/// down must also leave the hour/day marker unclaimed, so the next pass retries
/// instead of waiting out the window.
@MainActor
final class GroupCAutomaticCollectOverlapTests: XCTestCase {

    private let profile = "alpha"

    /// A throwaway workspaces root (which in DEBUG also relocates Application
    /// Support under it), one initialized workspace, and a store pointed at it.
    private func makeStore() throws -> (store: WorkspaceStore, workspace: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("jrc-overlap-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        // discoverLocal only counts a directory that holds a config.yaml.
        try "".write(to: workspace.appendingPathComponent("config.yaml"),
                     atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let store = WorkspaceStore(demoMode: false, tickerRegistrar: StubTickerRegistrar())
        store.profile = profile
        _ = useTemporaryTickLock()
        return (store, workspace)
    }

    private func addWorkspace(_ name: String, beside workspace: URL) throws {
        let other = workspace.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "".write(to: other.appendingPathComponent("config.yaml"),
                     atomically: true, encoding: .utf8)
    }

    private var remediationMarker: DayMarker { DayMarker(name: "freshness-remediation") }

    private func staleIssue() -> DataFreshnessIssue {
        DataFreshnessIssue(
            snapshotKind: "security", tier: .refresh, kind: .stale,
            lastSuccess: Date(timeIntervalSince1970: 1_700_000_000),
            consecutiveFailures: 0, lastFailure: nil
        )
    }

    // MARK: - Self-remediation

    func testRemediationStandsDownWhileACollectIsInFlightAndKeepsTheHour() async throws {
        let (store, workspace) = try makeStore()
        AutomationHealthModel.shared.freshnessIssues = [staleIssue()]
        defer { AutomationHealthModel.shared.freshnessIssues = [] }
        let spy = CollectSpy()

        store.beginCollect(for: profile)
        let deferred = await store.remediateStaleDataIfNeeded(collect: spy.remediation)
        XCTAssertFalse(deferred)
        XCTAssertTrue(spy.profiles.isEmpty, "no collect while one is in flight")
        XCTAssertNil(remediationMarker.lastStampedDay(in: workspace),
                     "standing down must not claim the hour")

        store.endCollect(for: profile)
        let attempted = await store.remediateStaleDataIfNeeded(collect: spy.remediation)
        XCTAssertTrue(attempted, "the same hour is still available once the collect finishes")
        XCTAssertEqual(spy.profiles, [profile])
        XCTAssertNotNil(remediationMarker.lastStampedDay(in: workspace))
    }

    func testRemediationStandsDownWhileTheTickHoldsItsLock() async throws {
        let (store, workspace) = try makeStore()
        AutomationHealthModel.shared.freshnessIssues = [staleIssue()]
        defer { AutomationHealthModel.shared.freshnessIssues = [] }
        let spy = CollectSpy()

        try await whileAnotherProcessHolds(CLIBridge.tickLock()) {
            let deferred = await store.remediateStaleDataIfNeeded(collect: spy.remediation)
            XCTAssertFalse(deferred)
            XCTAssertTrue(spy.profiles.isEmpty)
            XCTAssertNil(remediationMarker.lastStampedDay(in: workspace))
        }

        let attempted = await store.remediateStaleDataIfNeeded(collect: spy.remediation)
        XCTAssertTrue(attempted)
        XCTAssertEqual(spy.profiles, [profile])
    }

    /// The probe can read "not held" (a stale mtime after a sleep) while the claim finds the
    /// lock held. The collector then throws a refusal: that is standing down, so the hour is
    /// given back and the next pass collects.
    func testARefusalFromTheCollectorKeepsTheHour() async throws {
        let (store, workspace) = try makeStore()
        AutomationHealthModel.shared.freshnessIssues = [staleIssue()]
        defer { AutomationHealthModel.shared.freshnessIssues = [] }
        let spy = CollectSpy()

        let refused: WorkspaceStore.RemediationCollector = { _, _, _ in
            throw CLIBridgeError.tickLockHeld
        }
        let first = await store.remediateStaleDataIfNeeded(collect: refused)
        XCTAssertFalse(first, "nothing ran")
        XCTAssertNil(remediationMarker.lastStampedDay(in: workspace),
                     "a refused collect must not claim the hour")

        let retried = await store.remediateStaleDataIfNeeded(collect: spy.remediation)
        XCTAssertTrue(retried)
        XCTAssertEqual(spy.profiles, [profile])
        XCTAssertNotNil(remediationMarker.lastStampedDay(in: workspace))
    }

    /// Any other failure still counts as an attempt: the hour stays claimed.
    func testAFailedCollectStillClaimsTheHour() async throws {
        let (store, workspace) = try makeStore()
        AutomationHealthModel.shared.freshnessIssues = [staleIssue()]
        defer { AutomationHealthModel.shared.freshnessIssues = [] }
        struct Boom: Error {}

        let attempted = await store.remediateStaleDataIfNeeded(collect: { _, _, _ in throw Boom() })
        XCTAssertTrue(attempted)
        XCTAssertNotNil(remediationMarker.lastStampedDay(in: workspace))
    }

    /// A generate run holds the older run flag rather than the collect count;
    /// it may collect first, so it counts as in flight too.
    func testAGenerateRunInProgressAlsoDefersRemediation() async throws {
        let (store, workspace) = try makeStore()
        AutomationHealthModel.shared.freshnessIssues = [staleIssue()]
        defer { AutomationHealthModel.shared.freshnessIssues = [] }
        let spy = CollectSpy()

        XCTAssertTrue(store.setRunInProgress(for: profile))
        defer { store.clearRunInProgress(for: profile) }
        let deferred = await store.remediateStaleDataIfNeeded(collect: spy.remediation)
        XCTAssertFalse(deferred)
        XCTAssertTrue(spy.profiles.isEmpty)
        XCTAssertNil(remediationMarker.lastStampedDay(in: workspace))
    }

    // MARK: - Catch-up-on-wake

    /// Each test uses its own far-future day: the day claim is a process-wide
    /// static, and a real "today" would collide with other tests in the run.
    private func day(_ dayOfMonth: Int) -> Date {
        var comps = DateComponents()
        comps.year = 2100
        comps.month = 1
        comps.day = dayOfMonth
        comps.hour = 12
        return Calendar.current.date(from: comps) ?? Date()
    }

    private var managedFreshness: AutomationPolicy {
        var policy = AutomationPolicy()
        policy.isManaged = true
        policy.freshnessEnabled = true
        return policy
    }

    func testCatchUpStandsDownWhileACollectIsInFlightAndKeepsTheDay() async throws {
        let (store, _) = try makeStore()
        let spy = CollectSpy()
        let now = day(1)

        store.beginCollect(for: profile)
        let deferred = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: now, collect: spy.catchUp)
        XCTAssertFalse(deferred)
        XCTAssertTrue(spy.profiles.isEmpty, "no collect while one is in flight")

        store.endCollect(for: profile)
        let attempted = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: now, collect: spy.catchUp)
        XCTAssertTrue(attempted, "standing down must not have claimed the day")
        XCTAssertTrue(spy.profiles.contains(profile))

        let repeated = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: now, collect: spy.catchUp)
        XCTAssertFalse(repeated, "an attempted catch-up claims its day")
    }

    /// The catch-up pins a shared workspace nobody opened as an unattended first sight, but the
    /// workspace the person has open keeps the person's own first sight, whether the catch-up or
    /// the screen's own check comes first: the same Mac must not hold its webhook on one launch
    /// and not on the next.
    func testCatchUpLeavesTheOpenWorkspacesFirstPinToThePerson() async throws {
        let (store, workspace) = try makeStore()
        let shared = """
            shared_workspace:
              enabled: true
            notify:
              enabled: true
              url: "https://hooks.example.com/a"
            """
        try shared.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let other = workspace.deletingLastPathComponent().appendingPathComponent("beta")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try shared.write(
            to: other.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let seen = PinsSeen()

        let attempted = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: day(3),
            collect: { name, _ in
                seen.record(name, SharedConfigPin.load(
                    profile: name, appSupport: AppSupport.directory()))
                // Switched mid-pass: what was open when the pass began still counts.
                await MainActor.run { store.profile = "beta" }
            })

        XCTAssertTrue(attempted)
        XCTAssertEqual(Set(seen.names), [profile, "beta"], "both workspaces are collected")
        XCTAssertNil(seen.pin(profile), "the open workspace has no pin yet")
        XCTAssertEqual(try XCTUnwrap(seen.pin("beta")).heldAtUnattendedFirstSight,
                       [SharedConfigPin.Key.notifyURL.rawValue])
    }

    func testACatchUpRefusalKeepsTheDay() async throws {
        let (store, _) = try makeStore()
        let spy = CollectSpy()
        let now = day(27)

        let refused: WorkspaceStore.CatchUpCollector = { _, _ in throw CLIBridgeError.tickLockHeld }
        let first = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: now, collect: refused)
        XCTAssertFalse(first, "nothing ran")

        let retried = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: now, collect: spy.catchUp)
        XCTAssertTrue(retried, "a refusal must not have claimed the day")
        XCTAssertTrue(spy.profiles.contains(profile))
    }

    func testCatchUpStandsDownWhileTheTickHoldsItsLock() async throws {
        let (store, _) = try makeStore()
        let spy = CollectSpy()
        let now = day(2)

        try await whileAnotherProcessHolds(CLIBridge.tickLock()) {
            let deferred = await store.catchUpCollectIfNeeded(
                policy: managedFreshness, now: now, collect: spy.catchUp)
            XCTAssertFalse(deferred)
            XCTAssertTrue(spy.profiles.isEmpty)
        }

        let attempted = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: now, collect: spy.catchUp)
        XCTAssertTrue(attempted)
        XCTAssertTrue(spy.profiles.contains(profile))
    }

    /// The sidebar's sync time and the Overview's "Collecting now" follow the open workspace's
    /// mark, which kept waiting for every other workspace's catch-up.
    func testEachCatchUpWorkspaceDropsItsMarkWhenItsOwnCollectEnds() async throws {
        let (store, workspace) = try makeStore()
        try addWorkspace("beta", beside: workspace)
        let marked = MarksSeen()
        let keys = Keys()
        let names = [profile, "beta"]

        let attempted = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: day(20),
            collect: { name, _ in
                let (now, key) = await MainActor.run {
                    (Set(names.filter { store.isCollectInFlight(for: $0) }), store.sidebarLoadKey)
                }
                marked.record(name, now)
                keys.add(key)
            })

        XCTAssertTrue(attempted)
        XCTAssertNotEqual(keys.all.last, store.sidebarLoadKey,
                          "the later workspace ending restarts the sidebar's read too")
        let order = marked.names
        XCTAssertEqual(order.count, 2)
        XCTAssertEqual(marked.marks(order.first ?? ""), [profile, "beta"],
                       "both are queued while the first runs")
        XCTAssertEqual(marked.marks(order.last ?? ""), Set([order.last ?? ""]),
                       "the finished one is no longer marked")
        XCTAssertFalse(store.isCollectInFlight(for: profile))
        XCTAssertFalse(store.isAnyCollectInFlight)
    }

    func testAFailedCatchUpTargetDropsItsMarkAndTheNextStillRuns() async throws {
        let (store, workspace) = try makeStore()
        try addWorkspace("beta", beside: workspace)
        let marked = MarksSeen()
        let waiting = Flags()
        let names = [profile, "beta"]

        let attempted = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: day(21),
            collect: { name, _ in
                let (now, mustWait) = await MainActor.run {
                    (Set(names.filter { store.isCollectInFlight(for: $0) }),
                     store.automaticCollectMustWait(for: names))
                }
                waiting.add(mustWait)
                marked.record(name, now)
                if marked.names.count == 1 { throw CocoaError(.fileNoSuchFile) }
            })

        XCTAssertTrue(attempted)
        XCTAssertEqual(marked.names.count, 2, "one workspace failing does not stop the pass")
        let second = marked.names.last ?? ""
        XCTAssertEqual(marked.marks(second), [second], "the failed one is no longer marked")
        XCTAssertEqual(waiting.all, [true, true], "nothing else gets in between two targets")
        XCTAssertFalse(store.isAnyCollectInFlight)
    }

    /// A mark is counted, so ending one twice would cancel another collect's.
    func testARefusalPartWayEndsEachCatchUpMarkOnce() async throws {
        let (store, workspace) = try makeStore()
        try addWorkspace("beta", beside: workspace)
        let marked = MarksSeen()

        let attempted = await store.catchUpCollectIfNeeded(
            policy: managedFreshness, now: day(22),
            collect: { name, _ in
                marked.record(name, [])
                if marked.names.count == 1 {
                    await MainActor.run { store.beginCollect(for: name) }
                } else {
                    throw CLIBridgeError.tickLockHeld
                }
            })

        XCTAssertFalse(attempted)
        let first = marked.names.first ?? ""
        XCTAssertTrue(store.isCollectInFlight(for: first), "the other collect's mark is left")
        store.endCollect(for: first)
        XCTAssertFalse(store.isAnyCollectInFlight)
    }

    func testACancelledCatchUpStopsAndKeepsTheDay() async throws {
        let (store, workspace) = try makeStore()
        try addWorkspace("beta", beside: workspace)
        let spy = CollectSpy()
        let policy = managedFreshness
        let now = day(23)

        let pass = Task {
            await store.catchUpCollectIfNeeded(
                policy: policy, now: now,
                collect: { name, config in
                    try await spy.catchUp(name, config)
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        let attempted = await pass.value

        XCTAssertFalse(attempted)
        XCTAssertEqual(spy.profiles.count, 1, "the next workspace is not started")
        XCTAssertFalse(store.isAnyCollectInFlight)
        let retried = await store.catchUpCollectIfNeeded(
            policy: policy, now: now, collect: spy.catchUp)
        XCTAssertTrue(retried, "a cancelled pass must not claim the day")
    }

    // MARK: - In-flight bookkeeping

    /// Manual actions overlap (Collect now during Initialize); the mark must
    /// outlive the first one to finish, and never go negative.
    func testInFlightMarkIsCountedNotFlagged() throws {
        let (store, _) = try makeStore()
        store.beginCollect(for: profile)
        store.beginCollect(for: profile)
        store.endCollect(for: profile)
        XCTAssertTrue(store.isCollectInFlight(for: profile))
        store.endCollect(for: profile)
        XCTAssertFalse(store.isCollectInFlight(for: profile))
        store.endCollect(for: profile)
        XCTAssertFalse(store.isCollectInFlight(for: profile))
        store.beginCollect(for: profile)
        XCTAssertTrue(store.isCollectInFlight(for: profile), "an extra end must not offset a begin")
        store.endCollect(for: profile)
    }
}

private final class Keys: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var all: [String] { lock.withLock { values } }
    func add(_ value: String) { lock.withLock { values.append(value) } }
}

private final class Flags: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    var all: [Bool] { lock.withLock { values } }
    func add(_ value: Bool) { lock.withLock { values.append(value) } }
}

/// Which workspaces were still marked as collecting when each catch-up collect ran.
private final class MarksSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var ran: [String] = []
    private var marked: [String: Set<String>] = [:]
    var names: [String] { lock.withLock { ran } }
    func record(_ name: String, _ marks: Set<String>) {
        lock.withLock { ran.append(name); marked[name] = marks }
    }
    func marks(_ name: String) -> Set<String> { lock.withLock { marked[name] ?? [] } }
}

/// Records which profiles an automatic collect was asked for. Adapts to both
/// collector shapes so one spy serves remediation and catch-up.
/// What each catch-up collect found in the pin store the moment it started.
private final class PinsSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var ran: [String] = []
    private var pins: [String: SharedConfigPin] = [:]
    var names: [String] { lock.withLock { ran } }
    func record(_ name: String, _ pin: SharedConfigPin?) {
        lock.withLock { ran.append(name); pins[name] = pin }
    }
    func pin(_ name: String) -> SharedConfigPin? { lock.withLock { pins[name] } }
}

private final class CollectSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var _profiles: [String] = []
    var profiles: [String] { lock.withLock { _profiles } }

    var remediation: WorkspaceStore.RemediationCollector {
        { profile, _, _ in self.record(profile) }
    }

    var catchUp: WorkspaceStore.CatchUpCollector {
        { profile, _ in self.record(profile) }
    }

    private func record(_ profile: String) {
        lock.withLock { _profiles.append(profile) }
    }
}
