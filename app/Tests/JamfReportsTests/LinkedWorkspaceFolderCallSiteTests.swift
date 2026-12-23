import XCTest
@testable import JamfReports

/// `ConfigService.rejectLinkedWorkspaceFolder` at each place that writes, copies or reads a
/// workspace's config.yaml: a workspace folder that is a link, under a workspaces folder on shared
/// storage, is refused. The seam's own tests inject the storage check; these drive each site
/// through the live one, so a site that drops the call fails here.
final class LinkedWorkspaceFolderCallSiteTests: XCTestCase {
    private let profile = "linked-site-test"
    private let configText = "thresholds:\n  stale_device_days: 21\n"
    private var home: URL!
    private var root: URL!
    private var elsewhere: URL!
    private var previousRoot: String?

    override func setUpWithError() throws {
        // Home-relative: `WorkspaceRootStore.validate` denies the system temp folder.
        home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-linkedsite-\(UUID().uuidString)", isDirectory: true)
        // A path the storage check reads as a provider mount, made under the test folder so
        // nothing is created in the real `~/Library/CloudStorage`.
        root = home.appendingPathComponent(
            "Library/CloudStorage/OneDrive-JRCTest/Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        elsewhere = try folder("elsewhere")
        try configText.write(
            to: elsewhere.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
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

    private func folder(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The workspace `name` under the shared root, as a link to `target`.
    private func linkedWorkspace(_ name: String, to target: URL) throws -> URL {
        let workspace = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createSymbolicLink(at: workspace, withDestinationURL: target)
        return workspace
    }

    private func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// Nothing was written through the link: the target holds its one file, unchanged.
    private func assertTargetUntouched(line: UInt = #line) throws {
        XCTAssertEqual(try entries(in: elsewhere), ["config.yaml"], line: line)
        XCTAssertEqual(
            try String(contentsOf: elsewhere.appendingPathComponent("config.yaml"), encoding: .utf8),
            configText, line: line)
    }

    private func assertRefused(_ attempt: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try attempt(), line: line) { error in
            guard case ConfigService.ConfigError.symlinkDestination = error else {
                return XCTFail("expected symlinkDestination, got \(error)", line: line)
            }
        }
    }

    func testSaveRefusesALinkedWorkspaceFolder() throws {
        _ = try linkedWorkspace(profile, to: elsewhere)
        assertRefused {
            _ = try ConfigService.save(
                profile: profile, state: ConfigState.defaultState, existingDocument: nil,
                workspaceRoot: root)
        }
        try assertTargetUntouched()
    }

    func testSaveBlockRefusesALinkedWorkspaceFolder() throws {
        _ = try linkedWorkspace(profile, to: elsewhere)
        assertRefused {
            _ = try ConfigService.saveBlock(key: "notify", profile: profile, workspaceRoot: root) {
                NotifyConfigWriter.apply(
                    enabled: false, provider: "teams", url: "", detail: "full", to: &$0)
            }
        }
        try assertTargetUntouched()
    }

    func testBackUpRefusesALinkedWorkspaceFolder() throws {
        let workspace = try linkedWorkspace(profile, to: elsewhere)
        assertRefused { _ = try ConfigService.backUp(workspace.appendingPathComponent("config.yaml")) }
        try assertTargetUntouched()
    }

    func testScaffoldRefusesALinkedWorkspaceFolder() async throws {
        let workspace = try linkedWorkspace(profile, to: elsewhere)
        let out = workspace.appendingPathComponent("config.yaml").path
        do {
            try await Scaffold.parse(["--out", out]).run()
            XCTFail("a linked workspace folder on shared storage is refused")
        } catch ConfigService.ConfigError.symlinkDestination {
        } catch { XCTFail("expected symlinkDestination, got \(error)") }
        try assertTargetUntouched()
    }

    func testCreatingTheWorkspaceFoldersRefusesALinkedWorkspaceFolder() throws {
        let workspace = try linkedWorkspace(profile, to: elsewhere)
        assertRefused { try WorkspacePaths.createWorkspaceFolders(at: workspace, root: root) }
        try assertTargetUntouched()
    }

    /// The move makes `_merged` and sets its mode through the workspaces folder: a link at the
    /// workspace folder itself, under shared storage, is refused first.
    func testMovingHalfCopiedBackupsRefusesALinkedWorkspaceFolder() throws {
        _ = try linkedWorkspace(profile, to: elsewhere)
        let hidden = elsewhere.appendingPathComponent(
            "backups/.scheduled-1.tmp-\(UUID().uuidString)", isDirectory: true)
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
            XCTAssertTrue(reason.contains("nothing was moved"), "the move's own sentence: \(reason)")
        }
        XCTAssertEqual(try entries(in: root).filter { $0 == "_merged" }, [], "no _merged folder")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.path))
    }

    /// The merge's benchmark copy reads the source's config.yaml, and the target's when the
    /// source lists some: a link at either workspace folder is refused, not read through.
    func testTheBenchmarkCopyRefusesALinkedSourceFolder() throws {
        _ = try linkedWorkspace("merge-source", to: elsewhere)
        assertRefused { try WorkspaceMergeExecutor.copyBenchmarks("merge-source", "merge-target") }
        try assertTargetUntouched()
    }

    func testTheBenchmarkCopyRefusesALinkedTargetFolder() throws {
        let source = root.appendingPathComponent("merge-source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "platform:\n  compliance_benchmarks:\n    - cis_lvl1\n".write(
            to: source.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        _ = try linkedWorkspace("merge-target", to: elsewhere)
        assertRefused { try WorkspaceMergeExecutor.copyBenchmarks("merge-source", "merge-target") }
        try assertTargetUntouched()
    }

    /// The slot read gives nil for a linked folder, as for a file it cannot read, so the merge
    /// asks for the write (which the config writer refuses) instead of trusting the link's file.
    func testThePlatformSlotIsNotReadThroughALinkedFolder() throws {
        try "profiles:\n  platform: merge-source\n".write(
            to: elsewhere.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        _ = try linkedWorkspace("merge-target", to: elsewhere)
        XCTAssertNil(WorkspaceMergeExecutor.platformSlot(of: "merge-target"))

        let local = root.appendingPathComponent("merge-local", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try "profiles:\n  platform: merge-source\n".write(
            to: local.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertEqual(
            WorkspaceMergeExecutor.platformSlot(of: "merge-local"), "merge-source",
            "the same file in an ordinary folder reads")
    }
}
