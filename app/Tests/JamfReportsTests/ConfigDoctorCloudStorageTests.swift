import XCTest
@testable import JamfReports

/// The Config Doctor's cloud-storage and shared-workspace family. Pure rules —
/// no synced volume and no second Mac required — so the guidance itself is
/// pinned.
final class ConfigDoctorCloudStorageTests: XCTestCase {

    private let home = NSString(string: "~").expandingTildeInPath
    private func local(_ path: String) -> URL {
        URL(fileURLWithPath: "\(home)/Jamf-Reports/\(path)")
    }
    private func cloud(_ path: String) -> URL {
        URL(fileURLWithPath: "\(home)/Library/CloudStorage/OneDrive-Contoso/\(path)")
    }

    private func host(_ name: String, id: String? = nil) -> SharedWorkspace.Host {
        SharedWorkspace.Host(id: id ?? "id-\(name)", name: name)
    }

    private func activity(
        _ name: String,
        collectedAt: Date?,
        version: String = SharedWorkspace.appVersion
    ) -> SharedWorkspace.HostActivity {
        SharedWorkspace.HostActivity(
            host: host(name), lastCollectAt: collectedAt, appVersion: version
        )
    }

    private func inputs(
        workspace: URL? = nil, output: URL? = nil, archive: URL? = nil,
        backups: URL? = nil, conflicts: [String] = [],
        rootValidation: WorkspaceRootStore.Validation = .ok,
        rootIsCustom: Bool = false,
        coordinationEnabled: Bool = false,
        coordinationExplicit: Bool = false,
        otherHosts: [SharedWorkspace.HostActivity] = [],
        claim: SharedWorkspace.Claim? = nil,
        now: Date = Date()
    ) -> CloudStorageInputs {
        var built = CloudStorageInputs(
            workspaceRoot: workspace ?? local(""),
            rootValidation: rootValidation,
            rootIsCustom: rootIsCustom,
            workspace: workspace,
            outputDir: output, archiveDir: archive, backupsDir: backups,
            conflictCopies: conflicts,
            coordinationEnabled: coordinationEnabled,
            coordinationExplicit: coordinationExplicit,
            minCollectInterval: 12 * 3600,
            otherHosts: otherHosts,
            claim: claim,
            now: now
        )
        // A local volume, not the real one: the folders here sit under the real home, which a
        // runner does not have, so asking the machine would answer differently there.
        built.volumeIsLocalOf = { _ in true }
        return built
    }

    // MARK: - Root ownership

    func testVolumesRootWarnsThatOwnershipIsNotChecked() {
        let volume = URL(fileURLWithPath: "/Volumes/Reports/Jamf-Reports")
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(workspace: volume))
        let row = rows.first { $0.id == "cloud.root_ownership_unchecked" }
        XCTAssertEqual(row?.severity, .warn)
        XCTAssertTrue(row?.detail.contains("/Volumes/Reports/Jamf-Reports") == true)
    }

    /// A volume that cannot be asked (nil) is not shown to be local only when the folder is there,
    /// so the folder is made here: the default workspaces folder exists on a developer's Mac and
    /// not on a runner.
    func testAVolumeThatIsNotShownToBeLocalGetsTheOwnershipRow() throws {
        let folder = try scratchFolder()
        for locality in [false, nil] as [Bool?] {
            var input = inputs(workspace: folder, rootIsCustom: true)
            input.volumeIsLocalOf = { _ in locality }
            let rows = ConfigDoctorService.evaluateCloudStorage(input)
            XCTAssertEqual(rows.first { $0.id == "cloud.root_ownership_unchecked" }?.severity,
                           .warn, "locality \(String(describing: locality))")
        }
        var onLocalDisk = inputs(workspace: folder, rootIsCustom: true)
        onLocalDisk.volumeIsLocalOf = { _ in true }
        XCTAssertNil(ConfigDoctorService.evaluateCloudStorage(onLocalDisk)
            .first { $0.id == "cloud.root_ownership_unchecked" })
    }

    func testAFolderThatIsNotThereGetsNoOwnershipRowWhenItsVolumeCannotBeAsked() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-doctor-\(UUID().uuidString)", isDirectory: true)
        var input = inputs(workspace: missing, rootIsCustom: true)
        input.volumeIsLocalOf = { _ in nil }
        XCTAssertNil(ConfigDoctorService.evaluateCloudStorage(input)
            .first { $0.id == "cloud.root_ownership_unchecked" },
            "a folder that is not there has no owner to check")
    }

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-doctor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testHomeRootHasNoOwnershipRow() {
        let rows = ConfigDoctorService.evaluateCloudStorage(
            inputs(workspace: local(""), rootIsCustom: true))
        XCTAssertNil(rows.first { $0.id == "cloud.root_ownership_unchecked" })
    }

    // MARK: - Layout shapes

    func testFullyLocalWorkspaceEmitsNothing() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), output: local("prod/Generated Reports"),
            archive: local("prod/Generated Reports/archive"), backups: local("prod/backups")
        ))
        XCTAssertTrue(rows.isEmpty, "the default layout should be silent")
    }

    /// Replaces `testWorkspaceOnCloudWarnsAndRecommendsPublishingInstead`, which
    /// pinned the pre-2.7.0 rule that a synced workspace was always wrong.
    /// Hosting the workspace on a team folder is now a supported shape; the
    /// warning moved to the state that is actually dangerous — see the next
    /// test — so this fixture now asserts the opposite verdict deliberately.
    func testSharedWorkspaceWithCoordinationPasses() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/Jamf Reports/prod"),
            output: cloud("Team/Jamf Reports/prod/Generated Reports"),
            coordinationEnabled: true
        ))
        let row = rows.first { $0.id == "cloud.workspace" }
        XCTAssertEqual(row?.severity, .pass)
        XCTAssertTrue(row?.title.contains("OneDrive") == true)
    }

    /// The Documents path names no provider; the detected one names the row and the backups.
    func testAnICloudDesktopAndDocumentsWorkspaceNamesItsProvider() {
        var synced = inputs(
            workspace: URL(fileURLWithPath: "\(home)/Documents/Jamf-Reports/prod"),
            backups: URL(fileURLWithPath: "\(home)/Documents/Jamf-Reports/prod/backups"),
            coordinationEnabled: true)
        XCTAssertNil(ConfigDoctorService.evaluateCloudStorage(synced)
            .first { $0.id == "cloud.workspace" })
        let documents = "\(home)/Documents/"
        synced.sharedStorageOf = {
            $0.path.hasPrefix(documents) ? .provider(.iCloudDesktopAndDocuments) : nil
        }
        let rows = ConfigDoctorService.evaluateCloudStorage(synced)
        XCTAssertEqual(rows.first { $0.id == "cloud.workspace" }?.title,
                       "Shared workspace on iCloud Desktop & Documents")
        XCTAssertNotNil(rows.first { $0.id == "cloud.backups" })

        // A custom root and a report folder in Documents, with the workspace local.
        var publish = inputs(
            workspace: local("prod"),
            output: URL(fileURLWithPath: "\(home)/Documents/Reports"),
            rootIsCustom: true)
        publish.sharedStorageOf = synced.sharedStorageOf
        XCTAssertEqual(ConfigDoctorService.evaluateCloudStorage(publish)
            .first { $0.id == "cloud.output" }?.title,
            "Reports publish to iCloud Desktop & Documents")
        var root = inputs(workspace: URL(fileURLWithPath: "\(home)/Documents/JR/prod"),
                          rootIsCustom: true)
        root.sharedStorageOf = synced.sharedStorageOf
        XCTAssertEqual(ConfigDoctorService.evaluateCloudStorage(root)
            .first { $0.id == "cloud.root" }?.title,
            "Workspace is on iCloud Desktop & Documents")
        XCTAssertFalse(rows.contains {
            $0.title.contains("OneDrive") || $0.detail.contains("OneDrive")
        })
    }

    /// NFS or autofs outside `/Volumes` and a folder a sync tool marks name no provider, but they
    /// are shared storage: the rows come from `CloudStorage.sharedStorage`, not from a provider.
    func testANetworkVolumeAndASyncMarkerFolderGetTheSharedWorkspaceRows() {
        let storages: [(CloudStorage.SharedStorage, String)] = [
            (.networkVolume, "a network volume"),
            (.syncMarker(".stfolder"), "a folder a sync tool manages"),
        ]
        for (storage, name) in storages {
            var shared = inputs(
                workspace: local("prod"), output: local("prod/Generated Reports"),
                backups: local("prod/backups"), rootIsCustom: true, coordinationEnabled: true)
            shared.sharedStorageOf = { _ in storage }
            let rows = ConfigDoctorService.evaluateCloudStorage(shared)
            XCTAssertEqual(rows.first { $0.id == "cloud.workspace" }?.title,
                           "Shared workspace on \(name)", name)
            XCTAssertNotNil(rows.first { $0.id == "cloud.privacy" }, name)
            XCTAssertNotNil(rows.first { $0.id == "cloud.backups" }, name)
            XCTAssertEqual(rows.first { $0.id == "cloud.root" }?.title,
                           "Workspace is on \(name)", name)
        }
    }

    /// A name that describes the storage ("a network volume") is catalog text, so the rows around
    /// it read in one language; a provider's own name ("Dropbox") is not translated. Pseudo
    /// localization marks every `L` result, which shows which of the two a row took.
    func testTheRowsTranslateAStorageDescriptionAndLeaveAProductNameAlone() {
        func titles(_ storage: CloudStorage.SharedStorage) -> [String] {
            var shared = inputs(
                workspace: local("prod"), output: local("prod/Generated Reports"),
                backups: local("prod/backups"), rootIsCustom: true, coordinationEnabled: true)
            shared.sharedStorageOf = { _ in storage }
            return ConfigDoctorService.evaluateCloudStorage(shared).map(\.title)
        }
        Localization.$isPseudo.withValue(true) {
            let network = titles(.networkVolume).joined(separator: "\n")
            XCTAssertTrue(network.contains("\u{27E6}a network volume\u{27E7}"), network)
            let marker = titles(.syncMarker(".stfolder")).joined(separator: "\n")
            XCTAssertTrue(marker.contains("\u{27E6}a folder a sync tool manages\u{27E7}"), marker)
            let dropbox = titles(.provider(.dropbox)).joined(separator: "\n")
            XCTAssertTrue(dropbox.contains("Dropbox"), dropbox)
            XCTAssertFalse(dropbox.contains("\u{27E6}Dropbox\u{27E7}"), dropbox)
            for provider: CloudStorage.Provider in [.otherFileProvider, .detachedVolume] {
                XCTAssertTrue(
                    provider.localizedName.hasPrefix("\u{27E6}"), "\(provider) is a description")
            }
            for provider: CloudStorage.Provider in
                [.oneDrive, .iCloudDrive, .dropbox, .box, .googleDrive, .iCloudDesktopAndDocuments] {
                XCTAssertEqual(provider.localizedName, provider.displayName, "\(provider)")
            }
        }
        // Outside pseudo localization both spellings agree, so a log line and a row match.
        for storage: CloudStorage.SharedStorage in
            [.networkVolume, .syncMarker(".stfolder"), .provider(.otherFileProvider)] {
            XCTAssertEqual(storage.localizedName, storage.displayName)
        }
    }

    func testAnUnsharedWorkspaceHasNoSharedWorkspaceRows() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), backups: local("prod/backups"), coordinationEnabled: true))
        XCTAssertNil(rows.first { $0.id == "cloud.workspace" })
        XCTAssertNil(rows.first { $0.id == "cloud.privacy" })
    }

    func testSharedWorkspaceWithoutCoordinationWarns() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/Jamf Reports/prod"),
            coordinationEnabled: false
        ))
        let row = rows.first { $0.id == "cloud.workspace" }
        XCTAssertEqual(row?.severity, .warn, "a synced folder with no coordination is the risk")
        XCTAssertTrue(row?.hint?.contains("shared_workspace.enabled") == true)
    }

    /// An explicit `false` is a decision, not an oversight — the wording has to
    /// tell the operator which of the two they are looking at.
    func testExplicitlyDisabledCoordinationNamesTheSetting() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"),
            coordinationEnabled: false, coordinationExplicit: true
        ))
        XCTAssertTrue(
            rows.first { $0.id == "cloud.workspace" }?.detail
                .contains("set to false") == true
        )
    }

    /// Coordination fixes collisions. It does not decide who may read device
    /// serials, so that has to be surfaced separately every time.
    func testSharedWorkspaceAlwaysSurfacesTheReadAudience() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true
        ))
        let row = rows.first { $0.id == "cloud.privacy" }
        XCTAssertEqual(row?.severity, .suggest)
        XCTAssertTrue(row?.detail.contains("serials") == true)
    }

    func testPublishOnlyLayoutPasses() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), output: cloud("Team/Jamf Reports"),
            backups: local("prod/backups")
        ))
        XCTAssertEqual(rows.first { $0.id == "cloud.output" }?.severity, .pass)
        XCTAssertNil(rows.first { $0.id == "cloud.workspace" })
    }

    func testArchiveOnCloudWithoutOutputIsFlagged() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), output: local("prod/Generated Reports"),
            archive: cloud("Team/Archive")
        ))
        XCTAssertEqual(rows.first { $0.id == "cloud.archive" }?.severity, .warn)
    }

    func testBackupsOnCloudExplainsHostScopedPruning() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), backups: cloud("Team/backups")
        ))
        let row = rows.first { $0.id == "cloud.backups" }
        XCTAssertEqual(row?.severity, .suggest, "host-scoped pruning is no longer a warning")
        XCTAssertTrue(row?.detail.contains("this Mac made") == true)
    }

    // MARK: - Workspace root

    func testUnreachableRootFailsLoudly() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), rootValidation: .missing, rootIsCustom: true
        ))
        let row = rows.first { $0.id == "cloud.root" }
        XCTAssertEqual(row?.severity, .fail)
        XCTAssertTrue(row?.hint?.contains("Settings") == true)
    }

    func testReadOnlyRootExplainsSharePermissions() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), rootValidation: .notWritable, rootIsCustom: true
        ))
        XCTAssertEqual(rows.first { $0.id == "cloud.root" }?.severity, .fail)
    }

    func testRootsFailingOwnershipChecksFailLoudlyWithAFix() {
        for validation in [WorkspaceRootStore.Validation.notOwned, .groupOrWorldWritable, .hasACL] {
            let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
                workspace: local("prod"), rootValidation: validation, rootIsCustom: true
            ))
            let row = rows.first { $0.id == "cloud.root" }
            XCTAssertEqual(row?.severity, .fail, "\(validation)")
            XCTAssertNotNil(row?.hint, "\(validation)")
            XCTAssertTrue(row?.detail.contains("keeps using this folder") == true, "\(validation)")
        }
    }

    func testDefaultRootIsNotAnnounced() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), rootIsCustom: false
        ))
        XCTAssertNil(
            rows.first { $0.id == "cloud.root" }, "silence is the right report for a default"
        )
    }

    // MARK: - Coordination

    func testSoloMachineReportsThatCoordinationIsArmed() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true
        ))
        let row = rows.first { $0.id == "cloud.peers" }
        XCTAssertEqual(row?.severity, .pass)
        XCTAssertTrue(row?.title.contains("only one") == true)
    }

    func testPeersAreListedWithTheirLastCollect() {
        let now = Date()
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true,
            otherHosts: [
                activity("mac-a", collectedAt: now.addingTimeInterval(-3600)),
                activity("mac-b", collectedAt: now.addingTimeInterval(-7200)),
            ],
            now: now
        ))
        let row = rows.first { $0.id == "cloud.peers" }
        XCTAssertEqual(row?.severity, .pass)
        XCTAssertTrue(row?.title.contains("2 other") == true)
        XCTAssertTrue(row?.detail.contains("mac-a") == true)
    }

    /// A pre-2.7.0 build writing to the same folder still orders by mtime and
    /// prunes other machines' backups, so a mixed fleet has to be called out.
    func testMixedAppVersionsWarn() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true,
            otherHosts: [activity("mac-old", collectedAt: Date(), version: "2.6.1")]
        ))
        let row = rows.first { $0.id == "cloud.peerversions" }
        XCTAssertEqual(row?.severity, .warn)
        XCTAssertTrue(row?.detail.contains("2.6.1") == true)
    }

    func testUnknownPeerVersionDoesNotWarn() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true,
            otherHosts: [activity("mac-x", collectedAt: Date(), version: "unknown")]
        ))
        XCTAssertNil(
            rows.first { $0.id == "cloud.peerversions" },
            "an unreported version is not evidence of a mismatch"
        )
    }

    func testLiveClaimFromAnotherHostIsReportedAsNormal() {
        let now = Date()
        let claim = SharedWorkspace.Claim(
            host: host("mac-a"), operation: "collect", startedAt: now.addingTimeInterval(-120),
            expiresAt: now.addingTimeInterval(1800), pid: 42, appVersion: "2.7.0"
        )
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true, claim: claim, now: now
        ))
        let row = rows.first { $0.id == "cloud.claim" }
        XCTAssertEqual(row?.severity, .pass, "a peer working is healthy, not a problem")
        XCTAssertTrue(row?.title.contains("mac-a") == true)
    }

    func testExpiredClaimSaysItSelfHeals() {
        let now = Date()
        let claim = SharedWorkspace.Claim(
            host: host("mac-a"), operation: "collect", startedAt: now.addingTimeInterval(-86_400),
            expiresAt: now.addingTimeInterval(-80_000), pid: 42, appVersion: "2.7.0"
        )
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true, claim: claim, now: now
        ))
        let row = rows.first { $0.id == "cloud.claim" }
        XCTAssertEqual(row?.severity, .suggest)
        XCTAssertTrue(row?.detail.contains("takes it over") == true)
        // A renewal rewrites the start, and a release may not have synced here yet.
        XCTAssertTrue(row?.detail.contains("was last written") == true, row?.detail ?? "")
        XCTAssertFalse(row?.detail.contains("never released") == true, row?.detail ?? "")
    }

    func testClockSkewOnAPeerIsWarned() {
        let now = Date()
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true,
            otherHosts: [activity("mac-fast", collectedAt: now.addingTimeInterval(3600))],
            now: now
        ))
        let row = rows.first { $0.id == "cloud.clockskew" }
        XCTAssertEqual(row?.severity, .warn)
        XCTAssertTrue(row?.detail.contains("mac-fast") == true)
    }

    func testSmallClockDifferencesAreTolerated() {
        let now = Date()
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true,
            otherHosts: [activity("mac-close", collectedAt: now.addingTimeInterval(60))],
            now: now
        ))
        XCTAssertNil(rows.first { $0.id == "cloud.clockskew" }, "a minute of drift is normal")
    }

    func testCoordinationRowsAreSilentWhenCoordinationIsOff() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"), coordinationEnabled: false,
            otherHosts: [activity("mac-a", collectedAt: Date())]
        ))
        XCTAssertNil(rows.first { $0.id == "cloud.peers" })
        XCTAssertNil(rows.first { $0.id == "cloud.clockskew" })
    }

    // MARK: - Conflicts

    func testConflictCopiesAreReportedWithASample() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"),
            conflicts: ["summary_2026-08-20 2.json", "computers (1).json",
                        "config copy.yaml", "extra 4.json"]
        ))
        let row = rows.first { $0.id == "cloud.conflicts" }
        XCTAssertEqual(row?.severity, .warn)
        XCTAssertTrue(row?.title.contains("4 sync-conflict") == true)
        XCTAssertTrue(row?.detail.contains("+1 more") == true)
    }

    /// Dropbox names the Mac that lost the race inside the copy's name, so the row hands that
    /// name to the mask like any other name from a file.
    func testAConflictCopyNamesTheMacForTheMask() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"),
            conflicts: ["summary (Fabrikam Mac\u{2019}s conflicted copy 2026-08-20).json",
                        "computers (Bob's iMac's conflicted copy 2026-08-21).json",
                        "config copy.yaml"]))
        let row = rows.first { $0.id == "cloud.conflicts" }
        XCTAssertEqual(row?.names, ["Fabrikam Mac", "Bob's iMac"])
    }

    /// A copy that conflicted again names a Mac in each marker, and the row hands over both.
    func testACopyThatConflictedTwiceNamesBothMacsForTheMask() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: local("prod"),
            conflicts: ["f (Ava's MBP's conflicted copy 2026-08-20) "
                        + "(Bob's iMac's conflicted copy 2026-08-21).json"]))
        let row = rows.first { $0.id == "cloud.conflicts" }
        XCTAssertEqual(row?.names, ["Ava's MBP", "Bob's iMac"])
    }

    /// With coordination on, an occasional conflict copy is expected overlap
    /// rather than evidence of an unknown writer — so it drops to a suggestion
    /// and the advice changes from "find the other writer" to "space the runs".
    func testConflictCopiesAreDownweightedWhenCoordinating() {
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), conflicts: ["summary_2026-08-20 2.json"],
            coordinationEnabled: true
        ))
        let row = rows.first { $0.id == "cloud.conflicts" }
        XCTAssertEqual(row?.severity, .suggest)
        XCTAssertTrue(row?.hint?.contains("min_collect_interval_hours") == true)
    }

    /// A row that prints another Mac's name lists it, so `check` can hide it from pasted output.
    func testRowsThatPrintAnotherMacsNameListIt() {
        let now = Date()
        let claim = SharedWorkspace.Claim(
            host: host("Studio-Claim"), operation: "collect",
            startedAt: now.addingTimeInterval(-120), expiresAt: now.addingTimeInterval(1800),
            pid: 42, appVersion: "2.7.0")
        let ahead = activity("Studio-Ahead", collectedAt: now.addingTimeInterval(3600))
        let rows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true,
            otherHosts: [activity("Studio-Peer", collectedAt: now), ahead], claim: claim, now: now))
        XCTAssertEqual(
            Set(rows.first { $0.id == "cloud.peers" }?.names ?? []),
            ["Studio-Peer", "Studio-Ahead"])
        XCTAssertEqual(rows.first { $0.id == "cloud.claim" }?.names, ["Studio-Claim"])
        XCTAssertEqual(rows.first { $0.id == "cloud.clockskew" }?.names, ["Studio-Ahead"])
        for row in rows where ["cloud.peers", "cloud.claim", "cloud.clockskew"].contains(row.id) {
            for name in row.names {
                XCTAssertTrue(row.title.contains(name) || row.detail.contains(name), row.id)
            }
        }
        let stale = SharedWorkspace.Claim(
            host: host("Studio-Stale"), operation: "collect",
            startedAt: now.addingTimeInterval(-86_400), expiresAt: now.addingTimeInterval(-80_000),
            pid: 42, appVersion: "2.7.0")
        let staleRows = ConfigDoctorService.evaluateCloudStorage(inputs(
            workspace: cloud("Team/prod"), coordinationEnabled: true, claim: stale, now: now))
        XCTAssertEqual(staleRows.first { $0.id == "cloud.claim" }?.names, ["Studio-Stale"])
    }
}
