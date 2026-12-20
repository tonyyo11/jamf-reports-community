import XCTest
@testable import JamfReports

/// A config.yaml that is there and does not load must not route as Jamf Pro in the GUI and the
/// shared paths either (CLI-only runs spec D10, the GUI half): the Pro gate, the manual collect,
/// the background refresh, the scheduled run and `ensureWorkspace` fail closed, while `backup`
/// keeps its local-storage run (#347).
@MainActor
final class UndecodableConfigGUITests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "broken"
    private let broken = "thresholds: not-a-mapping\n"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("undecodable-gui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        ProfileAuthMethod.invalidateCache()
        _ = useTemporaryTickLock()
    }

    override func tearDownWithError() throws {
        ProfileAuthMethod.invalidateCache()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var configURL: URL {
        ProfileService.workspaceURL(for: profile)!.appendingPathComponent("config.yaml")
    }

    private func write(_ yaml: String) throws {
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func linkDangling() throws {
        try FileManager.default.createSymbolicLink(
            atPath: configURL.path,
            withDestinationPath: root.appendingPathComponent("gone.yaml").path)
    }

    private func snapshots() -> [String] {
        let dir = ProfileService.workspaceURL(for: profile)!
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
        let found = FileManager.default.enumerator(atPath: dir.path)?.allObjects as? [String]
        return (found ?? []).filter { $0.hasSuffix(".json") }
    }

    // MARK: - The state

    func testReadMarksAFileThatDoesNotLoadAndADanglingLinkUnreadable() throws {
        XCTAssertNil(EnvironmentProfiles.read(workspace: profile).unreadable, "no file")
        try write("jamf_cli:\n  data_dir: jamf-cli-data\n")
        XCTAssertNil(EnvironmentProfiles.read(workspace: profile).unreadable, "a good file")

        try write(broken)
        let environment = EnvironmentProfiles.read(workspace: profile)
        XCTAssertEqual(environment.jamfPro, profile, "the slots stay the old-shape defaults")
        XCTAssertTrue(
            environment.unreadable?.detail?.contains("thresholds") == true,
            "\(String(describing: environment.unreadable))")
        XCTAssertTrue(environment.unreadableRefusal?.contains("thresholds") == true)

        try FileManager.default.removeItem(at: configURL)
        try linkDangling()
        let dangling = EnvironmentProfiles.read(workspace: profile)
        XCTAssertNotNil(dangling.unreadable, "a link to nothing is a config.yaml that cannot load")
        let detail = try XCTUnwrap(dangling.unreadable?.detail, "the link is named")
        XCTAssertTrue(detail.contains("is a link"), detail)
        XCTAssertFalse(detail.contains(root.path), "no path in the detail: \(detail)")
    }

    // MARK: - The Pro gate

    /// A config.yaml that is a link loop, or a link to a folder, is present and does not load.
    func testALinkLoopAndALinkToAFolderAreUnreadable() throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("a-folder", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: configURL.path, withDestinationPath: folder.path)
        XCTAssertNotNil(
            EnvironmentProfiles.read(workspace: profile).unreadable, "a link to a folder")
        try fm.removeItem(at: configURL)

        let loop = root.appendingPathComponent("loop.yaml")
        try fm.createSymbolicLink(atPath: loop.path, withDestinationPath: loop.path)
        try fm.createSymbolicLink(atPath: configURL.path, withDestinationPath: loop.path)
        XCTAssertNotNil(EnvironmentProfiles.read(workspace: profile).unreadable, "a link loop")
    }

    func testTheProGateRefusesAnUndecodableConfigWithTheDecodeError() async throws {
        try write(broken)
        let lines = Lines()
        let refusal = await CLIBridge.refusesProCommand(
            profile: profile, operation: "Health audit", onLine: { lines.add($0.text) },
            resolved: { _ in nil })
        XCTAssertTrue(
            refusal?.contains("config.yaml could not be parsed") == true, refusal ?? "nil")
        XCTAssertTrue(refusal?.contains("thresholds") == true, refusal ?? "nil")
        XCTAssertEqual(lines.all, ["[error] \(refusal ?? "")"])
    }

    /// `backup` of a Jamf Pro server does not stop for a typo (#347).
    func testBackupsGateLetsAnUndecodableConfigThroughOnlyForAProLogin() async throws {
        try write(broken)
        func gate(_ product: JamfCLIProduct?) async -> String? {
            await CLIBridge.refusesProCommand(
                profile: profile, operation: "Backup", onLine: nil, allowingUnreadable: true,
                resolved: { _ in
                    product.map {
                        var resolved = ProfileAuthMethod.Resolved(
                            authMethod: "oauth2", isTenantLevel: false)
                        resolved.product = $0
                        return resolved
                    }
                })
        }
        let pro = await gate(.pro)
        XCTAssertNil(pro)
        for other in [nil, .unknown, .school, .protect] as [JamfCLIProduct?] {
            let refusal = await gate(other)
            XCTAssertTrue(
                refusal?.contains("config.yaml could not be parsed") == true,
                "\(String(describing: other)): \(refusal ?? "nil")")
        }
    }

    func testTheDevicePageGateCarriesTheDecodeError() async throws {
        try write(broken)
        let gate = await DevicePageView.gate(profile: profile, demoMode: false)
        XCTAssertTrue(gate.contains("thresholds"), gate)
    }

    /// `audit` refuses before the auth probe, so nothing runs and the Platform audit
    /// (`audit-platform`) saves nothing.
    func testTheHealthAuditRefusesAndSavesNoPlatformAudit() async throws {
        try write(broken)
        let lines = Lines()
        do {
            _ = try await CLIBridge().audit(
                profile: profile, category: nil, onLine: { lines.add($0.text) })
            XCTFail("an undecodable config.yaml must refuse the audit")
        } catch let CLIBridgeError.wrongProduct(refusal) {
            XCTAssertTrue(refusal.contains("thresholds"), refusal)
        }
        XCTAssertEqual(snapshots(), [], "no audit and no audit-platform snapshot")
    }

    // MARK: - Collect

    /// The manual collect says what is wrong with config.yaml before it asks the login: with no
    /// jamf-cli the auth probe would otherwise be the first thing to stop it.
    func testTheManualCollectFailsOnAnUndecodableConfigBeforeTheAuthProbe() async throws {
        try write(broken)
        let lines = Lines()
        do {
            _ = try await CLIBridge().collect(
                profile: profile, force: true, onLine: { lines.add($0.text) })
            XCTFail("an undecodable config.yaml must fail the collect")
        } catch let CLIBridgeError.configLoadFailed(_, detail) {
            XCTAssertTrue(detail?.contains("thresholds") == true, "\(String(describing: detail))")
        }
        XCTAssertTrue(
            lines.all.contains { $0.hasPrefix("[error] config.yaml does not decode") },
            "\(lines.all)")
        XCTAssertEqual(snapshots(), [])
    }

    func testTheBackgroundRefreshStandsDownOnAnUndecodableConfig() async throws {
        try write(broken)
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] }, discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = profile
        let probes = Lines()
        store.resolveAuthMethod = { probes.add($0); return nil }
        let exit = try await store.runBackgroundRefresh(profile: profile, tier: .refresh)
        XCTAssertEqual(exit, 0, "stood down: the coordinator backs off, nothing ran")
        XCTAssertEqual(probes.all, [], "no auth probe")
        XCTAssertEqual(snapshots(), [], "no collect landed")
        let history = try WorkspacePaths.runHistoryDir(for: profile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path),
                       "no Run History record opened")
    }

    // MARK: - runSchedule

    /// A scheduled run on an undecodable config.yaml lands nothing, posts one failure card, and
    /// its run log names the key path without the workspace path or the "treating as Jamf Pro"
    /// fallback (the read that keeps the error, not `try?`).
    func testARunScheduleOnAnUndecodableConfigLandsNothing() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        try write(
            "notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
                + broken)
        let outcome = await runBrokenSchedule()
        XCTAssertEqual(outcome.outcome, .failed)
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertEqual(snapshots(), [], "nothing landed")
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        let log = runLogText()
        XCTAssertTrue(log.contains("config.yaml does not decode"), log)
        XCTAssertTrue(log.contains("thresholds"), log)
        XCTAssertFalse(log.contains(root.path), "the run log names no path: \(log)")
    }

    /// A config.yaml link, one that leads nowhere included, has no key path to show: the run log
    /// says the file is a link and what to do, and the path the error would have carried is not
    /// in it. The run exits 1 and lands nothing; it never falls back to the defaults.
    func testARunScheduleOnADanglingLinkLogsNoPath() async throws {
        try linkDangling()
        let outcome = await runBrokenSchedule()
        XCTAssertEqual(outcome.outcome, .failed)
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertEqual(snapshots(), [], "nothing landed")
        let log = runLogText()
        XCTAssertTrue(
            log.contains("config.yaml is a link, so the product cannot be told and nothing ran: "
                + "replace the link with a copy of the file"), log)
        XCTAssertFalse(log.contains(root.path), "the run log names no path: \(log)")
    }

    /// The jamf-cli-only run reads config.yaml itself (`ConfigLoader.load`) and has no routing
    /// refusal: a linked file still ends it with exit 1 and the link named, not as defaults, and
    /// the run record carries no path (`LoadError`'s own text names it).
    func testAJamfCLIOnlyRunOnALinkedConfigFailsNamingTheLink() async throws {
        let target = root.appendingPathComponent("outside.yaml")
        try "thresholds:\n  stale_device_days: 45\n".write(
            to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: configURL.path, withDestinationPath: target.path)
        let schedule = Schedule(
            name: "broken", profile: profile, schedule: "manual", cadence: "custom",
            mode: .jamfCLIOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.broken.jamf-cli-only")
        let outcome = await runSchedule(schedule, verbose: false)
        XCTAssertEqual(outcome.outcome, .failed)
        XCTAssertEqual(outcome.exitCode, 1)
        let log = runLogText()
        XCTAssertTrue(log.contains("config.yaml is a link, so the app did not read it"), log)
        XCTAssertFalse(log.contains(root.path), "the run record names no path: \(log)")
        XCTAssertFalse(log.contains("stale_device_days"), "the target was not read: \(log)")
    }

    private func runLogText() -> String {
        let dir = ProfileService.workspaceURL(for: profile)!
            .appendingPathComponent("automation/logs", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap {
            try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)
        }.joined(separator: "\n")
    }

    private func runBrokenSchedule() async -> ScheduleRunOutcome {
        let saved = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { "99.0.0" }
        defer { JamfCLIInstaller.installedVersionProbe = saved }
        let schedule = Schedule(
            name: "broken", profile: profile, schedule: "manual", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.broken.snapshot-only")
        return await runSchedule(schedule, verbose: false)
    }

    /// The refusal line, the run record and the webhook card name what is wrong with the file
    /// by key path, never by the error's text, which carries the workspace path.
    func testTheRefusalTextCarriesNoPath() async throws {
        let text = ConfigLoader.undecodableText(ConfigLoader.LoadError.fileNotFound(configURL))
        XCTAssertTrue(text.hasSuffix("the file may be corrupt"), text)
        XCTAssertFalse(text.contains(root.path), text)
        try linkDangling()
        let lines = Lines()
        do {
            _ = try await CLIBridge().collect(
                profile: profile, force: true, onLine: { lines.add($0.text) })
            XCTFail("a dangling config.yaml link must fail the collect")
        } catch CLIBridgeError.configLoadFailed {}
        XCTAssertFalse(lines.all.contains { $0.contains(root.path) }, "\(lines.all)")
        XCTAssertTrue(
            lines.all.contains { $0.hasSuffix("replace the link with a copy of the file") },
            "\(lines.all)")
    }

    /// A source switch is not written into a config.yaml that does not load: read as no config,
    /// the Protect-only check would pass.
    func testASourceSwitchIsRefusedOnAnUndecodableConfig() throws {
        try write(broken)
        XCTAssertThrowsError(
            try CollectSkipConfigWriter.setCollecting("sofa", false, profile: profile))
        XCTAssertThrowsError(
            try CollectSkipConfigWriter.setOptedIn(true, kind: "admin-accounts", profile: profile))
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), broken)
    }

    // MARK: - ensureWorkspace

    /// `fileExists` follows a link, so a dangling config.yaml link read as no config and the
    /// workspace was initialized over it.
    func testEnsureWorkspaceLeavesADanglingConfigLinkAlone() async throws {
        try linkDangling()
        let lines = Lines()
        do {
            try await CLIBridge().ensureWorkspace(
                profile: profile, onLine: { lines.add($0.text) })
            XCTFail("a dangling config.yaml link is not a workspace to initialize")
        } catch CLIBridgeError.directoryOperationFailed {}
        XCTAssertFalse(lines.all.contains { $0.contains("initializing workspace") }, "\(lines.all)")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent("gone.yaml").path),
            "nothing was created at the link target")
        XCTAssertTrue(linkSurvives())
    }

    // MARK: - A dangling link is a config.yaml everywhere it is checked

    private func linkSurvives() -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: configURL.path))
            == root.appendingPathComponent("gone.yaml").path
    }

    func testTheEnginesWorkspaceInitKeepsADanglingLink() throws {
        try linkDangling()
        try ReportEngine.initializeWorkspace(
            profile: profile, workspacesRoot: root, onLine: { _ in })
        XCTAssertTrue(linkSurvives(), "no scaffold replaced the link")
    }

    /// Kept, and said to be unreadable: onboarding does not call it a ready workspace
    /// (`OnboardingUnreadableConfigTests` drives the step).
    func testTheJamfCLIOnlyWorkspaceKeepsADanglingLink() throws {
        try linkDangling()
        XCTAssertThrowsError(try OnboardingFlow.createJamfCLIOnlyWorkspace(
            for: profile, as: .init(platform: true))) { error in
            guard case OnboardingFlow.FlowError.configUnreadable = error else {
                return XCTFail("expected configUnreadable, got \(error)")
            }
        }
        XCTAssertTrue(linkSurvives())
    }

    /// `save` and `saveBlock` check for a link with lstat before their `fileExists`, so a
    /// dangling link is refused and kept, never replaced by a write.
    func testTheConfigSavesRefuseADanglingLinkAndKeepIt() throws {
        let other = "other"
        let otherFolder = root.appendingPathComponent(other, isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        try "columns: {}\nthresholds: {}\noutput:\n  output_dir: Reports\n".write(
            to: otherFolder.appendingPathComponent("config.yaml"), atomically: true,
            encoding: .utf8)
        let loaded = try ConfigService.load(profile: other, workspaceRoot: root)
        try linkDangling()
        func refusedAsALink(_ body: () throws -> Void, _ what: String) {
            XCTAssertThrowsError(try body(), what) { error in
                guard case ConfigService.ConfigError.symlinkDestination = error else {
                    return XCTFail("\(what): expected symlinkDestination, got \(error)")
                }
            }
        }
        refusedAsALink({
            _ = try ConfigService.save(
                profile: profile, state: loaded.state, existingDocument: loaded.document,
                workspaceRoot: root)
        }, "save")
        refusedAsALink({
            _ = try ConfigService.saveBlock(key: "notify", profile: profile) { _ in }
        }, "saveBlock")
        XCTAssertTrue(linkSurvives())
    }

    /// `ProfilesConfigWriter.save` reads the config before it writes: a dangling link is a
    /// config that does not load, not no config. Read as none, the write went on to seed one
    /// and asked for the workspace's login first.
    func testTheProfilesWriterRefusesADanglingLinkBeforeAskingForTheLogin() throws {
        try linkDangling()
        var asked = false
        XCTAssertThrowsError(try ProfilesConfigWriter.save(
            .platform, to: profile, workspace: profile,
            workspaceAuth: { _ in asked = true; return nil })) { error in
            guard case .configDoesNotLoad? = error as? ProfilesConfigWriter.WriteError else {
                return XCTFail("expected configDoesNotLoad, got \(error)")
            }
        }
        XCTAssertFalse(asked, "the login is not asked for on a config that does not load")
        XCTAssertTrue(linkSurvives())
    }

    /// The create is exclusive: whatever is at config.yaml when it lands (a peer's synced file, a
    /// link) is kept, and the call answers nil instead of replacing it.
    func testTheMinimalConfigIsCreatedOnlyWhereNothingIs() throws {
        let kind = ProfilesConfigWriter.NewWorkspace.of(profile)
        XCTAssertNotNil(try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: kind))
        let first = try String(contentsOf: configURL, encoding: .utf8)
        let peer = "jamf_cli:\n  profile: peer\n"
        try peer.write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertNil(try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: kind))
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), peer)
        XCTAssertNotEqual(first, peer)
        try FileManager.default.removeItem(at: configURL)
        try linkDangling()
        XCTAssertNil(try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: kind))
        XCTAssertTrue(linkSurvives())
    }

    /// A folder this user cannot search holds a config.yaml that cannot be read, not no
    /// config.yaml: present, so the load throws and nothing routes as Jamf Pro or creates one.
    func testAnUnsearchableFolderIsNotAnAbsentConfig() throws {
        let folder = ProfileService.workspaceURL(for: profile)!
        try write("jamf_cli:\n  data_dir: jamf-cli-data\n")
        chmod(folder.path, 0o000)
        defer { chmod(folder.path, 0o700) }
        guard access(configURL.path, F_OK) != 0 else {
            throw XCTSkip("runs as a user that can search it")
        }
        XCTAssertTrue(ConfigLoader.isPresent(configURL))
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: configURL))
        chmod(folder.path, 0o700)
        XCTAssertFalse(ConfigLoader.isPresent(folder.appendingPathComponent("gone/config.yaml")),
                       "ENOTDIR or ENOENT under a searchable parent is absent")
    }

    /// A caller that changes something on the answer (the permissions sweep) must not take a
    /// folder this user cannot search for a workspace; any other failure is neither absent nor
    /// present, so the caller fails on it and tries again.
    func testTheLookupSeparatesPresentAbsentUnsearchableAndFailed() throws {
        let folder = ProfileService.workspaceURL(for: profile)!
        try write("jamf_cli:\n  data_dir: jamf-cli-data\n")
        XCTAssertEqual(ConfigLoader.lookup(configURL), .present)
        XCTAssertEqual(ConfigLoader.lookup(folder.appendingPathComponent("gone.yaml")), .absent)
        let loop = folder.appendingPathComponent("loop")
        try FileManager.default.createSymbolicLink(atPath: loop.path, withDestinationPath: "loop")
        XCTAssertEqual(
            ConfigLoader.lookup(loop.appendingPathComponent("config.yaml")), .failed(ELOOP),
            "ELOOP is a failure that may pass, so the sweep fails on it and tries again")
        XCTAssertTrue(ConfigLoader.isPresent(loop.appendingPathComponent("config.yaml")))
        chmod(folder.path, 0o000)
        defer { chmod(folder.path, 0o700) }
        guard access(configURL.path, F_OK) != 0 else {
            throw XCTSkip("runs as a user that can search it")
        }
        XCTAssertTrue(ConfigLoader.isPresent(configURL))
        XCTAssertEqual(ConfigLoader.lookup(configURL), .unsearchable)
        chmod(folder.path, 0o700)
        try FileManager.default.removeItem(at: configURL)
        try linkDangling()
        XCTAssertEqual(ConfigLoader.lookup(configURL), .present, "a dangling link is an entry")
    }

    func testTheProfileReaderAndWorkspaceListSeeADanglingLink() throws {
        try linkDangling()
        XCTAssertTrue(ConfigLoader.read(profile: profile).unreadable)
        XCTAssertTrue(ProfileService.hasWorkspace(profile, under: root))
        // The folder scan that finds a case variant: a link is a workspace's config.yaml.
        XCTAssertEqual(ProfileService.caseVariantWorkspace(of: profile.uppercased()), profile)
        // The local-only listing: a workspace no jamf-cli profile names.
        XCTAssertEqual(ProfileService.localOnlyWorkspaces(under: root, cliNames: []), [profile])
        // A config.yaml it cannot read applies the pin (`SharedConfigPin.pathOverrides`), so the
        // data-folder read answers the default folder for it instead of erroring.
        XCTAssertEqual(
            try WorkspacePaths.dataDir(workspace: ProfileService.workspaceURL(for: profile)!)
                .lastPathComponent,
            "jamf-cli-data")
    }

    func testTheConfigResetMovesADanglingLinkAside() async throws {
        try linkDangling()
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        let failure = await store.restoreDefaultConfig()
        XCTAssertNil(failure)
        let names = try FileManager.default.contentsOfDirectory(
            atPath: ProfileService.workspaceURL(for: profile)!.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("config.yaml.broken-") }, "\(names)")
    }

    /// A config.yaml that is a link to a file elsewhere: the reset moves the link, never the
    /// file it points at, and leaves that file as it was.
    func testTheConfigResetMovesALiveLinkNotItsTarget() async throws {
        let target = root.appendingPathComponent("outside.yaml")
        try "jamf_cli:\n  data_dir: jamf-cli-data\n".write(
            to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: configURL.path, withDestinationPath: target.path)
        let store = WorkspaceStore(demoMode: false)
        store.profile = profile
        let failure = await store.restoreDefaultConfig()
        XCTAssertNil(failure)
        let workspace = ProfileService.workspaceURL(for: profile)!
        let moved = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: workspace.path)
                .first { $0.hasPrefix("config.yaml.broken-") })
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(
                atPath: workspace.appendingPathComponent(moved).path), target.path,
            "the link itself moved")
        XCTAssertEqual(
            try String(contentsOf: target, encoding: .utf8),
            "jamf_cli:\n  data_dir: jamf-cli-data\n", "its target is untouched")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: configURL.path),
                     "the new config.yaml is a file of its own")
    }

    func testTheSchoolStaleCutOffWarnsOnADanglingLink() throws {
        try linkDangling()
        let lines = Lines()
        let days = ReportEngine.schoolStaleDays(profile: profile, onLine: { lines.add($0.text) })
        XCTAssertEqual(days, 30)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("[warn] School summary") }, "\(lines.all)")
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
