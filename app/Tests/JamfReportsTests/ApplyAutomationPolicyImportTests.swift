import Foundation
import os
import XCTest
@testable import JamfReports

/// L50: `applyAutomationPolicy` runs the legacy-plist import off the main actor and still
/// reads its result before deciding whether the background item stays registered.
@MainActor
final class ApplyAutomationPolicyImportTests: XCTestCase {
    private var agents: URL!

    /// A temp agents folder, the import not yet done and no stored policy or schedules; all put
    /// back afterwards.
    private func prepare() throws {
        agents = FileManager.default.temporaryDirectory
            .appendingPathComponent("apply-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let defaults = AppSupport.defaults
        let savedPolicy = defaults.object(forKey: AutomationPolicy.storageKey)
        let savedImport = defaults.object(forKey: ScheduleImport.defaultsKey)
        defaults.removeObject(forKey: AutomationPolicy.storageKey)
        defaults.removeObject(forKey: ScheduleImport.defaultsKey)
        let store = ScheduleStore()
        let agents = agents!
        addTeardownBlock {
            try? FileManager.default.removeItem(at: agents)
            try? FileManager.default.removeItem(at: store.url)
            defaults.set(savedPolicy, forKey: AutomationPolicy.storageKey)
            defaults.set(savedImport, forKey: ScheduleImport.defaultsKey)
        }
        try? FileManager.default.removeItem(at: store.url)
    }

    /// A first launch after an upgrade from before 2.8, with only a hand-built legacy plist:
    /// the import fills the store before `wantsTicker` reads it, so the item is registered.
    func testAFirstLaunchWithOnlyLegacyPlistsKeepsTheBackgroundItemRegistered() async throws {
        try await firstLaunchWithOnlyLegacyPlists(beforeTheApply: {})
    }

    /// Every `swift test` on a Mac shares one preferences domain (the test tool's), so a second
    /// run in another checkout can set the "import done" flag between this test's setup and its
    /// apply. The flag this test reads is its own, so the other run changes nothing.
    func testAnotherTestProcessSettingTheImportFlagDoesNotSkipTheImport() async throws {
        try await firstLaunchWithOnlyLegacyPlists(beforeTheApply: {
            try self.setInTheSharedDomainFromAnotherProcess(ScheduleImport.defaultsKey)
        })
    }

    /// The preferences a test reads for the policy and the import flag are the process's own, and
    /// they start with the import done: a test that omits the agents folder cannot read or
    /// remove the real one.
    func testATestProcessReadsItsOwnPreferencesWithTheImportAlreadyDone() {
        XCTAssertFalse(AppSupport.defaults === UserDefaults.standard)
        XCTAssertTrue(AppSupport.defaults.bool(forKey: ScheduleImport.defaultsKey))
    }

    /// `defaults write` in a child process, as a second test run would, then waits until this
    /// process sees it in `UserDefaults.standard`; the value is put back afterwards.
    private func setInTheSharedDomainFromAnotherProcess(_ key: String) throws {
        let domain = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let standard = UserDefaults.standard
        let saved = standard.object(forKey: key)
        addTeardownBlock { standard.set(saved, forKey: key) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        child.arguments = ["write", domain, key, "-bool", "true"]
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        let deadline = Date().addingTimeInterval(5)
        while !standard.bool(forKey: key), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(standard.bool(forKey: key), "the child's write reached the shared domain")
    }

    private func firstLaunchWithOnlyLegacyPlists(
        beforeTheApply: () throws -> Void
    ) async throws {
        try prepare()
        let label = "\(LaunchAgentWriter.labelPrefix).alpha.daily-report"
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports",
                "--scheduled-run", "--profile", "alpha", "--mode", "snapshot-only",
            ],
            "StartCalendarInterval": ["Hour": 6, "Minute": 0],
        ], format: .xml, options: 0).write(to: agents.appendingPathComponent("\(label).plist"))
        _ = useTemporaryTickLock()
        let registrar = StubTickerRegistrar()
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: registrar, jamfCLIProfileNames: { [] },
            discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.resolveAuthMethod = { _ in nil }
        let agents = agents!
        let ranOnMain = OSAllocatedUnfairLock(initialState: true)
        store.importLegacySchedules = {
            ranOnMain.withLock { $0 = Thread.isMainThread }
            WorkspaceStore.importLegacySchedulesIfNeeded(
                installed: { LaunchAgentService.installedLegacy(in: agents) })
        }
        try beforeTheApply()

        await store.applyAutomationPolicy()

        XCTAssertEqual(ScheduleStore().load().map(\.label), [label])
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertFalse(ranOnMain.withLock { $0 }, "the import runs off the main actor")
    }

    /// Two overlapping calls share one import: the second awaits the one in flight.
    func testOverlappingCallsRunOneImport() async throws {
        try prepare()
        _ = useTemporaryTickLock()
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] },
            discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.resolveAuthMethod = { _ in nil }
        let imports = OSAllocatedUnfairLock(initialState: 0)
        store.importLegacySchedules = {
            imports.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.3)
        }

        async let first: Void = store.applyAutomationPolicy()
        async let second: Void = store.applyAutomationPolicy()
        _ = await (first, second)
        XCTAssertEqual(imports.withLock { $0 }, 1)
        XCTAssertNil(store.legacyImportTask, "a later call starts its own import")
    }

    /// L51: the import's removal of managed plists is one line with its counts.
    func testTheImportLogsWhatItRemovedAndKept() throws {
        try prepare()
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let managed = ManagedAutomation.reservedLabels.sorted()
        let found = managed.prefix(2).map { label in
            Schedule(
                name: "m", profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
                mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true, launchAgentLabel: label)
        }
        WorkspaceStore.importLegacySchedulesIfNeeded(
            installed: { (found, []) },
            remove: { labels in
                LaunchAgentService.ConsolidationRemovalResult(
                    removed: [labels[0]], rejected: Array(labels.dropFirst()), archiveDir: nil,
                    notifyLabels: [labels[0]])
            },
            log: { line in lines.withLock { $0.append(line) } })
        let logged = lines.withLock { $0 }
        XCTAssertEqual(logged.count, 1)
        XCTAssertTrue(logged.first?.contains("removed 1, kept 1") == true, logged.first ?? "")
        XCTAssertTrue(logged.first?.contains(managed[0]) == true, "names the --notify label")
    }
}
