import Foundation
import XCTest
@testable import JamfReports

/// Leaving demo mode removes nothing from disk. Versions before 2.8.1 could create a workspace
/// under the demo's name while in demo mode; it stays until someone removes it.
@MainActor
final class OnboardingDemoExitTests: XCTestCase {

    // `nonisolated(unsafe)`: the combination FirstLaunchChooserBehaviorTests
    // uses for a @MainActor XCTestCase with stored properties set in setUp.
    private nonisolated(unsafe) var testRoot: URL!
    private nonisolated(unsafe) var workspacesRoot: URL!

    override func setUp() {
        super.setUp()
        testRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("OnboardingDemoExit-\(UUID().uuidString)", isDirectory: true)
        workspacesRoot = testRoot.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: workspacesRoot, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        AppSupport.defaults.set(true, forKey: WorkspaceStore.forceDemoModeKey)
    }

    override func tearDown() {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
        if let testRoot {
            try? FileManager.default.removeItem(at: testRoot)
        }
        super.tearDown()
    }

    /// A workspace folder, with a config.yaml when it should be discovered.
    private func makeWorkspace(_ profile: String, withConfig: Bool) throws -> URL {
        let dir = workspacesRoot.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(withConfig ? "config.yaml" : "leftover.log")
        try Data("jamf_cli:\n  profile: \"\(profile)\"\n".utf8).write(to: file)
        return dir
    }

    private func demoSchedule() throws -> ScheduleRecord {
        try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: "nightly", profile: DemoData.org.profile, schedule: "Daily 06:20",
            cadence: "daily", mode: .jamfCLIFull, next: "—", last: "—", lastStatus: .ok,
            artifacts: [], enabled: true, tiers: [.refresh])))
    }

    /// The folder holds only a config and jamf-cli lists no profile of the name, so nothing on
    /// disk shows whose it is. It stays, and so does a schedule under its name.
    func testLeavingDemoRemovesNoWorkspaceOrSchedule() throws {
        let workspace = try makeWorkspace(DemoData.org.profile, withConfig: true)
        let schedules = ScheduleStore()
        try schedules.save([try demoSchedule()])
        let store = WorkspaceStore(demoMode: true)

        store.setDemoMode(false)

        XCTAssertFalse(store.demoMode)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: workspace.appendingPathComponent("config.yaml").path))
        XCTAssertEqual(schedules.loadOrEmpty().map(\.workspace), [DemoData.org.profile])
    }

    /// An app that started in demo mode has no workspace to go back to.
    func testLeavingADemoTheAppStartedInPicksAsALaunchDoes() throws {
        _ = try makeWorkspace("acme", withConfig: true)
        _ = try makeWorkspace(DemoData.org.profile, withConfig: true)
        let store = WorkspaceStore(demoMode: true)

        store.setDemoMode(false)

        XCTAssertFalse(store.demoMode)
        XCTAssertEqual(store.profile, "acme")
    }

    func testFinishingSetupFromDemoOpensTheNewWorkspace() async throws {
        _ = try makeWorkspace("acme", withConfig: true)
        _ = try makeWorkspace("beta", withConfig: true)
        let leftover = try makeWorkspace(DemoData.org.profile, withConfig: true)
        let schedules = ScheduleStore()
        try schedules.save([try demoSchedule()])
        let store = WorkspaceStore(demoMode: true)
        let flow = OnboardingFlow()
        flow.profileName = "beta"
        flow.automation.enabled = false

        await flow.finishSetup(in: store)

        XCTAssertFalse(AppSupport.defaults.bool(forKey: WorkspaceStore.forceDemoModeKey))
        XCTAssertFalse(store.demoMode, "the new real profile must replace the demo")
        XCTAssertEqual(store.profile, "beta")
        XCTAssertTrue(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertEqual(schedules.loadOrEmpty().map(\.workspace), [DemoData.org.profile])
    }

    /// The profile keeps its name, so no switch drops the demo's notes.
    func testLeavingTheDemoUnderItsOwnNameDropsItsToasts() throws {
        _ = try makeWorkspace(DemoData.org.profile, withConfig: true)
        let store = WorkspaceStore(demoMode: true)
        store.toast = Toast(message: "about the demo", style: .warning)
        AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)

        store.reloadFromDisk(refreshesHealth: false)

        XCTAssertFalse(store.demoMode)
        XCTAssertNil(store.toast)
    }

    func testANewProfileNamedLikeTheDemoKeepsItsWorkspace() async throws {
        _ = try makeWorkspace("acme", withConfig: true)
        let workspace = try makeWorkspace(DemoData.org.profile, withConfig: true)
        let store = WorkspaceStore(demoMode: true)
        let flow = OnboardingFlow()
        flow.profileName = DemoData.org.profile
        flow.automation.enabled = false

        await flow.finishSetup(in: store)

        XCTAssertFalse(AppSupport.defaults.bool(forKey: WorkspaceStore.forceDemoModeKey))
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertFalse(store.demoMode)
        XCTAssertEqual(store.profile, DemoData.org.profile)
    }

    /// Entering demo mode swaps in the demo's config. Leaving it has to drop that config, or
    /// the demo's agent and benchmark label the live screens and score real Macs.
    func testLeavingDemoDropsTheDemoConfig() throws {
        _ = try makeWorkspace("acme", withConfig: true)
        let store = WorkspaceStore(demoMode: true)
        XCTAssertEqual(store.configState, DemoData.configState)

        store.setDemoMode(false)

        XCTAssertFalse(store.demoMode)
        XCTAssertNotEqual(store.configState, DemoData.configState,
                          "the demo config must not outlive demo mode")
    }

    /// Turning demo mode off goes back to the workspace open before it, not the first one.
    func testLeavingDemoReturnsToTheWorkspaceOpenBeforeIt() throws {
        AppSupport.defaults.set(false, forKey: WorkspaceStore.forceDemoModeKey)
        _ = try makeWorkspace("alpha", withConfig: true)
        _ = try makeWorkspace("bravo", withConfig: true)
        let store = WorkspaceStore(demoMode: false)
        store.profile = "bravo"
        store.setDemoMode(true)
        store.setDemoMode(false)
        XCTAssertEqual(store.profile, "bravo")
    }
}

