import Foundation
import XCTest
@testable import JamfReports

/// A manual refresh can wait up to half an hour for a running collect. It collects the
/// workspace it was asked for, or nothing.
@MainActor
final class RefreshAfterWaitTests: XCTestCase {

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    private enum Site: String, CaseIterable {
        case runHeavyTierRefresh, runTierRefresh, runFirstCollect
    }

    func testARefreshThatWaitedDoesNotCollectAnotherWorkspace() async throws {
        for site in Site.allCases {
            let (collected, toast) = try await run(site, asking: "asked") { $0.profile = "other" }

            XCTAssertEqual(collected, [], "\(site.rawValue) collected after the workspace changed")
            XCTAssertTrue(toast.contains("workspace changed"), "\(site.rawValue): \(toast)")
        }
    }

    /// The demo's profile name can be a real workspace's, so the name alone does not tell.
    /// The other collect never ends here, so only the switch can end the wait: to another
    /// workspace, or to demo mode under the same name.
    func testAWorkspaceSwitchEndsTheWait() async throws {
        addTeardownBlock {
            AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
        }
        let switches: [(String, @MainActor (WorkspaceStore) -> Void)] = [
            ("asked", { $0.profile = "other" }),
            (DemoData.org.profile, { $0.setDemoMode(true) }),
        ]
        for (asked, change) in switches {
            for site in Site.allCases {
                let started = ContinuousClock.now
                let (collected, toast) = try await run(
                    site, asking: asked, holding: true, change: change)

                // Far under the 60 s wait, far over one poll on a loaded machine.
                XCTAssertLessThan(ContinuousClock.now - started, .seconds(30), site.rawValue)
                XCTAssertEqual(collected, [], site.rawValue)
                XCTAssertTrue(toast.contains("workspace changed"), "\(site.rawValue): \(toast)")
            }
        }
    }

    /// Workspace setup suspends too, and chains a first collect.
    func testSetupDoesNotChainACollectAfterAWorkspaceSwitch() async throws {
        _ = useTemporaryTickLock()
        let root = try temporaryWorkspacesRoot()
        let other = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: \"other\"\n".write(
            to: other.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let store = setupStore(asking: "asked")

        let switcher = Task { @MainActor in store.profile = "other" }
        await store.initializeWorkspace()
        await switcher.value

        XCTAssertEqual(store.profile, "other")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("asked/config.yaml").path))
        let toast = store.toast?.message ?? ""
        XCTAssertTrue(toast.contains("Initialized asked"), toast)
        XCTAssertTrue(toast.contains("workspace changed"), toast)
    }

    func testTheSetupBannerLineStaysWithItsWorkspace() async throws {
        _ = useTemporaryTickLock()
        _ = try temporaryWorkspacesRoot()
        let store = setupStore(asking: "asked")

        let switcher = Task { @MainActor in store.profile = "other" }
        await store.initializeWorkspace()
        await switcher.value

        XCTAssertNil(store.workspaceInitMessage, "carried to another workspace")
        store.profile = "asked"
        XCTAssertNil(store.workspaceInitMessage, "kept after a setup that worked")
    }

    func testAFailedSetupIsSaidOfItsOwnWorkspaceOnly() async throws {
        _ = useTemporaryTickLock()
        let root = try temporaryWorkspacesRoot()
        // A file where the workspace folder should be.
        try Data().write(to: root.appendingPathComponent("asked"))
        let store = setupStore(asking: "asked")

        let switcher = Task { @MainActor in store.profile = "other" }
        await store.initializeWorkspace()
        await switcher.value

        XCTAssertEqual(store.profile, "other")
        XCTAssertNil(store.workspaceInitMessage, "a failure carried to another workspace")
        store.profile = "asked"
        let line = store.workspaceInitMessage ?? ""
        XCTAssertTrue(line.contains("failed"), line)
    }

    func testSetupOvertakenByDemoModeNamesNoWorkspaceAndCollectsNothing() async throws {
        _ = useTemporaryTickLock()
        addTeardownBlock {
            AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
        }
        _ = try temporaryWorkspacesRoot()
        // The demo's own name too: only the demo check holds that one back.
        for asked in ["asked", DemoData.org.profile] {
            AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
            let store = setupStore(asking: asked)

            let demo = Task { @MainActor in store.setDemoMode(true) }
            await store.initializeWorkspace()
            await demo.value

            let toast = store.toast?.message ?? ""
            XCTAssertTrue(toast.contains("workspace changed"), "\(asked): \(toast)")
            XCTAssertFalse(toast.contains(asked), "\(asked): \(toast)")
            XCTAssertEqual(store.profile, DemoData.org.profile)
        }
    }

    func testAFailedSetupPostsNothingOverDemoScreens() async throws {
        _ = useTemporaryTickLock()
        addTeardownBlock {
            AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
        }
        let root = try temporaryWorkspacesRoot()
        try Data().write(to: root.appendingPathComponent("asked"))
        let store = setupStore(asking: "asked")

        let demo = Task { @MainActor in store.setDemoMode(true) }
        await store.initializeWorkspace()
        await demo.value

        XCTAssertTrue(store.demoMode)
        XCTAssertNil(store.toast?.message)
    }

    private func setupStore(asking name: String) -> WorkspaceStore {
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIInstallation: { nil })
        store.profile = name
        return store
    }

    func testARefreshThatWaitedDoesNotCollectOnceDemoModeIsOn() async throws {
        addTeardownBlock {
            AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
        }
        for site in Site.allCases {
            let (collected, toast) = try await run(site, asking: DemoData.org.profile) {
                $0.setDemoMode(true)
            }

            XCTAssertEqual(collected, [], "\(site.rawValue) collected in demo mode")
            XCTAssertTrue(toast.contains("workspace changed"), "\(site.rawValue): \(toast)")
        }
    }

    func testARefreshThatWaitedCollectsTheWorkspaceItWasAskedFor() async throws {
        for site in Site.allCases {
            let (collected, _) = try await run(site, asking: "asked") { _ in }

            XCTAssertEqual(collected, ["asked"], site.rawValue)
        }
    }

    /// Starts `site` while a collect runs in this app, makes `change` while it waits, and
    /// returns the workspaces it collected and the toast it left. `holding` keeps that collect
    /// running until `site` has returned.
    private func run(
        _ site: Site, asking profile: String, holding: Bool = false,
        change: @escaping @MainActor (WorkspaceStore) -> Void
    ) async throws -> (collected: [String], toast: String) {
        _ = useTemporaryTickLock()
        _ = try temporaryWorkspacesRoot()
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = profile
        store.staleHeavyTiers = Array(CollectionTier.allCases)
        store.manualRefreshWait = 60
        store.manualRefreshPoll = 0.05
        let collected = Collected()

        WorkspaceStore.automaticCollectsRunning.withLock { $0 += 1 }
        let other = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            change(store)
            if !holding { WorkspaceStore.automaticCollectsRunning.withLock { $0 -= 1 } }
        }
        switch site {
        case .runHeavyTierRefresh:
            await store.runHeavyTierRefresh { name, _, _ in collected.add(name); return 0 }
        case .runTierRefresh:
            await store.runTierRefresh(Set(CollectionTier.allCases)) { name, _, _ in
                collected.add(name); return 0
            }
        case .runFirstCollect:
            await store.runFirstCollect { name, _ in collected.add(name); return 0 }
        }
        await other.value
        if holding { WorkspaceStore.automaticCollectsRunning.withLock { $0 -= 1 } }
        XCTAssertNil(store.globalStatus, site.rawValue)
        XCTAssertFalse(store.isWaitingForScheduledRun, site.rawValue)
        XCTAssertTrue(ManualRefreshRequest.pending() == .none, site.rawValue)
        return (collected.all, store.toast?.message ?? "")
    }

    private func temporaryWorkspacesRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RefreshAfterWait-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }
}
