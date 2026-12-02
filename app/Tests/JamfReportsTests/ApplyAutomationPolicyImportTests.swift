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
        let defaults = UserDefaults.standard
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
