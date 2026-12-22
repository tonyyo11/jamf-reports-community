import XCTest
@testable import JamfReports

/// The refusal of a workspaces folder reached through a link into shared storage, through the
/// path the app runs: no root is passed, so `ProfileService.workspacesRoot()` supplies it
/// (`JRC_TEST_WORKSPACES_ROOT` in a debug build), and a screen's save is what asks.
/// `ConfigLinkedRootSaveTests` passes the root in. The folders are built in the real home folder
/// because `WorkspaceRootStore.validate` denies the temporary folder; each test removes them.
@MainActor
final class ConfigLinkedRootAppPathTests: XCTestCase {
    private let profile = "app-path-acme"
    private let typed = "thresholds:\n  stale_device_days: 30\n"
    private nonisolated(unsafe) var home: URL!
    private nonisolated(unsafe) var previousRoot: String?

    override func setUpWithError() throws {
        home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-apppath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        previousRoot = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        let top = home!
        let previous = previousRoot
        addTeardownBlock {
            if let previous { setenv("JRC_TEST_WORKSPACES_ROOT", previous, 1) } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            try? FileManager.default.removeItem(at: top)
        }
    }

    private nonisolated func folder(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Where the checks read a provider's folder, by its path.
    private func providerFolder() throws -> URL {
        try folder("Library/CloudStorage/OneDrive-JRCTest")
    }

    /// A real workspaces folder holding the profile's config.yaml.
    private func realRoot(_ name: String = "real-root") throws -> URL {
        let root = try folder(name)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try typed.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        return root
    }

    private func link(_ at: URL, to destination: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: at.path, withDestinationPath: destination)
    }

    private func useRoot(_ root: URL) {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    private func saveNotify() throws {
        try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "", detail: "full", profile: profile)
    }

    private func assertRefused(_ attempt: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try attempt(), line: line) { error in
            guard case ConfigService.ConfigError.linkedWorkspacesFolder = error else {
                return XCTFail("expected linkedWorkspacesFolder, got \(error)", line: line)
            }
        }
    }

    /// What the link leads to is as it was: the file as typed, nothing beside it.
    private func assertKept(_ root: URL, line: UInt = #line) throws {
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        XCTAssertEqual(
            try String(
                contentsOf: workspace.appendingPathComponent("config.yaml"), encoding: .utf8),
            typed, line: line)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: workspace.path), ["config.yaml"],
            line: line)
        // The test store's own folder (`AppSupport.resolved`) is not a save's doing.
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: root.path)
                .filter { $0 != ".app-support" },
            [profile], line: line)
    }

    func testEveryPanelSaveIsRefusedOnALinkedRootTheAppFinds() throws {
        let real = try realRoot()
        let root = try providerFolder().appendingPathComponent("Jamf-Reports")
        try link(root, to: real.path)
        useRoot(root)

        assertRefused { try saveNotify() }
        assertRefused { try DisplayConfigWriter.save(percentDecimals: 1, profile: profile) }
        assertRefused {
            _ = try ConfigService.save(
                profile: profile, state: .defaultState, existingDocument: nil)
        }
        try assertKept(real)
    }

    func testTheConfigScreensSaveIsRefusedAndTheFileIsKept() async throws {
        let real = try realRoot()
        let root = try providerFolder().appendingPathComponent("Jamf-Reports")
        try link(root, to: real.path)
        useRoot(root)
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] }, discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = profile
        try await store.loadConfig()
        store.configState.outputDir = "Edited in the app"

        do {
            try await store.saveConfig()
            XCTFail("a screen's save through a linked workspaces folder is refused")
        } catch ConfigService.ConfigError.linkedWorkspacesFolder {
        } catch { XCTFail("expected linkedWorkspacesFolder, got \(error)") }
        try assertKept(real)
    }

    func testARelativeLinkTargetIsJudged() throws {
        let real = try realRoot()
        let root = try providerFolder().appendingPathComponent("Jamf-Reports")
        try link(root, to: "../../../real-root")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: root.path), [profile],
            "the relative text leads to the real folder")
        useRoot(root)

        assertRefused { try saveNotify() }
        try assertKept(real)
    }

    func testADanglingLinkIsRefusedAndNothingIsMadeWhereItLeads() throws {
        let root = try providerFolder().appendingPathComponent("Jamf-Reports")
        try link(root, to: home.appendingPathComponent("not-made-yet").path)
        useRoot(root)

        assertRefused { try saveNotify() }
        let target = home.appendingPathComponent("not-made-yet")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testALinkThatLeadsBackToItselfOnSharedStorageIsRefused() throws {
        let root = try providerFolder().appendingPathComponent("Jamf-Reports")
        try link(root, to: "Jamf-Reports")
        useRoot(root)

        assertRefused { try saveNotify() }
    }

    func testAChainOfMoreThan32LinksFromSharedStorageIsRefused() throws {
        let real = try realRoot()
        let hops = try folder("hops")
        let count = 40
        for index in 1..<count {
            try link(hops.appendingPathComponent("hop\(index)"), to: "hop\(index + 1)")
        }
        try link(hops.appendingPathComponent("hop\(count)"), to: real.path)
        let root = try providerFolder().appendingPathComponent("Jamf-Reports")
        try link(root, to: hops.appendingPathComponent("hop1").path)
        useRoot(root)

        assertRefused { try saveNotify() }
        try assertKept(real)
    }

    /// A link on the way into the folder of a mounted disk that is not there to ask: no answer
    /// counts as shared.
    func testALinkIntoAMountedVolumeThatCannotBeProbedIsRefused() throws {
        let root = home.appendingPathComponent("to-disk")
        try link(root, to: "/Volumes/JRCTestDisk-\(UUID().uuidString)/Jamf-Reports")
        useRoot(root)

        assertRefused { try saveNotify() }
    }

    /// The folder's name spelled in another case reaches the same link on a case-insensitive
    /// volume.
    func testTheLinkIsFoundUnderACaseVariantOfItsName() throws {
        let real = try realRoot()
        let provider = try providerFolder()
        try link(provider.appendingPathComponent("Jamf-Reports"), to: real.path)
        let variant = provider.appendingPathComponent("jamf-REPORTS")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: variant.path), "a case-sensitive volume")
        useRoot(variant)

        assertRefused { try saveNotify() }
        try assertKept(real)
    }

    // MARK: - What still saves

    func testALinkOnALocalDiskStillSavesThroughTheAppsRoot() throws {
        let real = try realRoot()
        let root = home.appendingPathComponent("local-link")
        try link(root, to: real.path)
        useRoot(root)

        try saveNotify()
        let written = try String(
            contentsOf: real.appendingPathComponent("\(profile)/config.yaml"), encoding: .utf8)
        XCTAssertTrue(written.contains("notify:"), written)
    }

    func testALongChainOnALocalDiskIsNotASharedFolderAndTheSaveFailsOnItsOwn() throws {
        let real = try realRoot()
        let hops = try folder("hops")
        let count = 40
        for index in 1..<count {
            try link(hops.appendingPathComponent("hop\(index)"), to: "hop\(index + 1)")
        }
        try link(hops.appendingPathComponent("hop\(count)"), to: real.path)
        useRoot(hops.appendingPathComponent("hop1"))

        XCTAssertThrowsError(try saveNotify()) { error in
            if case ConfigService.ConfigError.linkedWorkspacesFolder = error {
                XCTFail("a chain on a local disk is not a link into shared storage: \(error)")
            }
        }
        try assertKept(real)
    }

    func testALoopOnALocalDiskIsNotASharedFolderAndTheSaveFailsOnItsOwn() throws {
        let root = home.appendingPathComponent("loop")
        try link(root, to: "loop")
        useRoot(root)

        XCTAssertThrowsError(try saveNotify()) { error in
            if case ConfigService.ConfigError.linkedWorkspacesFolder = error {
                XCTFail("a loop on a local disk is not a link into shared storage: \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), ["loop"])
    }

    func testAPlainRootStillSavesThroughTheAppsRoot() throws {
        let real = try realRoot()
        useRoot(real)

        try saveNotify()
        let written = try String(
            contentsOf: real.appendingPathComponent("\(profile)/config.yaml"), encoding: .utf8)
        XCTAssertTrue(written.contains("notify:"), written)
    }
}
