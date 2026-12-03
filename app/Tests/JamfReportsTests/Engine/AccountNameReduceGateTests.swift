import Foundation
import XCTest
@testable import JamfReports

/// `AccountNameReduceGate.storage`: the strict local-storage rule the automatic account-name
/// pass needs, since its rewrite cannot be undone (case matrix A5-A8).
final class AccountNameReduceGateTests: XCTestCase {

    private var root: URL!
    private var workspace: URL!
    private var dataDir: URL!
    private let id = try! WorkspaceID(validating: "gateprof")
    private let localConfig = "jamf_cli:\n  profile: \"gateprof\"\n"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reduce-gate-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        workspace = root.appendingPathComponent("gateprof", isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        chmod(workspace.path, 0o700)
        try? FileManager.default.removeItem(at: root)
    }

    /// Everything local; `home` is the test folder so marker walks stay inside it.
    private func probes(
        local: Bool? = true, domain: @escaping @Sendable (URL) -> String? = { _ in nil },
        pin: Bool = false
    ) -> AccountNameReduceGate.Probes {
        AccountNameReduceGate.Probes(
            volumeIsLocal: { _ in local },
            syncProbe: CloudStorage.SyncProbe(
                fileProviderDomain: domain, isUbiquitous: { _ in false }),
            home: root, hasPin: { _ in pin })
    }

    private func storage(
        config: String? = nil, folders: [URL]? = nil, probes: AccountNameReduceGate.Probes
    ) -> AccountNameReduceGate.Storage {
        AccountNameReduceGate.storage(
            workspace: id, workspaceURL: workspace, configText: config ?? localConfig,
            folders: folders ?? [dataDir], probes: probes)
    }

    private func isShared(_ storage: AccountNameReduceGate.Storage) -> Bool {
        if case .shared = storage { return true }
        return false
    }

    /// The live probes on a temp tree with no `_archive` yet: a folder that does not exist is
    /// not written, so it is not judged.
    func testALocalTreeWithMissingFoldersIsLocal() {
        let folders = [dataDir!,
                       workspace.appendingPathComponent("_archive/jamf-cli-data/computers"),
                       dataDir.appendingPathComponent("devices")]
        XCTAssertEqual(AccountNameReduceGate.storage(
            workspace: id, workspaceURL: workspace, configText: localConfig, folders: folders,
            probes: .init(hasPin: { _ in false })), .local)
        XCTAssertEqual(storage(probes: probes()), .local)
    }

    /// A5: the workspace is local, its data folder is under a provider.
    func testA5ADataFolderUnderAProviderIsShared() throws {
        let synced = root.appendingPathComponent("Library/CloudStorage/Dropbox/data")
        try FileManager.default.createDirectory(at: synced, withIntermediateDirectories: true)
        XCTAssertTrue(isShared(storage(folders: [synced], probes: probes())))
    }

    /// A6: a data folder reached through a link into a folder a sync tool manages, or into a
    /// File Provider folder, is judged where it leads.
    func testA6ALinkIntoASyncedFolderIsShared() throws {
        let marked = root.appendingPathComponent("Synced", isDirectory: true)
        try FileManager.default.createDirectory(
            at: marked.appendingPathComponent("data"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: marked.appendingPathComponent(".stfolder").path,
                                       contents: Data())
        let link = workspace.appendingPathComponent("linked-data")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: marked.appendingPathComponent("data"))
        XCTAssertTrue(isShared(storage(folders: [link], probes: probes())))

        let provided = root.appendingPathComponent("Provided/data", isDirectory: true)
        try FileManager.default.createDirectory(at: provided, withIntermediateDirectories: true)
        let other = workspace.appendingPathComponent("provided-data")
        try FileManager.default.createSymbolicLink(at: other, withDestinationURL: provided)
        let providerRoot = root.appendingPathComponent("Provided").path
        XCTAssertTrue(isShared(storage(folders: [other], probes: probes(
            domain: { $0.resolvingSymlinksInPath().path == providerRoot ? "com.example" : nil }))))
    }

    /// A7: a pin on this Mac, `enabled: true`, a locality that cannot be read, config.yaml that
    /// cannot be read, or a folder that cannot be checked.
    func testA7EachOtherSignOfSharingIsShared() throws {
        XCTAssertTrue(isShared(storage(probes: probes(pin: true))), "pin")
        XCTAssertTrue(isShared(storage(
            config: localConfig + "shared_workspace:\n  enabled: true\n", probes: probes())),
            "enabled")
        XCTAssertTrue(isShared(storage(
            config: localConfig + "shared_workspace:\n  enabled: yes\n", probes: probes())),
            "a value that is not false")
        XCTAssertTrue(isShared(storage(probes: probes(local: nil))), "locality unknown")
        XCTAssertTrue(isShared(storage(probes: probes(local: false))), "network volume")
        XCTAssertTrue(isShared(AccountNameReduceGate.storage(
            workspace: id, workspaceURL: workspace, configText: nil, folders: [dataDir],
            probes: probes())), "config unreadable")
        let dangling = workspace.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(
            at: dangling, withDestinationURL: root.appendingPathComponent("gone"))
        XCTAssertTrue(isShared(storage(folders: [dangling], probes: .init(
            home: root, hasPin: { _ in false }))), "a link that leads nowhere")
        chmod(workspace.path, 0)
        XCTAssertTrue(isShared(storage(probes: probes())), "a folder that cannot be checked")
    }

    /// A sync tool's marker, or a File Provider domain, on the home folder itself: the shared
    /// storage test stops below home, the gate does not.
    func testAMarkerOrDomainOnHomeIsShared() throws {
        XCTAssertEqual(storage(probes: probes()), .local)
        FileManager.default.createFile(
            atPath: root.appendingPathComponent(".stfolder").path, contents: Data())
        XCTAssertTrue(isShared(storage(probes: probes())), "marker at home")
        try FileManager.default.removeItem(at: root.appendingPathComponent(".stfolder"))
        let home = root.path
        XCTAssertTrue(isShared(storage(probes: probes(
            domain: { $0.resolvingSymlinksInPath().path == home ? "com.example" : nil }))),
            "domain on home")
    }

    /// A8: a peer's `enabled: false` does not make a provider folder local.
    func testA8APeersEnabledFalseIsIgnored() throws {
        let synced = root.appendingPathComponent("Library/CloudStorage/Box-Box/data")
        try FileManager.default.createDirectory(at: synced, withIntermediateDirectories: true)
        XCTAssertTrue(isShared(storage(
            config: localConfig + "shared_workspace:\n  enabled: false\n",
            folders: [synced], probes: probes())))
        XCTAssertEqual(storage(
            config: localConfig + "shared_workspace:\n  enabled: false\n", probes: probes()),
            .local, "false on local storage stays local")
    }
}
