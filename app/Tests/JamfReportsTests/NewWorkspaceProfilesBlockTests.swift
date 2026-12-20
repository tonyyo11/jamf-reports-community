import ArgumentParser
import Foundation
import XCTest
@testable import JamfReports

/// D3: every path that creates a workspace's config.yaml writes its `profiles:` block, with no
/// `jamf_cli.profile` beside it, and the block routes as the old shape did.
@MainActor
final class NewWorkspaceProfilesBlockTests: XCTestCase {
    private nonisolated(unsafe) var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        try useRoot(under: FileManager.default.temporaryDirectory)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try super.tearDownWithError()
    }

    private nonisolated func useRoot(under parent: URL) throws {
        let folder = parent.appendingPathComponent("jrc-new-block-\(UUID().uuidString)",
                                                   isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        root = folder
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
    }

    /// `scaffold --out` refuses a system folder, so the tests that run it root under home.
    private nonisolated func useHomeRoot() throws {
        try useRoot(under: FileManager.default.homeDirectoryForCurrentUser)
    }

    private func config(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("\(name)/config.yaml"), encoding: .utf8)
    }

    private func environment(_ name: String) throws -> EnvironmentProfiles {
        EnvironmentProfiles.read(
            configURL: root.appendingPathComponent("\(name)/config.yaml"), workspace: name)
    }

    func testTheKindComesFromJamfCLIsRecordOfTheProfile() {
        typealias Kind = ProfilesConfigWriter.NewWorkspace
        XCTAssertEqual(Kind.of("p") { _ in nil }, Kind(unreadable: true))
        XCTAssertEqual(Kind.of("p") { _ in
            .init(authMethod: "oauth2", isTenantLevel: false, product: .pro) }, Kind())
        XCTAssertEqual(Kind.of("p") { _ in
            .init(authMethod: "platform", isTenantLevel: false, product: .pro) },
            Kind(platform: true))
        XCTAssertEqual(Kind.of("p") { _ in
            .init(authMethod: "apikey", isTenantLevel: false, product: .school) },
            Kind(school: true))
    }

    /// jamf-cli's record of the profile cannot be read (under test it never is), so no path that
    /// makes a config.yaml guesses a product: the file starts on the old key with no block, and
    /// the binding that follows finds the profile already named.
    func testInitializeWritesNoBlockForAnUnreadableProfileAndBindingLeavesItAlone() async throws {
        let lines = LineBox()
        _ = try await CLIBridge().initializeWorkspace(profile: "acme") {
            lines.value.append($0.text)
        }
        let first = try config("acme")
        try assertNoBlock(first, workspace: "acme")

        _ = try await CLIBridge().initializeWorkspace(profile: "acme") {
            lines.value.append($0.text)
        }
        XCTAssertEqual(try config("acme"), first)
        XCTAssertFalse(lines.value.contains { $0.contains("set jamf_cli.profile") },
                       "\(lines.value)")
    }

    /// A run log is read by every account that can open the workspace, so its lines name a folder
    /// or a file by its own name, as the report-written lines do, never by a path with the
    /// account's folders in it.
    func testTheRunLogNamesTheWorkspaceAndItsConfigNotTheirPaths() async throws {
        let engine = LineBox()
        try ReportEngine.initializeWorkspace(profile: "named", workspacesRoot: root) {
            engine.value.append($0.text)
        }
        let initialized = try XCTUnwrap(
            engine.value.first { $0.hasPrefix("[ok] workspace initialized") }, "\(engine.value)")
        XCTAssertTrue(initialized.hasSuffix("named"), initialized)
        XCTAssertFalse(initialized.contains("/"), initialized)

        let folder = root.appendingPathComponent("bound", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "jamf_cli:\n  profile: someone-else\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let bound = LineBox()
        try await CLIBridge().ensureWorkspace(profile: "bound") { bound.value.append($0.text) }
        let set = try XCTUnwrap(
            bound.value.first { $0.contains("set jamf_cli.profile") }, "\(bound.value)")
        XCTAssertEqual(set, "[info] set jamf_cli.profile to bound in config.yaml")

        let broken = root.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "jamf_cli:\n  - not\n  - settings\n".write(
            to: broken.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let failed = LineBox()
        do {
            try await CLIBridge().ensureWorkspace(profile: "broken") { failed.value.append($0.text) }
        } catch {
            // What the caller does with the refusal is not under test here, only the log line.
        }
        let refusal = try XCTUnwrap(
            failed.value.first { $0.contains("could not update jamf_cli.profile") },
            "\(failed.value)")
        XCTAssertTrue(refusal.hasPrefix("[error] could not update jamf_cli.profile in config.yaml"),
                      refusal)
        XCTAssertFalse(refusal.contains(root.lastPathComponent), refusal)
    }

    /// The same for every other path that writes the new workspace's file from that read.
    func testNoWriterPathWritesABlockForAProfileItCannotRead() async throws {
        try useHomeRoot()
        try ReportEngine.initializeWorkspace(profile: "engine", workspacesRoot: root) { _ in }
        try assertNoBlock(try config("engine"), workspace: "engine")

        try await CLIBridge().ensureWorkspace(profile: "ensured") { _ in }
        try assertNoBlock(try config("ensured"), workspace: "ensured")

        let scaffolded = root.appendingPathComponent("scaffolded/config.yaml")
        try await Scaffold.parse(["--out", scaffolded.path]).run()
        try assertNoBlock(try config("scaffolded"), workspace: "scaffolded")

        let direct = root.appendingPathComponent("direct", isDirectory: true)
        try FileManager.default.createDirectory(at: direct, withIntermediateDirectories: true)
        let written = try XCTUnwrap(ScaffoldService.createMinimalConfigIfAbsent(
            at: direct.appendingPathComponent("config.yaml"), profile: "direct",
            workspace: .of("direct") { _ in nil }))
        try assertNoBlock(written, workspace: "direct")
    }

    /// The file routes as every old-shape file does: the workspace's own profile for Jamf Pro and
    /// for the Platform kinds, skipped by its auth method when that is known.
    func testTheFileForAnUnreadableProfileRoutesAsAnOldShapeFile() throws {
        let yaml = ScaffoldService.minimalConfigYAML(
            profile: "gateway", eas: [], workspace: .init(unreadable: true))
        let config = try ConfigLoader.loadFromString(yaml)
        let id = try XCTUnwrap(WorkspaceID("gateway"))
        XCTAssertEqual(ReportEngine.platformRoute(config: config, workspace: id),
                       .workspaceProfile)
    }

    private func assertNoBlock(
        _ text: String, workspace: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertFalse(text.contains("profiles:"), workspace, file: file, line: line)
        XCTAssertTrue(text.contains("  profile: \"\(workspace)\""), workspace,
                      file: file, line: line)
        let env = EnvironmentProfiles.resolve(
            config: try ConfigLoader.loadFromString(text), workspace: workspace)
        XCTAssertEqual(env.source, .legacyKeys, workspace, file: file, line: line)
        XCTAssertEqual(env.jamfPro, workspace, file: file, line: line)
    }

    /// Every new workspace is kept out of Spotlight from the start, not from the next upgrade.
    func testEveryNewWorkspaceGetsTheNeverIndexMarker() throws {
        try ReportEngine.initializeWorkspace(profile: "spot", workspacesRoot: root) { _ in }
        try OnboardingFlow.createWorkspaceFolders(for: "spot-two")
        for name in ["spot", "spot-two"] {
            let marker = root.appendingPathComponent("\(name)/.metadata_never_index")
            let mode = try FileManager.default.attributesOfItem(atPath: marker.path)[
                .posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600, name)
        }
    }

    /// A run's log folder can exist before its workspace is initialized; the workspace is new.
    func testAWorkspaceWhoseLogFolderWasMadeFirstStillGetsTheMarker() throws {
        let logs = root.appendingPathComponent("early/automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try ReportEngine.initializeWorkspace(profile: "early", workspacesRoot: root) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("early/.metadata_never_index").path))
    }

    /// The marker is written only into a folder made now: one removed on purpose stays removed.
    func testInitializeDoesNotPutBackAMarkerRemovedOnPurpose() throws {
        try ReportEngine.initializeWorkspace(profile: "keep", workspacesRoot: root) { _ in }
        let marker = root.appendingPathComponent("keep/.metadata_never_index")
        try FileManager.default.removeItem(at: marker)
        try ReportEngine.initializeWorkspace(profile: "keep", workspacesRoot: root) { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        try OnboardingFlow.createWorkspaceFolders(for: "keep")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "onboarding")
    }

    /// A link at the marker's name is not a marker: it is replaced by a file, never followed.
    func testALinkAtTheMarkerNameIsReplacedNotFollowed() throws {
        let workspace = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("elsewhere")
        try Data("theirs".utf8).write(to: target)
        let marker = workspace.appendingPathComponent(".metadata_never_index")
        try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: target)
        XCTAssertTrue(WorkspaceMigration.dropNeverIndexMarker(at: workspace))
        let type = try FileManager.default.attributesOfItem(atPath: marker.path)[.type]
        XCTAssertEqual(type as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try Data(contentsOf: target), Data("theirs".utf8), "not followed")
    }

    /// The School setup's `school_cli` write finds the slot already naming the workspace.
    func testASchoolWorkspaceStartsWithItsSlotAndTheSchoolWriteKeepsIt() throws {
        try ReportEngine.initializeWorkspace(
            profile: "district", workspacesRoot: root, kind: .init(school: true)) { _ in }
        let before = try config("district")
        XCTAssertEqual(try environment("district").jamfSchool, "district")
        XCTAssertNoThrow(try OnboardingFlow.writeProductBlock(
            "school_cli", profile: "district", for: "district"))
        XCTAssertEqual(try config("district"), before)
    }

    /// Setup that began on the Jamf Pro path, then "Set up Jamf School" after the check found no
    /// Jamf Pro: the School path moves the block that setup wrote to School. A School write on
    /// any other block is still refused (P4).
    func testSchoolSetupMovesTheBlockItsJamfProAttemptWrote() throws {
        let support = root.appendingPathComponent("support", isDirectory: true)
        let pro = OnboardingFlow()
        pro.profileName = "campus"
        try pro.createWorkspace()
        try pro.recordOwnPlatformSlot("campus", appSupport: support)
        XCTAssertEqual(try environment("campus").jamfPro, "campus")

        let school = OnboardingFlow()
        school.productPath = .school
        school.configsWritten = pro.configsWritten
        school.profileName = "campus"
        try school.createWorkspace()
        try school.writeSchoolConfig(profileSlug: "campus", schoolProfileName: "campus")
        let env = try environment("campus")
        XCTAssertEqual(env.jamfSchool, "campus")
        XCTAssertNil(env.jamfPro)
        XCTAssertNil(env.platform)
        XCTAssertNil(EnvironmentProfiles.resolve(
            config: try ConfigLoader.loadFromString(try config("campus")), workspace: "campus")
            .refusal(workspace: "campus"))

        // A Jamf Pro block this setup did not write stays Jamf Pro.
        try ReportEngine.initializeWorkspace(
            profile: "district", workspacesRoot: root, kind: .init(platform: true)) { _ in }
        let other = OnboardingFlow()
        other.productPath = .school
        other.profileName = "district"
        try other.createWorkspace()
        XCTAssertEqual(try environment("district").jamfPro, "district")
        XCTAssertThrowsError(try OnboardingFlow.writeProductBlock(
            "school_cli", profile: "district", for: "district"))
    }

    func testOnboardingAddsThePlatformSlotOnlyToAConfigItWrote() throws {
        let support = root.appendingPathComponent("support", isDirectory: true)
        let flow = OnboardingFlow()
        flow.profileName = "gateway"
        try flow.createWorkspace()
        XCTAssertNil(try environment("gateway").platform)
        try flow.recordOwnPlatformSlot("gateway", appSupport: support)
        XCTAssertEqual(try environment("gateway").platform, "gateway")
        XCTAssertTrue(SharedConfigPin.platformAllowed(
            profile: "gateway", name: "gateway", appSupport: support))

        let kept = "jamf_cli:\n  profile: kept\n"
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("kept"), withIntermediateDirectories: true)
        try kept.write(to: root.appendingPathComponent("kept/config.yaml"),
                       atomically: true, encoding: .utf8)
        flow.profileName = "kept"
        try flow.createWorkspace()
        try flow.recordOwnPlatformSlot("kept", appSupport: support)
        XCTAssertEqual(try config("kept"), kept)
    }

    /// A workspace's own config names the workspace (here on the old key, since the profile
    /// cannot be read under test); one anywhere else names none.
    func testScaffoldNamesTheWorkspaceOnlyInAWorkspacesOwnConfig() async throws {
        try useHomeRoot()
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("ws"), withIntermediateDirectories: true)
        try await Scaffold.parse(["--out", root.appendingPathComponent("ws/config.yaml").path])
            .run()
        XCTAssertEqual(try environment("ws").jamfPro, "ws")
        XCTAssertTrue(try config("ws").contains("  profile: \"ws\""))

        let loose = root.appendingPathComponent("elsewhere/nested/config.yaml")
        try await Scaffold.parse(["--out", loose.path]).run()
        let text = try String(contentsOf: loose, encoding: .utf8)
        XCTAssertFalse(text.contains("profiles:"))
        XCTAssertTrue(text.contains("  profile: \"\""))
    }

    func testThePinConfirmsThePlatformSlotTheTextSets() {
        let platform = ScaffoldService.minimalConfigYAML(
            profile: "p", eas: [], workspace: .init(platform: true))
        let oauth = ScaffoldService.minimalConfigYAML(profile: "p", eas: [], workspace: .init())
        XCTAssertEqual(SharedConfigPin.current(fromYAML: platform, profile: nil)?.platformProfile, "p")
        XCTAssertEqual(SharedConfigPin.current(fromYAML: oauth, profile: nil)?.platformProfile, "")
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var value: [String] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
