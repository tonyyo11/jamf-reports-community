import Foundation
import XCTest
@testable import JamfReports

/// The folders every new workspace starts with, made by one function for the engine's initializer
/// and for onboarding: owner-only, never through a link planted at a subfolder's name, and one
/// answer to "is this workspace new".
@MainActor
final class WorkspaceFolderCreationTests: XCTestCase {
    private nonisolated(unsafe) var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { [root] in
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            if let root { try? FileManager.default.removeItem(at: root) }
        }
    }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// A folder outside the workspace that a link will point at, with a mode and no content.
    private func outsideFolder() throws -> URL {
        let outside = root.appendingPathComponent("outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: outside.path)
        return outside
    }

    private func workspace(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testEveryFixedSubfolderIsMadeOwnerOnlyAndAWiderOneIsTightened() throws {
        let workspace = try workspace("ws")
        let snapshots = workspace.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: snapshots.path)

        try WorkspacePaths.createWorkspaceFolders(at: workspace)

        for components in WorkspacePaths.workspaceSubfolders {
            let folder = components.reduce(workspace) { $0.appendingPathComponent($1) }
            XCTAssertEqual(try mode(folder), 0o700, components.joined(separator: "/"))
        }
        XCTAssertEqual(try mode(workspace), 0o700)
    }

    /// A link at a subfolder's name leads out of the workspace: it is refused, its target keeps
    /// its mode and gets no folder made inside it, whichever path creates the workspace.
    func testALinkAtAFixedSubfolderIsRefusedAndItsTargetIsLeftAlone() throws {
        for components in WorkspacePaths.workspaceSubfolders.filter({ $0.count == 1 }) {
            let name = components[0]
            let engine = try workspace("engine-\(name.replacingOccurrences(of: " ", with: "-"))")
            let onboarding = try workspace("onboard-\(name.replacingOccurrences(of: " ", with: "-"))")
            for (workspace, create) in [
                (engine, { try ReportEngine.initializeWorkspace(
                    profile: engine.lastPathComponent, workspacesRoot: self.root) { _ in } }),
                (onboarding, { try OnboardingFlow.createWorkspaceFolders(
                    for: onboarding.lastPathComponent) }),
            ] as [(URL, () throws -> Any)] {
                let outside = try outsideFolder()
                try FileManager.default.createSymbolicLink(
                    at: workspace.appendingPathComponent(name), withDestinationURL: outside)

                XCTAssertThrowsError(try create(), "\(workspace.lastPathComponent)") {
                    XCTAssertTrue(
                        "\($0)".contains("symlinkedSubfolder") || "\($0)".contains(name),
                        "\($0)")
                }

                XCTAssertEqual(try mode(outside), 0o755, workspace.lastPathComponent)
                XCTAssertEqual(
                    try FileManager.default.contentsOfDirectory(atPath: outside.path), [],
                    workspace.lastPathComponent)
            }
        }
    }

    /// The parent of a nested subfolder is checked too: a link at `automation` is refused before
    /// `automation/logs` is made inside its target.
    func testALinkAtAParentOfANestedSubfolderIsRefused() throws {
        let workspace = try workspace("nested")
        let outside = try outsideFolder()
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("automation"), withDestinationURL: outside)

        XCTAssertThrowsError(try WorkspacePaths.createWorkspaceFolders(at: workspace))

        XCTAssertEqual(try mode(outside), 0o755)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    /// `confinedFolder` refuses a link it sees; one that takes a name between its look and the
    /// folder's creation or re-mode, at any depth, is refused too instead of logged as a mode the
    /// share cannot take, and nothing is made or re-moded through it.
    func testALinkThatTakesANameAfterTheLookIsRefusedNotWarned() throws {
        let workspace = try workspace("race")
        let outside = try outsideFolder()
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("jamf-cli-data"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("automation"), withDestinationURL: outside)

        for components in [["jamf-cli-data"], ["automation", "logs"]] {
            XCTAssertThrowsError(
                try WorkspacePaths.makeOwnerOnlySubfolder(components, under: workspace)
            ) {
                XCTAssertTrue([.ELOOP, .ENOTDIR].contains(($0 as? POSIXError)?.code), "\($0)")
            }
        }
        XCTAssertEqual(try mode(outside), 0o755)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])

        XCTAssertNoThrow(
            try WorkspacePaths.makeOwnerOnlySubfolder(["snapshots", "deeper"], under: workspace))
        XCTAssertEqual(try mode(workspace.appendingPathComponent("snapshots/deeper")), 0o700)
        XCTAssertEqual(try mode(workspace.appendingPathComponent("snapshots")), 0o700)
    }

    /// A folder this account cannot open is logged and kept, as a mode the share cannot take is:
    /// it does not stop the workspace being set up.
    func testAFolderThatCannotBeOpenedIsWarnedAndTheRestIsMade() throws {
        let workspace = try workspace("locked")
        let locked = workspace.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0))], ofItemAtPath: locked.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: locked.path)
        }
        XCTAssertNoThrow(try WorkspacePaths.makeOwnerOnlySubfolder(["snapshots", "deeper"], under: workspace))
        XCTAssertNoThrow(try WorkspacePaths.createWorkspaceFolders(at: workspace))
        XCTAssertEqual(try mode(workspace.appendingPathComponent("automation/logs")), 0o700)
    }

    /// The failure of a `mkdir` is told by the `errno` it left. Spelling the path can reset it, so
    /// it is read first: a call that read it second reported "no error" for a refused folder.
    func testAMkdirFailureReadsItsErrnoBeforeSpellingThePath() throws {
        func pathThatResetsErrno() -> String { errno = 0; return "/workspace/automation" }
        errno = EACCES
        let error = WorkspacePaths.mkdirFailure(pathThatResetsErrno())
        XCTAssertEqual((error.userInfo[NSUnderlyingErrorKey] as? POSIXError)?.code, .EACCES)
        XCTAssertEqual(error.userInfo[NSFilePathErrorKey] as? String, "/workspace/automation")
    }

    /// Both `mkdir` call sites report the code the system gave, for a parent the account cannot
    /// write to.
    func testAFolderThatCannotBeMadeThrowsTheSystemsCode() throws {
        let workspace = try workspace("readonly-parent")
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o500))], ofItemAtPath: workspace.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: workspace.path)
        }
        for attempt in [
            { try WorkspacePaths.createFolder(
                workspace.appendingPathComponent("made"), inside: workspace) },
            { try WorkspacePaths.makeOwnerOnlySubfolder(["made"], under: workspace) },
        ] {
            XCTAssertThrowsError(try attempt()) { error in
                let cause = (error as? CocoaError)?.userInfo[NSUnderlyingErrorKey] as? POSIXError
                XCTAssertEqual(cause?.code, .EACCES, "\(error)")
            }
        }
    }

    /// A workspace refused as a link names its folder in the run log, not its path.
    /// A first run asks for its log folder before its workspace exists, and the `createDirectory`
    /// that made it used to make the workspace too.
    func testAWorkspaceThatDoesNotExistYetIsMadeWithItsLogFolder() throws {
        let workspace = root.appendingPathComponent("not-yet", isDirectory: true)
        try WorkspacePaths.makeOwnerOnlySubfolder(["automation", "logs"], under: workspace)
        XCTAssertEqual(try mode(workspace.appendingPathComponent("automation/logs")), 0o700)
    }

    func testTheRunLogNamesARefusedWorkspaceLinkByItsFolder() async throws {
        final class Lines: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [String] = []
            func add(_ text: String) { lock.withLock { stored.append(text) } }
            var all: [String] { lock.withLock { stored } }
        }
        let lines = Lines()
        let link = URL(fileURLWithPath: "/shared/team/Jamf-Reports/linked", isDirectory: true)
        do {
            try await CLIBridge().ensureWorkspace(
                profile: "linked", kind: .of("linked") { _ in nil }, onLine: { lines.add($0.text) },
                initialize: { _, _, _ in throw ConfigService.ConfigError.symlinkDestination(link) })
            XCTFail("the refusal is not swallowed")
        } catch CLIBridgeError.directoryOperationFailed {}
        let line = try XCTUnwrap(lines.all.first { $0.hasPrefix("[error] workspace init failed") })
        XCTAssertEqual(line, "[error] workspace init failed for linked: Refusing to write symlink: linked")
    }

    /// The workspace folder itself may be a link (a synced folder); on shared storage it is
    /// refused, as for a config write.
    func testAWorkspaceFolderThatIsALinkIsRefusedOnSharedStorageOnly() throws {
        let target = try outsideFolder()
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)

        XCTAssertThrowsError(try WorkspacePaths.createWorkspaceFolders(
            at: linked, isSharedStorage: { _ in true })) {
            guard case ConfigService.ConfigError.symlinkDestination = $0 else {
                return XCTFail("\($0)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])

        XCTAssertNoThrow(try WorkspacePaths.createWorkspaceFolders(
            at: linked, isSharedStorage: { _ in false }))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("snapshots").path))
    }

    /// `ensureWorkspace` stops when the initializer says it did not write the file: a config.yaml
    /// that took the name meanwhile keeps its bytes, and the profile in it is not rewritten.
    func testAConfigThatAppearsWhileTheWorkspaceIsSetUpIsLeftAsItIs() async throws {
        final class Lines: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [String] = []
            func add(_ text: String) { lock.withLock { stored.append(text) } }
            var all: [String] { lock.withLock { stored } }
        }
        let name = "raced"
        let config = root.appendingPathComponent("\(name)/config.yaml")
        let peers = "jamf_cli:\n  profile: other\n"
        let lines = Lines()
        try await CLIBridge().ensureWorkspace(
            profile: name, kind: .of(name) { _ in nil }, onLine: { lines.add($0.text) },
            initialize: { _, _, _ in
                try FileManager.default.createDirectory(
                    at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(peers.utf8).write(to: config)
                return false
            })
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), peers)
        XCTAssertTrue(
            lines.all.contains { $0.contains("config.yaml appeared while the workspace was set up") },
            "\(lines.all)")
    }

    func testAWorkspaceIsNewUntilItsConfigYamlIsThere() throws {
        let workspace = root.appendingPathComponent("fresh", isDirectory: true)
        XCTAssertTrue(WorkspacePaths.isNewWorkspace(workspace), "no folder")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("automation/logs"), withIntermediateDirectories: true)
        XCTAssertTrue(WorkspacePaths.isNewWorkspace(workspace), "a run's log folder made first")
        let config = workspace.appendingPathComponent("config.yaml")
        try FileManager.default.createSymbolicLink(
            atPath: config.path, withDestinationPath: workspace.appendingPathComponent("gone").path)
        XCTAssertFalse(WorkspacePaths.isNewWorkspace(workspace), "a dangling link is a config.yaml")
        try FileManager.default.removeItem(at: config)
        try Data("jamf_cli: {}\n".utf8).write(to: config)
        XCTAssertFalse(WorkspacePaths.isNewWorkspace(workspace))
    }

    /// Onboarding and the engine's initializer answer it the same way: a folder that exists
    /// without a config.yaml is new for both.
    func testBothCreatorsTreatAFolderWithoutAConfigAsNew() throws {
        for name in ["by-engine", "by-onboarding"] {
            let logs = root.appendingPathComponent("\(name)/automation/logs", isDirectory: true)
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        }
        try ReportEngine.initializeWorkspace(
            profile: "by-engine", workspacesRoot: root) { _ in }
        try OnboardingFlow.createWorkspaceFolders(for: "by-onboarding")
        for name in ["by-engine", "by-onboarding"] {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: root.appendingPathComponent("\(name)/.metadata_never_index").path), name)
        }
    }

    /// The initializer says whether it wrote the config.yaml: a file already there, a peer's
    /// synced copy included, is kept and not reported as this call's.
    func testInitializeSaysWhetherItWroteTheConfig() throws {
        XCTAssertTrue(try ReportEngine.initializeWorkspace(
            profile: "mine", workspacesRoot: root) { _ in })
        XCTAssertFalse(try ReportEngine.initializeWorkspace(
            profile: "mine", workspacesRoot: root) { _ in })

        let peer = try workspace("theirs")
        let theirs = "jamf_cli:\n  profile: other\n"
        try theirs.write(to: peer.appendingPathComponent("config.yaml"),
                         atomically: true, encoding: .utf8)
        XCTAssertFalse(try ReportEngine.initializeWorkspace(
            profile: "theirs", workspacesRoot: root) { _ in })
        XCTAssertEqual(
            try String(contentsOf: peer.appendingPathComponent("config.yaml"), encoding: .utf8),
            theirs)
    }
}
