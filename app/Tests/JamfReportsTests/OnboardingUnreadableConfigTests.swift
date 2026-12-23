import XCTest
@testable import JamfReports

/// Onboarding tells "folder created" from "workspace ready": a config.yaml already in the
/// workspace is kept, and one that does not load stops the step before credentials, not at First
/// Report after they were entered. The no-op for an existing config also writes nothing, so a
/// folder that cannot take a new file does not turn it into a failure.
@MainActor
final class OnboardingUnreadableConfigTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "broken"
    private let broken = "thresholds: not-a-mapping\n"
    private let good = "jamf_cli:\n  data_dir: jamf-cli-data\n"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("onboarding-unreadable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        // A test below makes a folder read-only. `workspace` resolves under the test root only
        // while the variable is set, so the variable goes last.
        for url in [workspace, root].compactMap({ $0 }) {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: url.path)
        }
        try? FileManager.default.removeItem(at: root)
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try super.tearDownWithError()
    }

    // nonisolated: the tear-down below reads it, and Swift 6.1 rejects a main-actor read there.
    nonisolated private var workspace: URL! { ProfileService.workspaceURL(for: profile) }
    private var configURL: URL { workspace.appendingPathComponent("config.yaml") }

    private func makeWorkspace(config: String? = nil) throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        if let config { try config.write(to: configURL, atomically: true, encoding: .utf8) }
    }

    private func linkDangling() throws {
        try makeWorkspace()
        try FileManager.default.createSymbolicLink(
            atPath: configURL.path,
            withDestinationPath: root.appendingPathComponent("gone.yaml").path)
    }

    private func flow() -> OnboardingFlow {
        let flow = OnboardingFlow()
        flow.profileName = profile
        flow.productPath = .pro
        return flow
    }

    private func assertUnreadable(_ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { error in
            guard case OnboardingFlow.FlowError.configUnreadable(let name, _) = error else {
                return XCTFail("expected configUnreadable, got \(error)", line: line)
            }
            XCTAssertEqual(name, profile, line: line)
        }
    }

    // MARK: - The step

    func testAKeptConfigThatDoesNotLoadStopsTheStepAndLeavesTheFileAlone() throws {
        try makeWorkspace(config: broken)
        let flow = flow()
        assertUnreadable { try flow.createWorkspace() }
        XCTAssertFalse(flow.workspaceCreated, "the folder exists, the workspace is not ready")
        XCTAssertFalse(flow.configsWritten.contains(profile))
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), broken)
    }

    func testADanglingLinkAtConfigYamlStopsTheStepAndSurvives() throws {
        try linkDangling()
        let flow = flow()
        XCTAssertThrowsError(try flow.createWorkspace()) {
            guard case OnboardingFlow.FlowError.configUnreadable(_, let detail) = $0 else {
                return XCTFail("expected configUnreadable, got \($0)")
            }
            XCTAssertTrue(detail?.contains("is a link") == true, "names the link: \(detail ?? "nil")")
            XCTAssertFalse(detail?.contains(root.path) == true, "no path: \(detail ?? "nil")")
        }
        XCTAssertFalse(flow.workspaceCreated)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: configURL.path),
            root.appendingPathComponent("gone.yaml").path, "the link was not replaced")
    }

    func testAKeptConfigThatLoadsIsReadyAndNotRewritten() throws {
        try makeWorkspace(config: good)
        let flow = flow()
        try flow.createWorkspace()
        XCTAssertTrue(flow.workspaceCreated)
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), good)
    }

    func testANewWorkspaceIsCreatedAndReady() throws {
        let flow = flow()
        try flow.createWorkspace()
        XCTAssertTrue(flow.workspaceCreated)
        XCTAssertTrue(flow.configsWritten.contains(profile))
        XCTAssertNotNil(try ConfigLoader.loadIfPresent(from: configURL))
    }

    /// The same seam serves Add environments, whose note then says the workspace could not be
    /// made instead of calling a workspace with an unreadable config ready.
    func testAddEnvironmentsProvisioningRefusesAnUnreadableKeptConfigToo() throws {
        try makeWorkspace(config: broken)
        assertUnreadable {
            try OnboardingFlow.createJamfCLIOnlyWorkspace(for: profile, as: .init(platform: true))
        }
    }

    /// `createProtectOnlyEnvironment` is the one place that throws `.workspaceHasConfig`: a
    /// config.yaml already there is kept as it is, and the refusal says so.
    func testAProtectOnlyEnvironmentOverAnExistingConfigIsRefusedAndLeftAlone() throws {
        try makeWorkspace(config: good)
        let support = root.appendingPathComponent("support", isDirectory: true)
        XCTAssertThrowsError(
            try OnboardingFlow.createProtectOnlyEnvironment(login: profile, appSupport: support)
        ) { error in
            guard case OnboardingFlow.FlowError.workspaceHasConfig(let name) = error else {
                return XCTFail("expected workspaceHasConfig, got \(error)")
            }
            XCTAssertEqual(name, profile)
            let text = error.localizedDescription
            XCTAssertTrue(text.hasSuffix("That config.yaml was left as it is."), text)
            XCTAssertFalse(error.localizedDescription.contains("Nothing was changed"))
        }
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), good)
    }

    func testTheRefusalNamesTheWorkspaceAndTheKeyPathNotThePath() throws {
        try makeWorkspace(config: broken)
        let flow = flow()
        do {
            try flow.createWorkspace()
            XCTFail("expected a refusal")
        } catch {
            let text = error.localizedDescription
            XCTAssertTrue(text.contains(profile), text)
            XCTAssertTrue(text.contains("thresholds"), text)
            XCTAssertFalse(text.contains(root.path), "a path is not shown")
        }
        let linked = OnboardingFlow.FlowError.configUnreadable(workspace: "w", detail: nil)
        XCTAssertTrue(linked.localizedDescription.hasPrefix("w already has a config.yaml"))
    }

    /// The step has made the folders and tightened their permissions before it reads the kept
    /// file, so "nothing was changed" would be false; what it can promise is the file.
    func testTheRefusalsPromiseTheFileNotThatNothingChanged() throws {
        try makeWorkspace(config: broken)
        let flow = flow()
        XCTAssertThrowsError(try flow.createWorkspace())
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: workspace.appendingPathComponent("snapshots").path),
            "the folders were made before the file was read")
        let refusals: [OnboardingFlow.FlowError] = [
            .configUnreadable(workspace: "w", detail: "thresholds"),
            .configUnreadable(workspace: "w", detail: nil), .workspaceHasConfig("w"),
        ]
        for refusal in refusals {
            let text = refusal.localizedDescription
            XCTAssertFalse(text.contains("Nothing was changed"), text)
            XCTAssertTrue(text.hasSuffix("That config.yaml was left as it is."), text)
        }
    }

    // MARK: - The scaffold's order

    /// A folder that cannot take a new file: the exclusive install stages its file before it
    /// finds the entry, so the no-op threw a permission error. The entry is looked for first.
    func testAnExistingConfigIsANoOpInAFolderThatCannotTakeAFile() throws {
        try makeWorkspace(config: good)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o500))], ofItemAtPath: workspace.path)
        XCTAssertNil(try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: .init(platform: true)))
        XCTAssertThrowsError(try ScaffoldService.createProtectOnlyConfig(
            at: configURL, profile: profile)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteFileExists)
        }
    }

    func testADanglingLinkIsANoOpInAFolderThatCannotTakeAFile() throws {
        try linkDangling()
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o500))], ofItemAtPath: workspace.path)
        XCTAssertNil(try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: .init(platform: true)))
    }

    func testAnAbsentConfigIsStillWritten() throws {
        try makeWorkspace()
        let yaml = try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: .init(platform: true))
        XCTAssertNotNil(yaml)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))
    }

    // MARK: - The migration list

    /// A workspace whose config.yaml is a dangling link is a workspace: it is tightened and
    /// marked like the others, not skipped because `fileExists` follows the link.
    func testTheMigrationListsAWorkspaceWhoseConfigIsADanglingLink() throws {
        try linkDangling()
        let defaults = InMemoryDefaults(suiteName: "JRC.Onboarding.\(UUID().uuidString)")!
        let result = WorkspaceMigration.run(defaults: defaults)
        XCTAssertEqual(result.profiles.map(\.profile), [profile])
    }
}
