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

    /// An upgrade from before 2.8 whose item waits in Login Items: the old schedules do not run
    /// until it is approved, so the screens have to say the automation is off.
    func testAFirstLaunchWaitingForApprovalShowsTheAutomationOffBanner() async throws {
        let store = try await firstLaunchWithOnlyLegacyPlists(
            registrar: StubTickerRegistrar(status: .requiresApproval), beforeTheApply: {})

        XCTAssertEqual(store.tickerStatus, .requiresApproval)
        XCTAssertTrue(tickerDisabledBannerShouldShow(
            policy: AutomationPolicy(), hasHandBuilt: !(try ScheduleStore().read().isEmpty),
            tickerStatus: store.tickerStatus))
    }

    /// Every `swift test` on a Mac shares one preferences domain (the test tool's), so a second
    /// run in another checkout can set the "import done" flag between this test's setup and its
    /// apply. The flag this test reads is its own, so the other run changes nothing.
    func testAnotherTestProcessSettingTheImportFlagDoesNotSkipTheImport() async throws {
        try await firstLaunchWithOnlyLegacyPlists(beforeTheApply: {
            self.setInTheSharedDomain(ScheduleImport.defaultsKey)
        })
    }

    /// The preferences a test reads for the policy and the import flag are the process's own, and
    /// they start with the import done: a test that omits the agents folder cannot read or
    /// remove the real one.
    func testATestProcessReadsItsOwnPreferencesWithTheImportAlreadyDone() {
        XCTAssertFalse(AppSupport.defaults === UserDefaults.standard)
        XCTAssertTrue(AppSupport.defaults.bool(forKey: ScheduleImport.defaultsKey))
    }

    /// What another run's `defaults write` leaves in the shared domain, as this process sees it:
    /// a preferences file that the standard preferences search and the process's own do not. It
    /// is named by a temporary path, so it touches no domain another process reads.
    private func setInTheSharedDomain(_ key: String) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-shared-\(UUID().uuidString)").path
        UserDefaults(suiteName: path)?.set(true, forKey: key)
        let shared = UserDefaults.standard
        shared.addSuite(named: path)
        addTeardownBlock { shared.removeSuite(named: path) }
        XCTAssertTrue(shared.bool(forKey: key), "the shared domain reads as already imported")
    }

    @discardableResult
    private func firstLaunchWithOnlyLegacyPlists(
        registrar: StubTickerRegistrar = StubTickerRegistrar(),
        beforeTheApply: () throws -> Void
    ) async throws -> WorkspaceStore {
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
        let approvalPending = registrar.status == .requiresApproval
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

        XCTAssertEqual(try ScheduleStore().read().map(\.label), [label])
        XCTAssertEqual(registrar.registerCalls, approvalPending ? 0 : 1)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertFalse(ranOnMain.withLock { $0 }, "the import runs off the main actor")
        return store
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

    /// A guard: with the store unreadable the hand-built plist is not imported, and it is not
    /// among what the import removes, which is only the managed plists the policy owns.
    func testAnUnreadableStoreLeavesTheHandBuiltPlistOutOfTheRemoval() throws {
        try prepare()
        try FileManager.default.createDirectory(
            at: ScheduleStore().url, withIntermediateDirectories: false)
        func legacy(_ label: String) -> Schedule {
            Schedule(
                name: "m", profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
                mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true, launchAgentLabel: label)
        }
        let managed = try XCTUnwrap(ManagedAutomation.reservedLabels.sorted().first)
        let handBuilt = "\(LaunchAgentWriter.labelPrefix).alpha.nightly"
        let removed = OSAllocatedUnfairLock(initialState: [String]())
        let lines = OSAllocatedUnfairLock(initialState: [String]())

        WorkspaceStore.importLegacySchedulesIfNeeded(
            installed: { ([legacy(managed), legacy(handBuilt)], []) },
            remove: { labels in
                removed.withLock { $0 = labels }
                return LaunchAgentService.ConsolidationRemovalResult(
                    removed: labels, rejected: [], archiveDir: nil, notifyLabels: [])
            },
            log: { line in lines.withLock { $0.append(line) } })

        XCTAssertEqual(removed.withLock { $0 }, [managed])
        // The log line is what a person reads to learn what the import did: a schedule the
        // unreadable store kept it from writing is not an imported one.
        XCTAssertTrue(lines.withLock { $0 }.first?.contains("0 of 1 imported") == true,
                      "\(lines.withLock { $0 })")
        XCTAssertFalse(AppSupport.defaults.bool(forKey: ScheduleImport.defaultsKey), "tries again")
    }

    /// The import at launch has no screen: a list that was not valid data is copied aside by the
    /// first write, and one `[warn]` line in the log names the copy.
    func testAnImportOverAnInvalidStoreNamesTheCopyInOneWarning() throws {
        try prepare()
        let url = ScheduleStore().url
        try Data("not json".utf8).write(to: url)
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let found = ["alpha", "beta"].map { profile in
            Schedule(
                name: "n", profile: profile, schedule: "Daily 06:00", cadence: "daily",
                mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true,
                launchAgentLabel: "\(LaunchAgentWriter.labelPrefix).\(profile).nightly")
        }

        // The store's folder is the whole test process's: another test may have left a copy.
        let copyNames = {
            Set(try FileManager.default
                .contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
                .filter { $0.hasPrefix("schedules.json.broken-") })
        }
        let before = try copyNames()
        WorkspaceStore.importLegacySchedulesIfNeeded(
            installed: { (found, []) },
            remove: { _ in
                XCTFail("no managed plist to remove")
                return .init(removed: [], rejected: [], archiveDir: nil, notifyLabels: [])
            },
            log: { line in lines.withLock { $0.append(line) } })

        XCTAssertEqual(try ScheduleStore().read().count, 2)
        let copies = try copyNames().subtracting(before)
        XCTAssertEqual(copies.count, 1)
        let copy = url.deletingLastPathComponent()
            .appendingPathComponent(try XCTUnwrap(copies.first))
        XCTAssertEqual(try Data(contentsOf: copy), Data("not json".utf8))
        let logged = lines.withLock { $0 }
        XCTAssertEqual(logged.count, 1, "\(logged)")
        XCTAssertTrue(logged.first?.hasPrefix("[warn] ") == true, "\(logged)")
        XCTAssertTrue(logged.first?.contains(copy.lastPathComponent) == true, "\(logged)")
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
