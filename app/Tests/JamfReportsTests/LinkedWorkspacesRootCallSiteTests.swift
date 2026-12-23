import Synchronization
import XCTest
@testable import JamfReports

/// `ConfigService.rejectLinkedWorkspacesFolder` at each writer that creates or changes a
/// workspace through the workspaces folder: the folder itself is a link that leads into shared storage, and
/// the app finds it through `ProfileService.workspacesRoot()` (`JRC_TEST_WORKSPACES_ROOT`), as
/// it does outside a test. A writer that drops the call leaves the folder the link leads to
/// changed, so each test checks that folder as well as the error.
@MainActor
final class LinkedWorkspacesRootCallSiteTests: XCTestCase {
    private let profile = "linked-root-site"
    private let bare = "linked-root-bare"
    private let configText = "thresholds:\n  stale_device_days: 21\n"
    private nonisolated(unsafe) var home: URL!
    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) var target: URL!
    private nonisolated(unsafe) var previousRoot: String?

    override func setUpWithError() throws {
        // Home-relative: `WorkspaceRootStore.validate` denies the system temp folder.
        home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-linkedroots-\(UUID().uuidString)", isDirectory: true)
        target = try folder("real-root")
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: target.path)
        let workspace = target.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try configText.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: target.appendingPathComponent(bare, isDirectory: true),
            withIntermediateDirectories: true)

        // A path the storage check reads as a provider mount, made under the test folder so
        // nothing is created in the real provider folder.
        let mount = try folder("Library/CloudStorage/OneDrive-JRCTest")
        root = mount.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: target)

        previousRoot = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let top = home!
        let previous = previousRoot
        addTeardownBlock {
            if let previous { setenv("JRC_TEST_WORKSPACES_ROOT", previous, 1) } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            try? FileManager.default.removeItem(at: top)
        }
    }

    private nonisolated func folder(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The test store's own `.app-support` folder (`AppSupport.resolved`) is not a writer's doing.
    private func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            .filter { $0 != ".app-support" }
    }

    /// Nothing was made or changed where the link leads: the two workspaces as they were, the
    /// folder's mode unchanged.
    private func assertTargetUntouched(line: UInt = #line) throws {
        XCTAssertEqual(try entries(in: target), [bare, profile].sorted(), line: line)
        XCTAssertEqual(try entries(in: target.appendingPathComponent(bare)), [], line: line)
        XCTAssertEqual(
            try entries(in: target.appendingPathComponent(profile)), ["config.yaml"], line: line)
        XCTAssertEqual(
            try String(
                contentsOf: target.appendingPathComponent("\(profile)/config.yaml"),
                encoding: .utf8),
            configText, line: line)
        let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o755, "the linked folder keeps its mode", line: line)
    }

    private func assertRefused(_ attempt: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try attempt(), line: line) { error in
            guard case ConfigService.ConfigError.linkedWorkspacesFolder = error else {
                return XCTFail("expected linkedWorkspacesFolder, got \(error)", line: line)
            }
        }
    }

    func testTheEngineInitializerRefusesALinkedWorkspacesFolder() throws {
        assertRefused {
            try ReportEngine.initializeWorkspace(
                profile: bare, workspacesRoot: root, onLine: { _ in })
        }
        try assertTargetUntouched()
    }

    func testCreatingTheWorkspaceFoldersRefusesALinkedWorkspacesFolder() throws {
        let workspace = root.appendingPathComponent(bare, isDirectory: true)
        assertRefused { try WorkspacePaths.createWorkspaceFolders(at: workspace, root: root) }
        assertRefused { try WorkspacePaths.createWorkspaceFolders(at: workspace) }
        try assertTargetUntouched()
    }

    func testOnboardingRefusesALinkedWorkspacesFolder() throws {
        assertRefused { try OnboardingFlow.createWorkspaceFolders(for: bare) }
        try assertTargetUntouched()
    }

    func testTheMinimalConfigIsNotWrittenThroughALinkedWorkspacesFolder() throws {
        let config = root.appendingPathComponent("\(bare)/config.yaml")
        assertRefused {
            try ScaffoldService.createMinimalConfigIfAbsent(
                at: config, profile: bare, workspace: .init(unreadable: true))
        }
        assertRefused {
            try ScaffoldService.writeMinimalConfig(to: config, profile: bare)
        }
        try assertTargetUntouched()
    }

    func testTheProtectOnlyConfigIsNotWrittenThroughALinkedWorkspacesFolder() throws {
        let config = root.appendingPathComponent("\(bare)/config.yaml")
        assertRefused { try ScaffoldService.createProtectOnlyConfig(at: config, profile: bare) }
        try assertTargetUntouched()
    }

    func testRestoringTheDefaultConfigIsRefusedBeforeTheFileIsMoved() async throws {
        let store = WorkspaceStore()
        store.demoMode = false
        store.profile = profile

        let failure = await store.restoreDefaultConfig()

        XCTAssertTrue(failure?.contains("symbolic link") == true, "\(String(describing: failure))")
        try assertTargetUntouched()
    }

    /// The move makes `_merged` and sets its mode through the workspaces folder before it renames
    /// anything, so a link there is refused first: no `_merged` where the link leads, the half
    /// copy still where it was.
    func testMovingHalfCopiedBackupsIsRefusedBeforeTheMergedFolderIsMade() throws {
        let hidden = target.appendingPathComponent(
            "\(profile)/backups/.scheduled-1.tmp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try "{}".write(
            to: hidden.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        let later = Date().addingTimeInterval(2 * 3600)
        let shown = try XCTUnwrap(HalfCopiedBackups.find(profile: profile, now: later))

        XCTAssertThrowsError(
            try HalfCopiedBackups.move(profile: profile, shown: shown, now: later)
        ) { error in
            guard case HalfCopiedBackups.MoveError.unavailable(let reason) = error else {
                return XCTFail("expected unavailable, got \(error)")
            }
            XCTAssertTrue(reason.contains("workspaces folder"), reason)
            XCTAssertTrue(reason.contains("nothing was moved"), "the move's own sentence: \(reason)")
        }
        XCTAssertEqual(try entries(in: target), [bare, profile].sorted(), "no _merged folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.path))
        let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
        XCTAssertEqual(mode as? Int, 0o755, "the linked folder keeps its mode")
    }

    /// The link check sits after the walk `find` makes (a peer's folder can lengthen it, and the
    /// workspaces folder can become a link meanwhile) and before the folder it guards is made.
    func testTheMoversLinkCheckRunsAfterTheWalkAndBeforeTheMergedFolder() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Services/HalfCopiedBackups.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "static func move("))
        let move = String(source[start.upperBound...])
        let walk = try XCTUnwrap(move.range(of: "find(profile: profile, now: now) == shown"))
        let gate = try XCTUnwrap(move.range(of: "rejectLinkedWorkspace("))
        let made = try XCTUnwrap(move.range(of: "mergedFolder(for:"))
        XCTAssertLessThan(walk.lowerBound, gate.lowerBound)
        XCTAssertLessThan(gate.lowerBound, made.lowerBound)
    }

    func testTheCLIScaffoldIsRefusedForAWorkspaceUnderALinkedWorkspacesFolder() async throws {
        for name in [bare, profile] {
            let out = root.appendingPathComponent("\(name)/config.yaml").path
            do {
                try await Scaffold.parse(["--out", out]).run()
                XCTFail("a linked workspaces folder is refused for \(name)")
            } catch ConfigService.ConfigError.linkedWorkspacesFolder {
            } catch { XCTFail("expected linkedWorkspacesFolder, got \(error)") }
        }
        try assertTargetUntouched()
    }

    /// A file outside the workspaces folder has none to judge: the scaffold writes it.
    func testTheCLIScaffoldWritesAFileThatIsNotAWorkspacesConfig() async throws {
        let out = try folder("elsewhere").appendingPathComponent("config.yaml")
        try await Scaffold.parse(["--out", out.path]).run()
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: - The profile record the unattended path writes

    /// The first config.yaml write of a workspace that exists: `ensureWorkspace` records the
    /// profile in it through `saveBlock`, which the linked folder refuses.
    private func ensureThroughTheLink() async -> (error: Error?, lines: [String]) {
        let lines = LineLog()
        do {
            try await CLIBridge().ensureWorkspace(profile: profile, onLine: { lines.add($0.text) })
            return (nil, lines.all)
        } catch { return (error, lines.all) }
    }

    func testTheProfileRecordNamesTheLinkedFolderAsTheReason() async throws {
        let outcome = await ensureThroughTheLink()

        guard case CLIBridgeError.configWriteRefused(let key, let fix)? = outcome.error else {
            return XCTFail("expected configWriteRefused, got \(String(describing: outcome.error))")
        }
        XCTAssertEqual(key, "jamf_cli.profile")
        XCTAssertTrue(fix.contains("workspaces folder is a symbolic link"), fix)
        XCTAssertFalse(fix.contains("top-level settings"), "not a settings-shape refusal: \(fix)")
        try assertTargetUntouched()
    }

    /// The run log is shared: the refusal's reason in it names neither folder. The line's own
    /// `config.yaml` path is a separate sink.
    func testTheRunLogLineForARefusedProfileRecordCarriesNoPathOfTheRefusal() async throws {
        let outcome = await ensureThroughTheLink()
        let config = root.appendingPathComponent("\(profile)/config.yaml").path

        let line = try XCTUnwrap(
            outcome.lines.first { $0.hasPrefix("[error] could not update jamf_cli.profile") },
            "\(outcome.lines)")
        let reason = line.replacingOccurrences(of: config, with: "<config.yaml>")
        XCTAssertFalse(reason.contains(home.lastPathComponent), reason)
        XCTAssertFalse(reason.contains("~"), reason)
        XCTAssertTrue(reason.contains("symbolic link"), reason)
    }
}

private final class LineLog: Sendable {
    private let lines = Mutex<[String]>([])
    func add(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }
}
