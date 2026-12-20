import XCTest
@testable import JamfReports

/// A link at the workspace folder: used where it leads on a local disk (a moved or synced
/// folder works), refused under shared storage, where a peer could plant it. `O_NOFOLLOW` on
/// config.yaml's own name does not cover the folder above it.
final class ConfigLinkedWorkspaceFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-LinkedFolder-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let top = root.deletingLastPathComponent()
        addTeardownBlock { try? FileManager.default.removeItem(at: top) }
    }

    /// `<root>/<name>` as a link to a folder outside the root that holds a config.yaml.
    private func linkedWorkspace(_ name: String = "linked-test") throws -> (config: URL, real: URL) {
        let real = root.deletingLastPathComponent()
            .appendingPathComponent("elsewhere-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try "thresholds:\n  stale_device_days: 45\n".write(
            to: real.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let link = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        return (link.appendingPathComponent("config.yaml"), real)
    }

    func testALinkedWorkspaceFolderUnderSharedStorageIsRefusedAtTheSeam() throws {
        let (config, _) = try linkedWorkspace()
        XCTAssertThrowsError(
            try ConfigService.rejectLinkedWorkspaceFolder(config, isSharedStorage: { _ in true })
        ) {
            guard case ConfigService.ConfigError.symlinkDestination = $0 else {
                return XCTFail("expected symlinkDestination, got \($0)")
            }
        }
    }

    func testTheStorageIsJudgedByTheFoldersParentNotTheLinksTarget() throws {
        let (config, _) = try linkedWorkspace()
        var asked: [URL] = []
        try? ConfigService.rejectLinkedWorkspaceFolder(
            config, isSharedStorage: { asked.append($0); return false })
        XCTAssertEqual(asked.map(\.standardizedFileURL), [root.standardizedFileURL])
    }

    func testALinkedWorkspaceFolderOnALocalDiskStillWorks() throws {
        let (config, real) = try linkedWorkspace()
        XCTAssertNoThrow(
            try ConfigService.rejectLinkedWorkspaceFolder(config, isSharedStorage: { _ in false }))
        // The live check on a temporary folder: not shared, so the copy is made where it leads.
        let backup = try XCTUnwrap(try ConfigService.backUp(config))
        XCTAssertEqual(backup.deletingLastPathComponent().resolvingSymlinksInPath(),
                       real.resolvingSymlinksInPath())
    }

    func testAnOrdinaryWorkspaceFolderIsNeverRefused() throws {
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        XCTAssertNoThrow(try ConfigService.rejectLinkedWorkspaceFolder(
            plain.appendingPathComponent("config.yaml"), isSharedStorage: { _ in true }))
    }

    func testNoBundleIsBuiltThroughALinkedWorkspaceFolderOnSharedStorage() throws {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let (_, real) = try linkedWorkspace("bundle-test")
        let options = DiagnosticBundleOptions()

        XCTAssertThrowsError(try DiagnosticBundleService.makeSources(
            profile: "bundle-test", options: options, isSharedStorage: { _ in true })
        ) {
            guard case DiagnosticBundleError.linkedWorkspaceFolder = $0 else {
                return XCTFail("expected linkedWorkspaceFolder, got \($0)")
            }
        }

        let local = try DiagnosticBundleService.makeSources(
            profile: "bundle-test", options: options, isSharedStorage: { _ in false })
        XCTAssertEqual(local.configURL.resolvingSymlinksInPath(),
                       real.appendingPathComponent("config.yaml").resolvingSymlinksInPath())
        XCTAssertFalse(local.refused.contains { $0.path == "config.yaml" })
    }

    /// The refusal is shown in Settings as it is, so it goes through the catalog: under
    /// pseudo-localization (`\u{27E6}` marks catalog text) it carries the marker, and the
    /// failure line's advice about space and permissions is not what the screen shows for it.
    func testTheBundleRefusalIsCatalogText() throws {
        let text = Localization.$isPseudo.withValue(true) {
            DiagnosticBundleError.linkedWorkspaceFolder("bundle-test").localizedDescription
        }
        XCTAssertTrue(text.contains("\u{27E6}"), text)
        XCTAssertTrue(text.contains("bundle-test"), text)
    }
}
