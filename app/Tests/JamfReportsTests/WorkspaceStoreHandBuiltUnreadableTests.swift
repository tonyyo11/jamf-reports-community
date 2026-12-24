import XCTest
@testable import JamfReports

/// The store keeps why the hand-built schedules are missing next to the list it built them
/// into, at every place it builds the list: launch, Refresh, a profile switch and demo mode.
/// A place that forgot the reason would show counts for a list nobody read, or "not listed"
/// over demo rows, and the unit tests of the text would still pass.
@MainActor
final class WorkspaceStoreHandBuiltUnreadableTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-hand-built-\(UUID().uuidString)", isDirectory: true)
        for name in ["alpha", "beta"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true)
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let defaults = AppSupport.defaults
        let savedImport = defaults.object(forKey: ScheduleImport.defaultsKey)
        let savedPolicy = defaults.object(forKey: AutomationPolicy.storageKey)
        defaults.set(true, forKey: ScheduleImport.defaultsKey)
        defaults.removeObject(forKey: AutomationPolicy.storageKey)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            defaults.set(savedImport, forKey: ScheduleImport.defaultsKey)
            defaults.set(savedPolicy, forKey: AutomationPolicy.storageKey)
            try? FileManager.default.removeItem(at: self.root)
        }
    }

    private func makeStore() -> WorkspaceStore {
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] },
            discoverProfiles: {
                ["alpha", "beta"].map {
                    JamfCLIProfile(name: $0, url: "", schedules: 0, status: .idle)
                }
            },
            jamfCLIInstallation: { nil })
        store.resolveAuthMethod = { _ in nil }
        store.importLegacySchedules = {}
        return store
    }

    private func handBuilt() throws -> ScheduleRecord {
        try XCTUnwrap(ScheduleRecord(schedule: Schedule(
            name: "nightly", profile: "alpha", schedule: "Daily 06:20", cadence: "daily",
            mode: .jamfCLIFull, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true, tiers: [.refresh, .scan])))
    }

    /// A schedule list that exists and cannot be decoded.
    private func breakTheList() throws {
        let store = ScheduleStore()
        try store.save([])
        try Data("not json".utf8).write(to: store.url)
    }

    func testAnUnreadableListIsKeptAtLaunchAndClearedByARefreshThatReadsIt() throws {
        try breakTheList()
        let store = makeStore()
        XCTAssertNotNil(store.handBuiltUnreadable, "launch")

        try ScheduleStore().save([handBuilt()])
        store.reloadFromDisk(refreshesHealth: false)
        XCTAssertNil(store.handBuiltUnreadable, "a Refresh that reads the list")
        XCTAssertTrue(store.schedules.contains { $0.name == "nightly" })

        try breakTheList()
        store.reloadFromDisk(refreshesHealth: false)
        XCTAssertNotNil(store.handBuiltUnreadable, "a Refresh that cannot")
        XCTAssertFalse(store.schedules.contains { $0.name == "nightly" })
    }

    func testASwitchReadsTheListAgainAndKeepsItsReason() throws {
        try breakTheList()
        let store = makeStore()
        try ScheduleStore().save([handBuilt()])
        XCTAssertNotNil(store.handBuiltUnreadable, "still the launch's reading")

        store.setProfile("beta")
        XCTAssertNil(store.handBuiltUnreadable, "a switch that reads the list")

        try breakTheList()
        store.setProfile("alpha")
        XCTAssertNotNil(store.handBuiltUnreadable, "a switch that cannot")
    }

    func testDemoModeHasNoReasonAndLeavingItReadsTheListAgain() throws {
        try breakTheList()
        let store = makeStore()
        XCTAssertNotNil(store.handBuiltUnreadable)

        store.setDemoMode(true)
        XCTAssertNil(store.handBuiltUnreadable, "demo rows are not a list that failed to read")

        store.setDemoMode(false)
        XCTAssertNotNil(store.handBuiltUnreadable, "the live list is read again, unreadable")
        let toast = try XCTUnwrap(store.toast)
        XCTAssertTrue(
            toast.message.contains("Could not remove the demo schedules"), toast.message)
        XCTAssertEqual(toast.style, .warning, "a failure is not shown as a success")
    }
}
