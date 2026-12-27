import XCTest
import os
@testable import JamfReports

/// Which folders of a shared config.yaml are used while this Mac cannot list the workspaces
/// folder, or cannot look at its record: the workspace's own, and the run says so.
final class SharedConfigPinListingTests: XCTestCase {

    private let fileManager = FileManager.default
    private let profile = "pinlist"
    private var root: URL!
    private var workspace: URL!
    private var appSupport: URL!

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-pinlist-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent(profile, isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let root = root!
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        }
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try write(folder: "ReportsHere")
    }

    private func write(
        folder: String, archive: String? = nil, sharing: Bool = true, retention: String = "archive"
    ) throws {
        try """
        shared_workspace:
          enabled: \(sharing)
        profiles:
          jamf_pro: \(profile)
        output:
          output_dir: "\(folder)"
          archive_dir: "\(archive ?? "\(folder)-archive")"
          archive_enabled: true
        jamf_cli:
          data_dir: "\(folder)-data"
        charts:
          historical_csv_dir: "\(folder)-history"
        html:
          history_file: "\(folder)-history.json"
        branding:
          logo_path: "logo.png"
        retention:
          enabled: true
          mode: \(retention)
          snapshot_keep_days: 1
        """.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func pin(as name: String) {
        XCTAssertNotNil(SharedConfigPin.check(profile: name, appSupport: appSupport).pinned)
    }

    /// The workspaces folder can be entered and not listed while `body` runs.
    private func unlisted<T>(_ body: () throws -> T) throws -> T {
        try fileManager.setAttributes([.posixPermissions: 0o311], ofItemAtPath: root.path)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        }
        XCTAssertThrowsError(
            try fileManager.contentsOfDirectory(atPath: root.path), "listed: this proves nothing")
        return try body()
    }

    private func assertOwnFolders(line: UInt = #line) throws {
        XCTAssertEqual(
            try WorkspacePaths.outputDir(for: profile).lastPathComponent, "Generated Reports",
            line: line)
        XCTAssertEqual(
            try WorkspacePaths.dataDir(for: profile).lastPathComponent, "jamf-cli-data", line: line)
        XCTAssertEqual(
            try WorkspacePaths.archiveDir(for: profile).lastPathComponent, "archive", line: line)
        XCTAssertEqual(
            try WorkspacePaths.historicalDir(for: profile).lastPathComponent, "snapshots",
            line: line)
        for (section, key) in [("html", "history_file"), ("branding", "logo_path")] {
            XCTAssertEqual(
                SharedConfigPin.safePathValue(workspace: workspace, section: section, key: key)
                    as? String, "", key, line: line)
        }
        XCTAssertEqual(
            SharedConfigPin.safePathValue(
                workspace: workspace, section: "output", key: "allow_absolute_paths") as? Bool,
            false, line: line)
    }

    // The first look at the folders in a process has to fail: a later one can answer from a cache.

    func testFoldersATeammateChangedAreNotUsedWhileTheWorkspacesCannotBeListed() throws {
        pin(as: profile)
        try write(folder: "elsewhere")
        try unlisted { try assertOwnFolders() }
    }

    func testAPinUnderALinkOfAnotherNameHoldsAsWell() throws {
        try fileManager.createSymbolicLink(
            at: root.appendingPathComponent("pinalias"), withDestinationURL: workspace)
        pin(as: "pinalias")
        try write(folder: "elsewhere")
        try unlisted { try assertOwnFolders() }
    }

    func testTheHoldEndsWhenTheWorkspacesListAgain() throws {
        pin(as: profile)
        try unlisted { try assertOwnFolders() }
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent, "ReportsHere")
        XCTAssertEqual(
            try WorkspacePaths.dataDir(for: profile).lastPathComponent, "ReportsHere-data")
    }

    /// The workspaces list and the workspace itself does not: its hold is asked again as well.
    func testTheHoldOfOneWorkspaceEndsWhenItListsAgain() throws {
        try write(folder: "ReportsHere", sharing: false)
        try fileManager.setAttributes([.posixPermissions: 0o311], ofItemAtPath: workspace.path)
        let held = try? WorkspacePaths.outputDir(for: profile).lastPathComponent
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path)
        XCTAssertEqual(held, "Generated Reports")
        XCTAssertEqual(try WorkspacePaths.outputDir(for: profile).lastPathComponent, "ReportsHere")
    }

    func testAWorkspacesFolderThatIsNotThereHoldsNothing() {
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("none").path, 1)
        XCTAssertTrue(SharedConfigPin.pathOverrides(workspace: workspace).isEmpty)
    }

    /// Nobody is sent to confirm a folder: there is nothing to confirm until it lists again.
    func testTheRunAndTheExportSayWhyTheFoldersAreNotUsed() throws {
        pin(as: profile)
        try write(folder: "/Volumes/elsewhere", archive: "/Volumes/elsewhere/archive")
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        try unlisted {
            SharedConfigPin.checkpoint(profile: profile, appSupport: appSupport) { line in
                lines.withLock { $0.append(line.text) }
            }
            let said = lines.withLock { $0 }.filter { $0.contains("cannot be listed") }
            XCTAssertEqual(said.count, 1, "\(said)")
            XCTAssertFalse(said.contains { $0.contains(root.path) }, "no path in a run's log")
            let note = SharedConfigPin.outputFolderNote(
                profile: profile, folder: try WorkspacePaths.outputDir(for: profile))
            XCTAssertEqual(note?.contains("cannot list"), true, note ?? "none")
            XCTAssertEqual(note?.contains("Config Doctor"), false, note ?? "none")
            let refused = WorkspacePaths.PathError.disallowedAbsolutePath(
                URL(fileURLWithPath: "/Volumes/elsewhere"))
            let reason = WorkspacePaths.refusal(of: refused, workspace: workspace)
            XCTAssertTrue(reason.contains("cannot be listed"), reason)
        }
    }

    func testTheScreensNameTheFolderAndNotTheConfig() throws {
        try write(folder: "ReportsHere", sharing: false)
        try unlisted {
            let check = SharedConfigPin.check(profile: profile, appSupport: appSupport)
            let state = WorkspaceStore.sharedConfigBanner(check: check)
            let headline = GlobalHealthBanner.headline(
                freshness: [], automation: [], sharedConfig: state.held,
                sharedConfigUnreadable: state.unreadable,
                sharedFolderUnlisted: state.folderUnlisted)
            XCTAssertEqual(headline?.text, "The workspace's folder cannot be listed")
            XCTAssertEqual(headline?.detail, state.unreadable, "and no run is said to stop")
            let rows = ConfigDoctorService.sharedConfigRows(
                profile: profile, appSupport: appSupport)
            XCTAssertEqual(rows.map(\.id), ["shared.folder"], "the parse row can stand beside it")
            XCTAssertEqual(rows.map(\.title), ["The workspace's folder cannot be listed"])
            XCTAssertThrowsError(
                try SharedConfigPin.confirm(
                    profile: profile, drifts: check.drifts, appSupport: appSupport)
            ) { XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .folderNotListed) }
        }
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
    }

    /// Its record is found by name, so nothing but the listing says that its folders are held.
    func testTheScreensNameTheFolderForAWorkspaceWithARecordToo() throws {
        pin(as: profile)
        func shown() -> (
            headline: String?, button: GlobalHealthBanner.PrimaryAction, rows: [String]
        ) {
            let state = WorkspaceStore.sharedConfigBanner(
                check: SharedConfigPin.check(profile: profile, appSupport: appSupport))
            let headline = GlobalHealthBanner.headline(
                freshness: [], automation: [], sharedConfig: state.held,
                sharedConfigUnreadable: state.unreadable,
                sharedFolderUnlisted: state.folderUnlisted)
            let button = GlobalHealthBanner.primaryAction(
                freshness: [], canCollect: true, sharedConfig: state.held)
            return (headline?.text, button, ConfigDoctorService.sharedConfigRows(
                profile: profile, appSupport: appSupport).map(\.title))
        }
        let before = shown()
        XCTAssertNil(before.headline)
        let title = "The workspace's folder cannot be listed"
        try unlisted {
            let now = shown()
            XCTAssertEqual(now.headline, title)
            XCTAssertEqual(now.button, .openConfigDoctor)
            XCTAssertEqual(now.rows, [title] + before.rows)
        }
    }

    /// Whether the folder is shared cannot be seen, so its record is not offered for removal.
    func testARecordIsNotStoppedWhileTheFolderCannotBeListed() throws {
        try write(folder: "ReportsHere", sharing: false)
        let shown = try XCTUnwrap(
            SharedConfigPin.previewTreatAsShared(profile: profile, appSupport: appSupport))
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown, appSupport: appSupport)
        let plan = try XCTUnwrap(
            SharedConfigPin.previewStopTreatingAsShared(profile: profile, appSupport: appSupport))
        try unlisted {
            for stop in [
                { _ = try SharedConfigPin.previewStopTreatingAsShared(
                    profile: self.profile, appSupport: self.appSupport) },
                { try SharedConfigPin.stopTreatingAsShared(
                    profile: self.profile, shown: plan, appSupport: self.appSupport) }
            ] {
                XCTAssertThrowsError(try stop()) {
                    XCTAssertEqual($0 as? SharedConfigPin.ConfirmError, .folderNotListed)
                }
            }
        }
        XCTAssertTrue(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        try SharedConfigPin.stopTreatingAsShared(
            profile: profile, shown: plan, appSupport: appSupport)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport), "again")
    }

    func testRetentionTakesNothingFromAFolderATeammateNamed() throws {
        pin(as: profile)
        try write(folder: "elsewhere")
        let old = try oldSnapshots(in: "elsewhere-data")
        _ = try unlisted { SnapshotRetentionService.sweepIfDue(profile: profile) }
        XCTAssertEqual(old.filter { fileManager.fileExists(atPath: $0.path) }, old)
    }

    /// The default data folder is not swept in place of the one config.yaml names either: which
    /// of the two is meant is what this Mac cannot tell.
    func testRetentionTakesNothingFromTheDefaultFolderMeanwhile() throws {
        pin(as: profile)
        let old = try oldSnapshots(in: "jamf-cli-data")
        _ = try unlisted { SnapshotRetentionService.sweepIfDue(profile: profile) }
        XCTAssertEqual(old.filter { fileManager.fileExists(atPath: $0.path) }, old)
        XCTAssertFalse(
            fileManager.fileExists(
                atPath: workspace.appendingPathComponent(".retention-last").path),
            "the day is not marked as swept")
    }

    func testRetentionDeletesNothingInALocalWorkspaceMeanwhile() throws {
        try write(folder: "ReportsHere", sharing: false, retention: "delete")
        let old = try oldSnapshots(in: "jamf-cli-data")
        _ = try unlisted { SnapshotRetentionService.sweepIfDue(profile: profile) }
        XCTAssertEqual(old.filter { fileManager.fileExists(atPath: $0.path) }, old)
    }

    /// Whether a sync tool manages a folder shows only in its listing: a workspace this Mac has
    /// no record of is held, and nothing is recorded from such a look.
    func testAWorkspaceSeenFirstWhileItCannotBeListedIsHeldAndNotRecorded() throws {
        try write(folder: "/Volumes/elsewhere", sharing: false)
        try fileManager.setAttributes([.posixPermissions: 0o311], ofItemAtPath: workspace.path)
        let held = SharedConfigPin.check(profile: profile, appSupport: appSupport)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workspace.path)
        XCTAssertFalse(held.isLocal)
        XCTAssertNil(held.pinned)
        XCTAssertEqual(held.drifts.map(\.key), SharedConfigPin.Key.allCases)
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        XCTAssertTrue(SharedConfigPin.check(profile: profile, appSupport: appSupport).isLocal)
    }

    /// The one setting that is not held without a record: a run that fails has to be told. The
    /// card has its least detail; the heartbeat is as typed, or its absence would be an alarm.
    func testAWorkspaceWithoutARecordStillSendsTheShortCard() throws {
        try write(folder: "ReportsHere", sharing: false)
        let typed = NotifyConfig(
            enabled: true, provider: "teams", url: "https://hooks.example.com/a", detail: "full",
            heartbeat: true)
        try unlisted {
            let sent = try XCTUnwrap(SharedConfigPin.effectiveNotify(
                typed, profile: profile, appSupport: appSupport))
            XCTAssertEqual(sent.resolvedDetail, .minimal)
            XCTAssertEqual(sent.resolvedURL, typed.resolvedURL)
            XCTAssertTrue(sent.sendsHeartbeat)
        }
        XCTAssertFalse(SharedConfigPin.hasPin(profile: profile, appSupport: appSupport))
        // One its own config.yaml marks as shared is held as at any unattended first look.
        try write(folder: "ReportsHere", sharing: true)
        try unlisted {
            try SharedConfigPin.withFirstSightOrigin(.unattended) {
                XCTAssertNil(SharedConfigPin.effectiveNotify(
                    typed, profile: profile, appSupport: appSupport))
            }
        }
    }

    private func oldSnapshots(in folder: String) throws -> [URL] {
        let kind = workspace.appendingPathComponent("\(folder)/computers-list", isDirectory: true)
        try fileManager.createDirectory(at: kind, withIntermediateDirectories: true)
        return try (1...3).map {
            let file = kind.appendingPathComponent("computers-list_2020010\($0)T010101.json")
            try Data("[]".utf8).write(to: file)
            return file
        }
    }

    func testARecordThatCannotBeLookedAtIsNotNoRecord() throws {
        let closed = root.appendingPathComponent("settings", isDirectory: true)
        try fileManager.createDirectory(at: closed, withIntermediateDirectories: true)
        XCTAssertNotNil(SharedConfigPin.check(profile: profile, appSupport: closed).pinned)
        try write(folder: "elsewhere", sharing: false)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer {
            try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path)
        }
        XCTAssertThrowsError(try fileManager.contentsOfDirectory(atPath: closed.path), "open")
        XCTAssertTrue(SharedConfigPin.hasPin(profile: profile, appSupport: closed))
        let check = SharedConfigPin.check(profile: profile, appSupport: closed, persist: false)
        XCTAssertTrue(check.pinUnreadable)
        XCTAssertFalse(check.isLocal)
        XCTAssertEqual(check.drifts.map(\.key), SharedConfigPin.Key.allCases)
    }
}
