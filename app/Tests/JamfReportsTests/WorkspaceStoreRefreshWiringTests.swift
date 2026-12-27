import Foundation
import XCTest
@testable import JamfReports

/// PR-24: the `canRefresh` gate that both refresh entry points
/// (`triggerRefresh`, `observeProfileSwitchRefresh`) consult before
/// touching `RefreshCoordinator`. It's the single demo / invalid-profile
/// guard at the `WorkspaceStore` boundary.
@MainActor
final class WorkspaceStoreRefreshWiringTests: XCTestCase {

    func testCanRefreshIsFalseInDemoMode() {
        let store = WorkspaceStore(demoMode: true)
        XCTAssertFalse(
            store.canRefresh(profileSlug: "prod"),
            "Demo mode has no real Jamf data — refreshes must not fire"
        )
    }

    func testCanRefreshIsTrueForValidProfileWhenNotDemo() {
        let store = WorkspaceStore(demoMode: false)
        XCTAssertTrue(store.canRefresh(profileSlug: "prod"))
        XCTAssertTrue(store.canRefresh(profileSlug: "acme-prod"))
    }

    func testCanRefreshIsFalseForInvalidProfile() {
        let store = WorkspaceStore(demoMode: false)
        // A control character, an edge space and empty all fail ProfileService.isValid.
        XCTAssertFalse(store.canRefresh(profileSlug: "Bad\tProfile"))
        XCTAssertFalse(store.canRefresh(profileSlug: ""))
        XCTAssertFalse(store.canRefresh(profileSlug: "escape "))
    }

    func testTriggerRefreshEngagesCoordinatorForValidProfile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("refresh-wiring-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent("prodprofile", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: prodprofile\n".utf8)
            .write(to: dir.appendingPathComponent("config.yaml"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        // End-to-end: a non-demo trigger reaches the coordinator, which
        // registers the in-flight task synchronously (isRefreshing flips
        // true before the awaited collect runs).
        let store = WorkspaceStore(demoMode: false)
        store.triggerRefresh(for: "prodprofile")
        XCTAssertTrue(
            store.coordinator.isRefreshing(profile: "prodprofile", tier: .refresh),
            "A valid non-demo trigger must start a Refresh-tier task"
        )
    }

    @MainActor private final class Flag { var set = false }

    /// Waits for `refresh`, and past `limit` cancels it and still waits: nothing may run on into
    /// the teardown that restores the shared workspace root. False when it had to cancel.
    private func waitOut(_ refresh: Task<Void, Never>, within limit: Duration) async -> Bool {
        let giveUp = Task {
            try await Task.sleep(for: limit)
            refresh.cancel()
        }
        await refresh.value
        giveUp.cancel()
        return !refresh.isCancelled
    }

    /// Left running, the refresh would go on under whichever test comes next.
    func testAWaitThatGivesUpCancelsTheRefreshAndWaitsItOut() async throws {
        let collectEnded = Flag()
        let coordinator = RefreshCoordinator(isStale: { _, _ in true }) { _, _ in
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                // Slow to stop, as a collect is that finishes its step first.
                await Task.detached { try? await Task.sleep(for: .milliseconds(200)) }.value
                collectEnded.set = true
                throw error
            }
            return 0
        }
        let refresh = try XCTUnwrap(
            coordinator.refreshIfStale(profile: "prodprofile", tier: .refresh))
        let finished = await waitOut(refresh, within: .milliseconds(50))
        XCTAssertFalse(finished)
        XCTAssertTrue(collectEnded.set, "the wait returned with the collect still running")
        XCTAssertFalse(coordinator.isRefreshing(profile: "prodprofile", tier: .refresh))
    }

    func testTheCoordinatorCollectsByDefaultInTheApp() {
        XCTAssertTrue(
            WorkspaceStore.coordinatorCollectsByDefault(underTest: false),
            "off in the app would stop automatic collects without a word")
        XCTAssertFalse(WorkspaceStore.coordinatorCollectsByDefault(underTest: true))
    }

    /// A collect leaves a run record; the store's coordinator starts one only where a test asks.
    func testTheCoordinatorCollectsOnlyWhereATestTurnsItOn() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("refresh-wiring-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent("prodprofile", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: prodprofile\n".utf8)
            .write(to: dir.appendingPathComponent("config.yaml"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        // The collect stamps the lock's release; later tests must not read it as just held.
        pinTickLockReleasedAt(nil)
        func runRecords(collects: Bool) async throws -> Int {
            let store = WorkspaceStore(demoMode: false)
            if collects { store.coordinatorCollects = true }
            let refresh = try XCTUnwrap(
                store.coordinator.refreshIfStale(profile: "prodprofile", tier: .refresh))
            let finished = await waitOut(refresh, within: .seconds(30))
            XCTAssertTrue(finished, "the refresh did not end in 30 s")
            // Also keeps `store` alive: the coordinator's collect holds it only weakly.
            XCTAssertFalse(
                store.coordinator.isRefreshing(profile: "prodprofile", tier: .refresh))
            let logs = try WorkspacePaths.runHistoryDir(for: "prodprofile")
            return (try? FileManager.default.contentsOfDirectory(atPath: logs.path))?.count ?? 0
        }
        let left = try await runRecords(collects: false)
        XCTAssertEqual(left, 0, "a store under test must not collect by itself")
        let asked = try await runRecords(collects: true)
        XCTAssertGreaterThan(asked, 0, "a test that turns it on gets the collect")
    }

    func testTriggerRefreshIsNoOpForAProfileWithNoWorkspace() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("refresh-wiring-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let store = WorkspaceStore(demoMode: false)
        store.triggerRefresh(for: "prodprofile")
        XCTAssertFalse(store.coordinator.isRefreshing(profile: "prodprofile", tier: .refresh))
    }

    func testTriggerRefreshIsNoOpInDemoMode() {
        let store = WorkspaceStore(demoMode: true)
        store.triggerRefresh(for: "prodprofile")
        XCTAssertFalse(
            store.coordinator.isRefreshing(profile: "prodprofile", tier: .refresh),
            "Demo mode must not engage the coordinator"
        )
    }

    func testRegisterForegroundRefreshIsIdempotent() {
        // The genuine assertion here is "doesn't crash / doesn't trap on a
        // second call" — the observer-token guard returns early. Observer
        // count isn't externally observable, but a double call must be safe
        // because the root view's .task can re-run on a shell remount.
        let store = WorkspaceStore(demoMode: false)
        store.registerForegroundRefresh()
        store.registerForegroundRefresh()
    }

    /// The open app re-runs the wake chain on a timer. One loop per store: a
    /// second registration (shell remount) must not double the cadence. The
    /// loop's first pass is a full interval away, so nothing collects here.
    func testPeriodicRecheckStartsAtMostOncePerStore() {
        let store = WorkspaceStore(demoMode: false)
        XCTAssertTrue(store.startPeriodicRecheck(), "first call starts the loop")
        XCTAssertFalse(store.startPeriodicRecheck(), "second call finds it running")
    }

    func testRegisterForegroundRefreshStartsThePeriodicRecheck() {
        let store = WorkspaceStore(demoMode: false)
        store.registerForegroundRefresh()
        XCTAssertFalse(store.startPeriodicRecheck(), "registration already started the loop")
    }

    func testPeriodicRecheckIntervalIsThirtyMinutes() {
        XCTAssertEqual(WorkspaceStore.periodicRecheckInterval, 1_800)
    }

    /// `autoRefreshAuditIfStale` guards re-entry so rapid profile switches or
    /// repeated launch-task firings can't stack concurrent audit runs. Setting
    /// the flag directly (rather than racing two real async calls) makes the
    /// guard's early-return deterministic to test.
    func testAutoRefreshAuditIfStaleSkipsWhenAlreadyInFlight() async {
        let store = WorkspaceStore(demoMode: false)
        store.autoAuditRefreshInFlight = true

        let auditCalled = CallFlag()
        await store.autoRefreshAuditIfStale(audit: { _ in
            auditCalled.set(true)
            return 0
        })

        XCTAssertFalse(auditCalled.value, "A second call must no-op while one is already in flight")
        XCTAssertTrue(
            store.autoAuditRefreshInFlight,
            "The no-op path must not clear a flag it didn't set"
        )
    }

    func testAutoRefreshAuditIfStaleClearsFlagOnCompletion() async {
        let store = WorkspaceStore(demoMode: false)
        await store.autoRefreshAuditIfStale(audit: { _ in 0 })
        XCTAssertFalse(
            store.autoAuditRefreshInFlight,
            "The flag must clear once the call completes, win or lose"
        )
    }
}

/// Thread-safe bool box so a `@Sendable` test closure can record whether it
/// ran, mirroring the `RouterCallCounter` idiom in CollectRouterTests.
private final class CallFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.withLock { _value } }
    func set(_ newValue: Bool) { lock.withLock { _value = newValue } }
}
