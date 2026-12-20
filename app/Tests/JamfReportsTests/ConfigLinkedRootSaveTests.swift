import XCTest
@testable import JamfReports

/// A save refuses a workspaces folder that is itself a link into shared or synced storage.
/// `configURL` resolves the root before the folder check runs, so a root replaced by a link
/// used to read as the plain local folder it led to. A link made on a local disk still works.
final class ConfigLinkedRootSaveTests: XCTestCase {
    private let profile = "linked-root-test"
    private var home: URL!

    override func setUpWithError() throws {
        // Home-relative: `WorkspaceRootStore.validate` denies the system temp folder.
        home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-linkedroot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let top = home!
        addTeardownBlock { try? FileManager.default.removeItem(at: top) }
    }

    /// A path the storage check reads as a provider mount, made under the test folder so
    /// nothing is created in the real `~/Library/CloudStorage`.
    private func mountPath() throws -> URL {
        let mount = home.appendingPathComponent(
            "Library/CloudStorage/OneDrive-JRCTest", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        return mount.appendingPathComponent("Jamf-Reports", isDirectory: true)
    }

    private func folder(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func link(_ at: URL, to target: URL) throws {
        try FileManager.default.createSymbolicLink(at: at, withDestinationURL: target)
    }

    private func save(_ root: URL) throws {
        _ = try ConfigService.save(
            profile: profile, state: ConfigState.defaultState, existingDocument: nil,
            workspaceRoot: root)
    }

    private func saveNotify(_ root: URL) throws {
        _ = try ConfigService.saveBlock(key: "notify", profile: profile, workspaceRoot: root) {
            NotifyConfigWriter.apply(
                enabled: false, provider: "teams", url: "", detail: "full", to: &$0)
        }
    }

    private func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    private func assertRefused(_ attempt: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try attempt(), line: line) { error in
            guard case ConfigService.ConfigError.linkedWorkspacesFolder = error else {
                return XCTFail("expected linkedWorkspacesFolder, got \(error)", line: line)
            }
            let text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("nothing was saved"), line: line)
            XCTAssertTrue(text.contains("is a symbolic link to ~/"), text, line: line)
        }
    }

    func testALinkedRootOnSharedStorageIsRefusedAndNothingIsWritten() throws {
        let target = try folder("elsewhere")
        let root = try mountPath()
        try link(root, to: target)

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }

        XCTAssertEqual(try entries(in: target), [], "the link's target gained nothing")
    }

    func testTheRefusalIsLoggedWithTheOperationAndNoPath() throws {
        let start = Date().addingTimeInterval(-1)
        let root = try mountPath()
        try link(root, to: try folder("elsewhere"))
        assertRefused { try save(root) }

        let lines = LogBuffer.shared.snapshot(minLevel: .error, since: start).map(\.message)
        XCTAssertTrue(
            lines.contains(
                "config save refused: the workspaces folder is a link into shared storage"),
            "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains(home.path) })
    }

    func testARealFolderOnSharedStorageStillSaves() throws {
        let root = try mountPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try save(root)
        try saveNotify(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testALinkSwappedInAfterASaveIsRefusedTheNextTime() throws {
        let root = try mountPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try save(root)

        let target = try folder("planted")
        try FileManager.default.moveItem(
            at: root, to: root.deletingLastPathComponent().appendingPathComponent("moved-aside"))
        try link(root, to: target)

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }
        XCTAssertEqual(try entries(in: target), [])
    }

    func testALinkedRootOnALocalDiskStillSaves() throws {
        let target = try folder("local-target")
        let root = home.appendingPathComponent("local-root", isDirectory: true)
        try link(root, to: target)
        try save(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testChoosingTheFolderAgainInSettingsMakesTheSaveWork() throws {
        let suite = "jrc.linkedroot.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let target = try folder("real-root")
        let root = try mountPath()
        try link(root, to: target)
        assertRefused { try save(root) }

        try WorkspaceRootStore.set(root, defaults: defaults)
        let chosen = WorkspaceRootStore.current(defaults: defaults, environment: [:])
        XCTAssertFalse(FileManager.isLink(chosen), "the stored root is the folder, not the link")
        try save(chosen)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testALocalLinkToAShareLinkThatAPeerPointedBackAtALocalFolderIsRefused() throws {
        let planted = try folder("planted")
        let shared = try mountPath()
        try link(shared, to: planted)
        let root = home.appendingPathComponent("local-link", isDirectory: true)
        try link(root, to: shared)

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }
        XCTAssertEqual(try entries(in: planted), [], "the peer's folder gained nothing")
    }

    func testAChainOfLinksOnALocalDiskStillSaves() throws {
        let target = try folder("chain-target")
        let middle = home.appendingPathComponent("chain-middle", isDirectory: true)
        try link(middle, to: target)
        let root = home.appendingPathComponent("chain-root", isDirectory: true)
        try link(root, to: middle)
        try save(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testARootWrittenWithATrailingDotIsStillJudged() throws {
        let root = try mountPath()
        try link(root, to: try folder("elsewhere"))
        let dotted = URL(fileURLWithPath: root.path + "/.", isDirectory: true)
        assertRefused { try save(dotted) }
    }

    func testAMountedVolumeIsSharedForTheRefusalOnlyWhenItsVolumeIsNotLocal() {
        // Nothing is mounted here: the judgement reads the path and the injected volume answer.
        let disk = URL(fileURLWithPath: "/Volumes/JRCTestDisk/Jamf-Reports", isDirectory: true)
        XCTAssertFalse(
            ConfigService.sharedForLinkRefusal(disk, volumeIsLocal: { _ in true }),
            "a folder on an external disk is on a local disk")
        XCTAssertTrue(
            ConfigService.sharedForLinkRefusal(disk, volumeIsLocal: { _ in false }), "a share")
        XCTAssertTrue(
            ConfigService.sharedForLinkRefusal(disk, volumeIsLocal: { _ in nil }),
            "a volume that does not answer")
    }

    func testTheSeamJudgesTheRootsParentAndWhereTheLinkLeads() throws {
        let root = home.appendingPathComponent("a-link", isDirectory: true)
        let target = try folder("a-target")
        try link(root, to: target)
        let parent = home.standardizedFileURL.path
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path

        func refused(shared: @escaping (URL) -> Bool) -> Bool {
            do {
                try ConfigService.rejectLinkedWorkspacesFolder(
                    for: "test", under: root, isSharedStorage: shared)
                return false
            } catch { return true }
        }
        func path(_ url: URL) -> String { url.standardizedFileURL.path }
        XCTAssertTrue(refused { path($0) == parent }, "only the parent is shared")
        XCTAssertTrue(refused { path($0) == resolved }, "only where the link leads is shared")
        XCTAssertFalse(refused { _ in false })
        XCTAssertNoThrow(try ConfigService.rejectLinkedWorkspacesFolder(
            for: "test", under: target, isSharedStorage: { _ in true }), "a real folder")
    }
}
