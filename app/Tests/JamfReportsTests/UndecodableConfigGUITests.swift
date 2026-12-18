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
        XCTAssertNil(dangling.unreadable?.detail, "no path in the detail")
    }

    // MARK: - The Pro gate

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
        store.resolveAuthMethod = { _ in nil }
        let exit = try await store.runBackgroundRefresh(profile: profile, tier: .refresh)
        XCTAssertEqual(exit, 0, "stood down: the coordinator backs off, nothing ran")
        let runs = try? FileManager.default.contentsOfDirectory(
            atPath: WorkspacePaths.runHistoryDir(for: profile).path)
        XCTAssertEqual(runs ?? [], [], "no Run History record opened")
    }

    // MARK: - runSchedule

    /// A scheduled run on an undecodable config.yaml lands nothing and posts one failure card.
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
        } catch {}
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

    func testTheJamfCLIOnlyWorkspaceKeepsADanglingLink() throws {
        try linkDangling()
        XCTAssertFalse(try OnboardingFlow.createJamfCLIOnlyWorkspace(
            for: profile, as: .init(platform: true)))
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

    func testTheProfileReaderAndWorkspaceListSeeADanglingLink() throws {
        try linkDangling()
        XCTAssertTrue(ConfigLoader.read(profile: profile).unreadable)
        XCTAssertTrue(ProfileService.hasWorkspace(profile, under: root))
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
