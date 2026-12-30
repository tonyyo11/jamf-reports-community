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
        let sentinel = AppSupport.defaults.string(forKey: WorkspaceMigration.sentinelKey)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            if let previousRoot {
                setenv("JRC_TEST_WORKSPACES_ROOT", previousRoot, 1)
            } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            AppSupport.defaults.set(sentinel, forKey: WorkspaceMigration.sentinelKey)
            try? FileManager.default.removeItem(at: root)
        }
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            discoverProfiles: { [] }, jamfCLIInstallation: { nil })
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

    // MARK: A config.yaml that does not load

    private static let good = "thresholds:\n  stale_device_days: 45\ncustom_eas:\n"
        + "  - name: Battery\n    column: Battery\n    type: text\n"
    private static let broken = "thresholds:\n  stale_device_days: 60\njamf_cli:\n  api_key: x\n"

    /// A store whose jamf-cli lists `profile`, so a reload stays out of demo mode.
    private func listedStore() -> WorkspaceStore {
        let listed = [JamfCLIProfile(name: profile, url: "", schedules: 0, status: .ok)]
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            discoverProfiles: { listed }, jamfCLIInstallation: { nil })
        store.profile = profile
        return store
    }

    private func configURL(_ name: String) throws -> URL {
        try XCTUnwrap(ProfileService.workspaceURL(for: name)).appendingPathComponent("config.yaml")
    }

    /// `profile` loaded with an unsaved edit, then the store switched to a workspace whose
    /// config.yaml holds `yaml`.
    private func switchedStore(to yaml: String) async throws -> (WorkspaceStore, URL) {
        let store = try makeStore(Self.good)
        try await store.loadConfig()
        XCTAssertEqual(store.configState.staleDeviceDays, "45")
        XCTAssertEqual(store.customEAs.count, 1)
        store.configState.orgName = "Acme"
        let url = try configURL("read-beta")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try yaml.write(to: url, atomically: true, encoding: .utf8)
        store.profile = "read-beta"
        return (store, url)
    }

    func testAWorkspaceThatDoesNotLoadKeepsNoSettingOfTheLastOne() async throws {
        let (store, _) = try await switchedStore(to: Self.broken)
        await store.loadConfigReportingError()
        XCTAssertNotNil(store.configError)
        XCTAssertEqual(store.configState, .defaultState)
        XCTAssertTrue(store.customEAs.isEmpty)
        XCTAssertFalse(store.hasUnsavedChanges)
    }

    private func assertRefused(
        _ store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        do {
            try await store.saveConfig()
            XCTFail("the defaults were saved", file: file, line: line)
        } catch ConfigService.ConfigError.doesNotLoad {
        }
    }

    /// The defaults shown for a file that did not load are not saved over it, even when it holds
    /// the last workspace's text by the time of the save, and no file is made of them when both
    /// workspaces have none by then.
    func testASaveAfterAFailedLoadWritesNothing() async throws {
        let (store, url) = try await switchedStore(to: Self.broken)
        await store.loadConfigReportingError()
        try Self.good.write(to: url, atomically: true, encoding: .utf8)
        _ = try? await store.saveConfig()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), Self.good)
        try await assertRefused(store)

        try FileManager.default.removeItem(at: try configURL(profile))
        store.profile = profile
        try await store.loadConfig()
        try Self.broken.write(to: url, atomically: true, encoding: .utf8)
        store.profile = "read-beta"
        await store.loadConfigReportingError()
        try FileManager.default.removeItem(at: url)
        _ = try? await store.saveConfig()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        try await assertRefused(store)
    }

    /// Between a workspace switch and the load that follows it.
    func testASaveBeforeTheLoadAfterASwitchWritesNothing() async throws {
        let (store, url) = try await switchedStore(to: Self.good)
        _ = try? await store.saveConfig()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), Self.good)
    }

    /// Restore default loads the file it wrote, so what is typed next can be saved.
    func testAnEditAfterRestoreDefaultIsSaved() async throws {
        _ = try makeStore(Self.broken)
        let store = listedStore()
        await store.loadConfigReportingError()
        XCTAssertNotNil(store.configError)
        let failure = await store.restoreDefaultConfig()
        XCTAssertNil(failure)
        XCTAssertNil(store.configError)
        store.configState.staleDeviceDays = "45"
        try await store.saveConfig()
        XCTAssertTrue(try String(contentsOf: try configURL(profile), encoding: .utf8)
            .contains("stale_device_days: 45"))
    }

    /// A config.yaml that Restore default kept, since another Mac put it there, and that does
    /// not load either still says so.
    func testRestoreDefaultThatKeepsABrokenFileKeepsTheError() async throws {
        _ = try makeStore(Self.broken)
        let store = listedStore()
        let url = try configURL(profile)
        let failure = await store.restoreDefaultConfig(reseed: { _ in
            try Self.broken.write(to: url, atomically: true, encoding: .utf8)
            return false
        })
        XCTAssertNil(failure)
        XCTAssertNotNil(store.configError)
    }

    func testASaveAfterTheFirstLoadOfASessionFailedWritesNothing() async throws {
        let store = try makeStore(Self.broken)
        await store.loadConfigReportingError()
        let url = try configURL(profile)
        try Self.good.write(to: url, atomically: true, encoding: .utf8)
        try await assertRefused(store)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), Self.good)
    }

    /// Between leaving demo mode and the end of the load that follows it.
    func testASaveBeforeTheLoadAfterDemoModeWritesNothing() async throws {
        let forced = AppSupport.defaults.object(forKey: WorkspaceStore.forceDemoModeKey)
        addTeardownBlock {
            AppSupport.defaults.set(forced, forKey: WorkspaceStore.forceDemoModeKey)
        }
        _ = try makeStore(Self.good)
        let store = listedStore()
        try await store.loadConfig()
        store.setDemoMode(true)
        store.setDemoMode(false)
        XCTAssertFalse(store.demoMode)
        do {
            try await store.saveConfig()
            XCTFail("the defaults were saved")
        } catch ConfigService.ConfigError.changedOnDisk {
        }
        XCTAssertEqual(
            try String(contentsOf: try configURL(profile), encoding: .utf8), Self.good)
    }

    /// The same workspace's file breaking keeps what was read from it, unsaved edits included.
    func testAReloadThatFailsKeepsTheSameWorkspacesSettingsAndEdits() async throws {
        let store = try makeStore(Self.good)
        try await store.loadConfig()
        store.configState.orgName = "Acme"
        try Self.broken.write(to: try configURL(profile), atomically: true, encoding: .utf8)
        await store.loadConfigReportingError()
        XCTAssertNotNil(store.configError)
        XCTAssertEqual(store.configState.staleDeviceDays, "45")
        XCTAssertEqual(store.configState.orgName, "Acme")
        XCTAssertTrue(store.hasUnsavedChanges)
    }
}
