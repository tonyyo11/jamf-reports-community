import XCTest
import os
@testable import JamfReports

/// `WorkspaceStore.loadConfig` reads config.yaml off the main actor and applies the result on it.
@MainActor
final class WorkspaceStoreConfigReadTests: XCTestCase {
    private let profile = "read-acme"

    private func makeStore(_ yaml: String) throws -> WorkspaceStore {
        let manager = FileManager.default
        let root = manager.temporaryDirectory
            .appendingPathComponent("jrc-config-read-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try yaml.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let previousRoot = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        let sentinel = UserDefaults.standard.string(forKey: WorkspaceMigration.sentinelKey)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            if let previousRoot {
                setenv("JRC_TEST_WORKSPACES_ROOT", previousRoot, 1)
            } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            UserDefaults.standard.set(sentinel, forKey: WorkspaceMigration.sentinelKey)
            try? FileManager.default.removeItem(at: root)
        }
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] }, discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = profile
        return store
    }

    /// The read runs where the main actor does not, and its result reaches the screens' state.
    func testTheReadRunsOffTheMainThreadAndItsResultIsApplied() async throws {
        let store = try makeStore("thresholds:\n  stale_device_days: 21\n")
        let ranOnMain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        store.readConfigSources = { name in
            ranOnMain.withLock { $0 = Thread.isMainThread }
            return WorkspaceConfigRead.read(profile: name)
        }
        try await store.loadConfig()
        XCTAssertEqual(ranOnMain.withLock { $0 }, false)
        XCTAssertEqual(store.configState.staleDeviceDays, "21")
    }

    /// A workspace switch while the file is read drops that read: nothing of it is applied.
    func testAProfileSwitchDuringTheReadDropsTheResult() async throws {
        let store = try makeStore("thresholds:\n  stale_device_days: 21\n")
        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        store.readConfigSources = { name in
            started.withLock { $0 = true }
            release.wait()
            return WorkspaceConfigRead.read(profile: name)
        }
        let before = store.configState
        let load = Task { try await store.loadConfig() }
        for _ in 0..<500 where !started.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(started.withLock { $0 }, "the read started")
        store.profile = "read-other"
        release.signal()
        try await load.value
        XCTAssertEqual(store.configState, before, "the other workspace's own load applies its file")
    }

    /// A save while an older read is in flight is not undone by that read's result.
    func testASaveDuringTheReadIsNotOverwrittenByIt() async throws {
        let store = try makeStore("thresholds:\n  stale_device_days: 21\n")
        try await store.loadConfig()
        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        store.readConfigSources = { name in
            let stale = WorkspaceConfigRead.read(profile: name)
            started.withLock { $0 = true }
            release.wait()
            return stale
        }
        let load = Task { try await store.loadConfig() }
        for _ in 0..<500 where !started.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(started.withLock { $0 }, "the read started")
        store.configState.staleDeviceDays = "40"
        try await store.saveConfig()
        release.signal()
        try await load.value
        XCTAssertEqual(store.configState.staleDeviceDays, "40", "the save is not reverted")
    }

    /// The loaders' values land before the full decode's error is thrown, as they did when the
    /// read ran inline: a workspace whose config.yaml the Config screen cannot load still shows
    /// its percent format.
    func testTheLoadersApplyBeforeTheFullDecodeThrows() async throws {
        let store = try makeStore("display:\n  percent_decimals: 0\njamf_cli:\n  api_key: x\n")
        let standard = store.percentFormat
        do {
            try await store.loadConfig()
            XCTFail("a credential key is refused")
        } catch {
            XCTAssertNotEqual(store.percentFormat, standard)
        }
    }
}
