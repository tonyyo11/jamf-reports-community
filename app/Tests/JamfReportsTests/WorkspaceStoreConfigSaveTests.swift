import XCTest
@testable import JamfReports

/// The Config screen writes every key it models from memory, so a save over a config.yaml
/// that changed on disk since the screen read it would put the old values back.
@MainActor
final class WorkspaceStoreConfigSaveTests: XCTestCase {
    private let profile = "typed-acme"
    private let typed = "thresholds:\n  stale_device_days: 30\noutput:\n  output_dir: Reports\n"

    private func makeStore(
        _ yaml: String? = nil
    ) async throws -> (store: WorkspaceStore, config: URL) {
        let manager = FileManager.default
        let root = manager.temporaryDirectory
            .appendingPathComponent("jrc-config-save-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
        let config = workspace.appendingPathComponent("config.yaml")
        try (yaml ?? typed).write(to: config, atomically: true, encoding: .utf8)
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
        try await store.loadConfig()
        return (store, config)
    }

    /// A reload that lands on another profile reads that profile's config; before, the
    /// screens kept the previous profile's (or the default) names until Config was opened.
    func testAReloadThatSwitchesProfileLoadsItsConfig() async throws {
        let (store, config) = try await makeStore()
        let other = config.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("typed-other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "compliance:\n  baseline_label: Other Baseline\n"
            .write(to: other.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let listed = [JamfCLIProfile(name: "typed-other", url: "", schedules: 0, status: .ok)]
        let switching = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] }, discoverProfiles: { listed }, jamfCLIInstallation: { nil })
        switching.profile = profile
        XCTAssertNil(switching.complianceBenchmarkLabel)
        _ = store

        switching.reloadFromDisk()
        for _ in 0..<200 where switching.complianceBenchmarkLabel == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(switching.profile, "typed-other")
        XCTAssertEqual(switching.complianceBenchmarkLabel, "Other Baseline")
    }

    func testLoadConfigReportingErrorReadsTheNamesTheScreensShow() async throws {
        let (store, config) = try await makeStore()
        try "compliance:\n  baseline_label: Typed Baseline\ndisplay:\n  percent_decimals: 0\n"
            .write(to: config, atomically: true, encoding: .utf8)

        await store.loadConfigReportingError()

        XCTAssertEqual(store.complianceBenchmarkLabel, "Typed Baseline")
        XCTAssertEqual(store.percentFormat, DisplayConfigLoader.percentFormat(profile: profile))
        XCTAssertNotEqual(store.percentFormat, .standard)
        XCTAssertNil(store.configError)
    }

    private func assertRefused(_ store: WorkspaceStore, _ message: String) async {
        do {
            try await store.saveConfig()
            XCTFail(message)
        } catch ConfigService.ConfigError.changedOnDisk {
        } catch {
            XCTFail("expected changedOnDisk, got \(error)")
        }
    }

    /// The store's own save, not the helper the pin tests call: a file prefix typed here is this
    /// Mac's choice, so the pin takes it and no drift is left for the key.
    func testASaveThatChangesTheFilePrefixConfirmsItOnThisMac() async throws {
        let (store, _) = try await makeStore(
            "shared_workspace:\n  enabled: true\noutput:\n  file_prefix: old\n")
        let appSupport = AppSupport.directory()
        let profile = profile
        addTeardownBlock {
            if let url = SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts, [],
            "first sight pins the file as it is")

        store.configState.filePrefix = "new"
        try await store.saveConfig()

        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.map(\.key), [],
            "the save confirmed the prefix it wrote")
        XCTAssertEqual(
            try ConfigService.load(profile: profile).state.filePrefix, "new")
    }

    /// The folders go through the same store save: a folder typed here is this Mac's choice.
    func testASaveThatChangesAFolderConfirmsItOnThisMac() async throws {
        for (yamlKey, edit) in [
            ("output_dir", { (state: inout ConfigState) in state.outputDir = "new" }),
            ("archive_dir", { (state: inout ConfigState) in state.archiveDir = "new" }),
        ] {
            let (store, _) = try await makeStore(
                "shared_workspace:\n  enabled: true\noutput:\n  \(yamlKey): old\n")
            let appSupport = AppSupport.directory()
            let profile = profile
            addTeardownBlock {
                if let url = SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            XCTAssertEqual(
                SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts, [],
                "first sight pins the file as it is: \(yamlKey)")

            edit(&store.configState)
            try await store.saveConfig()

            XCTAssertEqual(
                SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.map(\.key),
                [], "the save confirmed the folder it wrote: \(yamlKey)")
        }
    }

    /// The save leaves `file_prefix` out when the typed value is the default and the file has no
    /// such key, so the file reads as no prefix. A peer who removed the key leaves a drift the
    /// person then answers by typing the default: the confirmation takes what the file holds, not
    /// the typed text, or the drift stays with nothing the person can do about it.
    func testASaveThatTypesTheDefaultPrefixOverAPeersRemovedOneAnswersTheDrift() async throws {
        let (store, config) = try await makeStore(
            "shared_workspace:\n  enabled: true\noutput:\n  file_prefix: old\n")
        let appSupport = AppSupport.directory()
        let profile = profile
        addTeardownBlock {
            if let url = SharedConfigPin.storeURL(workspace: profile, appSupport: appSupport) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        XCTAssertEqual(SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts, [])
        try "shared_workspace:\n  enabled: true\n".write(
            to: config, atomically: true, encoding: .utf8)
        await store.loadConfigReportingError()
        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.map(\.key),
            [.filePrefix], "the peer's removal waits for a Confirm")

        store.configState.filePrefix = ExportNaming.defaultFilePrefix
        try await store.saveConfig()

        XCTAssertEqual(
            SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts.map(\.key), [],
            "typing the default is this Mac's answer")
    }

    func testASaveOverAFileEditedSinceLoadWritesNothing() async throws {
        let (store, config) = try await makeStore()
        let edited = typed.replacingOccurrences(of: "30", with: "45")
            + "# typed after the screen loaded\n"
        try edited.write(to: config, atomically: true, encoding: .utf8)
        store.configState.outputDir = "Edited in the app"

        await assertRefused(store, "a save over a hand edit must not write")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), edited)
    }

    /// A sync provider can restamp a file it did not change; the same text is not a change.
    func testANewDateOnTheSameTextStillSaves() async throws {
        let (store, config) = try await makeStore()
        let later = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: config.path)
        store.configState.staleDeviceDays = "45"

        try await store.saveConfig()
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8)
            .contains("stale_device_days: 45"))
    }

    func testOtherTextOfTheSameSizeIsAChange() async throws {
        let (store, config) = try await makeStore()
        let edited = typed.replacingOccurrences(of: "30", with: "45")
        XCTAssertEqual(edited.utf8.count, typed.utf8.count)
        try edited.write(to: config, atomically: true, encoding: .utf8)

        await assertRefused(store, "same size, other text: changed")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), edited)
    }

    /// The app's own writes move the baseline: a second save still writes.
    func testTheAppsOwnWritesDoNotCountAsChanges() async throws {
        let (store, config) = try await makeStore()
        store.configState.staleDeviceDays = "40"
        try await store.saveConfig()
        store.configState.staleDeviceDays = "41"
        try await store.saveConfig()

        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.contains("stale_device_days: 41"), text)
    }

    /// A block left as typed was not written, so what the screen added to it is not saved:
    /// the screen goes back to what the file holds rather than calling it saved.
    func testEntriesAddedToABlockLeftAsTypedAreNotKeptAsSaved() async throws {
        let (store, config) = try await makeStore(
            typed + "custom_eas:\n  Battery:\n    column: Battery\n")
        store.addCustomEA()
        store.addSecurityAgent()

        let report = try await store.saveConfig()

        XCTAssertEqual(report.keptBlocks, ["custom_eas"])
        XCTAssertEqual(store.configState.customEAs, [])
        XCTAssertTrue(store.customEAs.isEmpty, "the Custom EAs tab shows the file")
        XCTAssertEqual(store.configState.securityAgents.map(\.name), ["New Agent"],
                       "a block that was written keeps the new entry")
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertEqual(try ConfigService.load(profile: profile).state, store.configState)
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8)
            .contains("custom_eas:\n  Battery:\n    column: Battery\n"))
    }

    /// A `devices:` block typed as a list holds no setting the screen can set: the save keeps it,
    /// says so, and the screen goes back to what the file holds instead of calling the switch
    /// saved.
    func testTheSwitchOverADevicesBlockTypedAsAListIsSaidNotSaved() async throws {
        let (store, config) = try await makeStore(typed + "devices: []\n")
        store.configState.excludeUnmanaged = true

        let report = try await store.saveConfig()

        XCTAssertEqual(report.keptBlocks, ["devices"])
        XCTAssertTrue(report.notes.contains { $0.contains("devices") }, "\(report.notes)")
        XCTAssertFalse(store.configState.excludeUnmanaged, "the screen shows what the file holds")
        XCTAssertFalse(store.hasUnsavedChanges)
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).contains("devices: []"))
    }

    /// A load started for one workspace must not land on another: it passes the live profile after
    /// its awaits, so the other workspace's list would be built with the first one's rules. The
    /// profile's own load (`overviewHealthLoadKey` carries the profile) still runs.
    func testADeviceLoadStartedForAnotherProfileWritesNothingAndTheNewOneLoads() async throws {
        let (store, config) = try await makeStore()
        let other = config.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("typed-other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try typed.write(to: other.appendingPathComponent("config.yaml"), atomically: true,
                        encoding: .utf8)
        let before = store.overviewHealthLoadKey

        await store.loadFleetDevices(afterStart: { store.profile = "typed-other" })

        XCTAssertNotEqual(store.overviewHealthLoadKey, before, "a profile switch reloads Devices")
        XCTAssertEqual(
            store.fleetDevices.factReads, 0, "the load for the old profile wrote nothing")
        await store.loadFleetDevices()
        XCTAssertEqual(store.fleetDevices.factReads, 1, "the new profile's own load still runs")
    }

    /// The demo flip is part of the same load key as the profile, so a load that finishes after
    /// it must not read the new mode with the old mode's health and scope.
    func testADeviceLoadStartedBeforeTheDemoFlipWritesNothing() async throws {
        let (store, _) = try await makeStore()
        let before = store.overviewHealthLoadKey

        await store.loadFleetDevices(afterStart: { store.demoMode = true })

        XCTAssertNotEqual(store.overviewHealthLoadKey, before, "the demo flip reloads Devices")
        XCTAssertEqual(
            store.fleetDevices.factReads, 0, "the load from before the flip wrote nothing")
    }

    func testAReloadAfterARefusalLetsTheNextSaveWrite() async throws {
        let (store, config) = try await makeStore()
        try typed.replacingOccurrences(of: "Reports", with: "Typed Reports")
            .write(to: config, atomically: true, encoding: .utf8)
        store.configState.staleDeviceDays = "45"
        await assertRefused(store, "changed on disk")

        try await store.loadConfig()
        XCTAssertEqual(store.configState.outputDir, "Typed Reports")
        XCTAssertEqual(store.configState.staleDeviceDays, "30", "a reload drops unsaved edits")
        store.configState.staleDeviceDays = "45"
        try await store.saveConfig()

        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.contains("stale_device_days: 45"), text)
        XCTAssertTrue(text.contains("output_dir: Typed Reports"), text)
    }
}
