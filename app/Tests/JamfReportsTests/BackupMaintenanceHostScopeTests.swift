import XCTest
@testable import JamfReports

/// Retention on a folder several Macs write to. The rule that matters: we only
/// ever delete a backup we can prove this machine made.
final class BackupMaintenanceHostScopeTests: XCTestCase {

    private var root: URL!
    private let profile = "backupscope"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-BackupScope-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile).appendingPathComponent("backups"),
            withIntermediateDirectories: true
        )
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var backupsDir: URL {
        ProfileService.workspaceURL(for: profile)!.appendingPathComponent("backups")
    }

    @discardableResult
    private func makeBackup(_ name: String, owner: String?) throws -> URL {
        let dir = backupsDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Partial, so no rule that keeps a complete backup applies: this suite is about which
        // Mac's folders are counted.
        try "x".write(to: dir.appendingPathComponent("computers.yaml"),
                      atomically: true, encoding: .utf8)
        try #"{"label":"scheduled-20260825","file_count":1,"products":{"pro":{"state":"partial"}}}"#
            .write(to: dir.appendingPathComponent("manifest.json"),
                   atomically: true, encoding: .utf8)
        if let owner {
            try owner.write(to: dir.appendingPathComponent(BackupMaintenance.ownerStampName),
                            atomically: true, encoding: .utf8)
        }
        return dir
    }

    func testOwnershipStampRoundTrips() throws {
        let dir = try makeBackup("20260825T010000", owner: nil)
        XCTAssertNil(BackupMaintenance.ownerHostID(of: dir))
        BackupMaintenance.stampOwnership(of: dir)
        XCTAssertEqual(
            BackupMaintenance.ownerHostID(of: dir), SharedWorkspace.currentHost.id
        )
    }

    func testUnstampedBackupHasNoOwner() throws {
        let dir = try makeBackup("20260825T020000", owner: "   \n")
        XCTAssertNil(
            BackupMaintenance.ownerHostID(of: dir),
            "a blank stamp is no stamp — it must not read as a real host"
        )
    }

    /// On local storage nothing changes: a single-Mac install that has never
    /// stamped a backup must keep pruning exactly as it did before.
    func testLocalStoragePrunesUnstampedBackups() throws {
        for hour in 1...5 {
            try makeBackup(String(format: "20260825T0%d0000", hour), owner: nil)
        }
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 2)
        let left = try FileManager.default.contentsOfDirectory(atPath: backupsDir.path)
        XCTAssertEqual(left.count, 2, "local retention must not depend on ownership stamps")
        XCTAssertTrue(left.contains("20260825T050000"), "the newest must survive")
    }

    /// Housekeeping takes no keep count from anywhere (`HeadlessRun`, `jamf-reports backup`),
    /// so the consent's "newest 10" is `defaultKeepCount`.
    func testHousekeepingWithoutAKeepCountKeepsTheNewestTen() throws {
        XCTAssertEqual(BackupMaintenance.defaultKeepCount, 10)
        for hour in 10...21 {
            try makeBackup("20260825T\(hour)0000", owner: nil)
        }
        BackupMaintenance.performPostSuccessHousekeeping(profile: profile, justFinished: nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: backupsDir.path).sorted()
        XCTAssertEqual(left.count, 10)
        XCTAssertEqual(left.first, "20260825T120000", "the two oldest go")
    }

    /// The consent says "newest 10" because neither caller of the housekeeping passes a count;
    /// a caller that reads one from config.yaml makes that sentence wrong.
    func testNoCallerOfTheHousekeepingPassesAKeepCount() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        var calls = 0
        for file in ["App/HeadlessRun.swift", "CLI/UtilityCommands.swift"] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            for call in text.components(separatedBy: "performPostSuccessHousekeeping(").dropFirst() {
                calls += 1
                let arguments = call.prefix { $0 != ")" }
                XCTAssertFalse(arguments.contains("keep:"), "\(file): \(arguments)")
            }
        }
        XCTAssertEqual(calls, 2, "a new caller needs the same check")
    }

    // MARK: - Stamping the folder a run finished

    /// A peer's newer scheduled folder, unstamped, beside the one this run made.
    private func finishedAndPeers() throws -> (mine: URL, peer: URL) {
        let mine = try makeBackup("20260825T010000", owner: nil)
        let peer = try makeBackup("20260825T090000", owner: nil)
        return (mine, peer)
    }

    func testHousekeepingStampsTheFolderTheRunFinishedNotAPeersNewerOne() throws {
        let (mine, peer) = try finishedAndPeers()
        BackupMaintenance.performPostSuccessHousekeeping(
            profile: profile, justFinished: mine)
        XCTAssertEqual(BackupMaintenance.ownerHostID(of: mine), SharedWorkspace.currentHost.id)
        XCTAssertNil(BackupMaintenance.ownerHostID(of: peer))
    }

    func testHousekeepingAfterARunThatWroteNoFolderStampsNothing() throws {
        let (mine, peer) = try finishedAndPeers()
        BackupMaintenance.performPostSuccessHousekeeping(profile: profile, justFinished: nil)
        XCTAssertNil(BackupMaintenance.ownerHostID(of: mine))
        XCTAssertNil(BackupMaintenance.ownerHostID(of: peer))
    }

    /// Retention on a shared folder still spends only this Mac's budget once the run names its
    /// folder: the older stamped one goes, the peer's newer one stays.
    func testSyncedHousekeepingCountsOnlyThisMachinesFolders() throws {
        try makeSyncedWorkspaceRoot()
        let older = try makeBackup("20260825T010000", owner: SharedWorkspace.currentHost.id)
        let mine = try makeBackup("20260825T020000", owner: nil)
        let peer = try makeBackup("20260825T090000", owner: "some-other-host-abc123")

        BackupMaintenance.performPostSuccessHousekeeping(
            profile: profile, justFinished: mine, keep: 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: older.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mine.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: peer.path))
        XCTAssertEqual(BackupMaintenance.ownerHostID(of: peer), "some-other-host-abc123")
    }

    // MARK: - Synced-volume pruning

    /// Redirects `JRC_TEST_WORKSPACES_ROOT` at a path shaped like a provider mount
    /// (`<home>/Library/CloudStorage/<Provider>/...`) under the temporary folder, so
    /// `CloudStorage.provider(for:)`, which matches `/Library/CloudStorage/` anywhere in a path,
    /// recognizes it and `pruneScheduledBackups` takes the host-scoped branch. Nothing is made
    /// in the real `~/Library/CloudStorage`.
    @discardableResult
    private func makeSyncedWorkspaceRoot() throws -> URL {
        let cloudRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-backupscope-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = cloudRoot
            .appendingPathComponent("Library/CloudStorage/OneDrive-JRCTest/Jamf-Reports",
                                    isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile).appendingPathComponent("backups"),
            withIntermediateDirectories: true
        )
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { try? FileManager.default.removeItem(at: cloudRoot) }
        return workspacesRoot
    }

    /// On a folder shared by several Macs, retention must only ever spend this
    /// machine's `keep` budget on backups it can prove it made.
    func testSyncedProviderPrunesOnlyThisMachinesScheduledBackups() throws {
        try makeSyncedWorkspaceRoot()
        try makeBackup("20260825T010000", owner: SharedWorkspace.currentHost.id)
        try makeBackup("20260825T020000", owner: "some-other-host-abc123")
        try makeBackup("20260825T030000", owner: nil)

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path))
        XCTAssertFalse(remaining.contains("20260825T010000"), "our own backup is prunable")
        XCTAssertTrue(remaining.contains("20260825T020000"), "another host's backup must survive")
        XCTAssertTrue(remaining.contains("20260825T030000"), "an unstamped backup must survive")
    }

    /// An unparseable name among candidates already scoped to this machine
    /// must still abort the whole prune — ownership scoping narrows WHICH
    /// backups are considered, not the safety rule for ordering them.
    func testSyncedProviderAbortsWholePruneWhenOwnBackupNameIsUnparseable() throws {
        try makeSyncedWorkspaceRoot()
        let mine = SharedWorkspace.currentHost.id
        try makeBackup("20260825T010000", owner: mine)
        // A OneDrive conflict-copy name — still ours, but not orderable.
        try makeBackup("20260825T010000 2", owner: mine)
        try makeBackup("20260825T020000", owner: "some-other-host-abc123")

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsDir.path)
        XCTAssertEqual(remaining.count, 3, "ambiguous ordering must abort the whole prune")
    }

    /// Another Mac's complete Protect part does not release this Mac's incomplete one: it
    /// could be pruned there, leaving no copy of what landed here.
    func testAnotherMachinesCompleteProtectPartDoesNotReleaseThisMachinesPartial() throws {
        try makeSyncedWorkspaceRoot()
        let mine = SharedWorkspace.currentHost.id
        func protect(_ dir: URL, _ result: BackupProductResult) throws {
            let manifest: [String: Any] = [
                "label": "scheduled-20260825", "file_count": 1,
                "products": ["pro": ["state": "partial"], "protect": result.manifestValue]]
            try JSONSerialization.data(withJSONObject: manifest)
                .write(to: dir.appendingPathComponent("manifest.json"))
        }
        try protect(try makeBackup("20260825T010000", owner: mine),
                    BackupProductResult(state: .partial, exitCode: 7, objectCounts: ["plans": 1]))
        try protect(try makeBackup("20260825T020000", owner: "some-other-host-abc123"),
                    BackupProductResult(state: .ok, exitCode: 0, objectCounts: ["plans": 2]))

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path))
        XCTAssertTrue(remaining.contains("20260825T010000"), "still held: no newer one of ours")
    }

    // MARK: - Shared storage the path alone does not reveal

    private func seedMixedOwnerBackups() throws {
        try makeBackup("20260825T010000", owner: SharedWorkspace.currentHost.id)
        try makeBackup("20260825T020000", owner: "some-other-host-abc123")
        try makeBackup("20260825T030000", owner: nil)
    }

    private func assertOnlyOwnBackupPruned(
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path))
        XCTAssertFalse(remaining.contains("20260825T010000"), "our own is prunable",
                       file: file, line: line)
        XCTAssertTrue(remaining.contains("20260825T020000"), "another host's survives",
                      file: file, line: line)
        XCTAssertTrue(remaining.contains("20260825T030000"), "an unstamped one survives",
                      file: file, line: line)
    }

    /// An NFS or autofs mount outside `/Volumes` looks local by path.
    func testANonLocalVolumeIsScopedToThisMachine() throws {
        try seedMixedOwnerBackups()
        BackupMaintenance.pruneScheduledBackups(
            profile: profile, keep: 0, volumeIsLocal: { _ in false })
        try assertOnlyOwnBackupPruned()
    }

    /// iCloud Desktop & Documents syncs `~/Documents` with no path that says so.
    func testAnICloudDesktopAndDocumentsFolderIsScopedToThisMachine() throws {
        try seedMixedOwnerBackups()
        BackupMaintenance.pruneScheduledBackups(
            profile: profile, keep: 0, volumeIsLocal: { _ in true },
            syncProbe: .iCloudEverywhere)
        try assertOnlyOwnBackupPruned()
    }

    func testSharedWorkspaceEnabledInConfigYamlIsRead() throws {
        try seedMixedOwnerBackups()
        try "shared_workspace:\n  enabled: true\n".write(
            to: ProfileService.workspaceURL(for: profile)!.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)
        try assertOnlyOwnBackupPruned()
    }

    /// Unreadable bytes make `ConfigLoader.load` throw. The file may well say `enabled: true`,
    /// so the prune stays scoped to this Mac rather than risk another Mac's backups.
    func testAConfigThatExistsButWillNotLoadReadsAsShared() throws {
        try seedMixedOwnerBackups()
        try Data([0xFF, 0xFE, 0xFD, 0x00]).write(
            to: ProfileService.workspaceURL(for: profile)!.appendingPathComponent("config.yaml"))
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)
        try assertOnlyOwnBackupPruned()
    }

    func testAMissingConfigIsNotShared() throws {
        try seedMixedOwnerBackups()
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path), [])
    }

    func testLocalStorageNotMarkedSharedStillPrunesEverything() throws {
        try seedMixedOwnerBackups()
        try "shared_workspace:\n  enabled: false\n".write(
            to: ProfileService.workspaceURL(for: profile)!.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path), [])
    }

    func testStagingDirsOnSharedStorageAreNotSweptWhateverThePath() throws {
        let stale = backupsDir.appendingPathComponent(".tmp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3 * 86_400)], ofItemAtPath: stale.path)

        XCTAssertEqual(
            BackupMaintenance.cleanStaleTempDirs(profile: profile, volumeIsLocal: { _ in false }),
            [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertEqual(BackupMaintenance.cleanStaleTempDirs(profile: profile).count, 1)
    }
}
