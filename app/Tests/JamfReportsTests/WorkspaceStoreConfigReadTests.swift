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

    /// The first read blocks after it has read the file, so what it returns is the file as it
    /// was then; later reads run straight through.
    private final class GatedReads: @unchecked Sendable {
        private let lock = NSLock()
        private let gate = DispatchSemaphore(value: 0)
        private var calls = 0
        private var started = false

        func read(_ name: String) -> WorkspaceConfigRead {
            lock.lock()
            calls += 1
            let first = calls == 1
            lock.unlock()
            let result = WorkspaceConfigRead.read(profile: name)
            if first {
                lock.lock()
                started = true
                lock.unlock()
                // Bounded: a test that failed before releasing must not park this thread for ever.
                _ = gate.wait(timeout: .now() + 15)
            }
            return result
        }

        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls }
        var firstReadHasRead: Bool { lock.lock(); defer { lock.unlock() }; return started }
        func release() { gate.signal() }
    }

    private func installGatedReads(on store: WorkspaceStore) -> GatedReads {
        let reads = GatedReads()
        store.readConfigSources = { reads.read($0) }
        return reads
    }

    private func waitForFirstRead(_ reads: GatedReads) async throws {
        for _ in 0..<500 where !reads.firstReadHasRead { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(reads.firstReadHasRead, "the first read started")
    }

    private func rewriteConfig(_ yaml: String) throws {
        let url = try ConfigService.configURL(for: profile)
        try yaml.write(to: url, atomically: true, encoding: .utf8)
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
        let store = try makeStore(
            "thresholds:\n  stale_device_days: 21\ndisplay:\n  percent_decimals: 0\n")
        let reads = installGatedReads(on: store)
        let before = store.configState
        let beforeFormat = store.percentFormat
        let load = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        store.profile = "read-other"
        reads.release()
        try await load.value
        XCTAssertEqual(store.configState, before, "the other workspace's own load applies its file")
        XCTAssertEqual(store.percentFormat, beforeFormat, "no loader value of the dropped read")
        XCTAssertEqual(reads.callCount, 1, "a switch does not repeat the read")
    }

    /// A save while an older read is in flight is not undone by that read's result: the read is
    /// repeated after the save, so the file the save wrote is what lands.
    func testASaveDuringTheReadIsNotOverwrittenByIt() async throws {
        let store = try makeStore("thresholds:\n  stale_device_days: 21\n")
        try await store.loadConfig()
        let reads = installGatedReads(on: store)
        let load = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        store.configState.staleDeviceDays = "40"
        try await store.saveConfig()
        reads.release()
        try await load.value
        XCTAssertEqual(store.configState.staleDeviceDays, "40", "the save is not reverted")
        XCTAssertEqual(reads.callCount, 2, "the stale read was repeated after the save")
    }

    /// A save that throws wrote nothing, so it must not cost the read it overlapped.
    func testASaveThatThrowsDoesNotDropTheRead() async throws {
        let store = try makeStore("thresholds:\n  stale_device_days: 21\n")
        try await store.loadConfig()
        // The file moved on after the screen loaded it, so a save from that state is refused;
        // the load that starts now reads the new file.
        try rewriteConfig("thresholds:\n  stale_device_days: 330\n")
        let reads = installGatedReads(on: store)
        let load = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        store.configState.staleDeviceDays = "40"
        do {
            try await store.saveConfig()
            XCTFail("a file changed on disk is refused")
        } catch {}
        reads.release()
        try await load.value
        XCTAssertEqual(reads.callCount, 1, "nothing was written, so the read stands")
        XCTAssertEqual(store.configState.staleDeviceDays, "330", "the read is applied")
    }

    /// Of two overlapping loads the newer one's result stays when the older one returns late.
    func testAnOlderLoadReturningLateDoesNotReplaceANewerOne() async throws {
        let store = try makeStore("thresholds:\n  stale_device_days: 21\n")
        let reads = installGatedReads(on: store)
        let older = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        try rewriteConfig("thresholds:\n  stale_device_days: 30\n")
        try await store.loadConfig()
        XCTAssertEqual(store.configState.staleDeviceDays, "30")
        reads.release()
        try await older.value
        XCTAssertEqual(store.configState.staleDeviceDays, "30", "the older read held 21")
    }

    /// Switching to the demo while the file is read drops that read.
    func testADemoFlipDuringTheReadDropsTheResult() async throws {
        let store = try makeStore(
            "thresholds:\n  stale_device_days: 21\ndisplay:\n  percent_decimals: 0\n")
        let reads = installGatedReads(on: store)
        let before = store.configState
        let beforeFormat = store.percentFormat
        let load = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        store.demoMode = true
        reads.release()
        try await load.value
        XCTAssertEqual(store.configState, before)
        XCTAssertEqual(store.percentFormat, beforeFormat)
    }

    /// The Scoring tab's writes adopt their value in the store, so a read begun before them is
    /// repeated rather than putting the older value back.
    func testAScoringWriteDuringTheReadIsNotRevertedByIt() async throws {
        let store = try makeStore("security_agents:\n  - name: Agent One\n    column: A\n    connected_value: Yes\n")
        try await store.loadConfig()
        let reads = installGatedReads(on: store)
        let load = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        try store.saveEDRAgent("Agent One")
        reads.release()
        try await load.value
        XCTAssertEqual(store.securityPolicy.edrAgent, "Agent One")
        XCTAssertEqual(reads.callCount, 2)
    }

    /// Customize's display write re-reads the percent format; an older read must not undo it.
    func testACustomizeWriteDuringTheReadIsNotRevertedByIt() async throws {
        let store = try makeStore("display:\n  percent_decimals: 0\n")
        try await store.loadConfig()
        let zero = store.percentFormat
        let reads = installGatedReads(on: store)
        let load = Task { try await store.loadConfig() }
        try await waitForFirstRead(reads)
        try rewriteConfig("display:\n  percent_decimals: 2\n")
        store.reloadPercentFormat()
        let two = store.percentFormat
        XCTAssertNotEqual(two, zero)
        reads.release()
        try await load.value
        XCTAssertEqual(store.percentFormat, two)
        XCTAssertEqual(reads.callCount, 2)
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
