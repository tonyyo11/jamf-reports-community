import Foundation
import XCTest
@testable import JamfReports

/// Retention never removes the newest complete Jamf Pro part or the newest complete Protect part,
/// and while no scheduled backup's Jamf Pro part is complete it removes none it cannot judge.
final class BackupCompleteRetentionTests: XCTestCase {

    private var profile = ""
    private var backupsRoot: URL!

    override func setUpWithError() throws {
        profile = "bkkeep\(Int.random(in: 10_000...99_999))"
        guard let root = WorkspacePathGuard.root(for: profile) else {
            throw XCTSkip("workspace root unavailable for test profile")
        }
        backupsRoot = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupsRoot, withIntermediateDirectories: true)
        let rootCopy = root
        addTeardownBlock { try? FileManager.default.removeItem(at: rootCopy) }
    }

    /// A scheduled backup folder for day `day` of May with `files` on disk. `claimed` is the
    /// manifest's file count (the files on disk by default).
    private func backup(
        _ day: Int, pro: String?, protect: String? = nil,
        files: [String] = ["computers/1.xml"], claimed: Int? = nil, noJamfPro: Bool = false,
        emptyProtect: Bool = false, madeAt: String? = nil
    ) throws {
        let folder = backupsRoot.appendingPathComponent(name(day), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files {
            let url = folder.appendingPathComponent(file)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        var manifest: [String: Any] = [
            "label": "scheduled-\(day)",
            "created_at": madeAt ?? "2026-05-\(pad(day))T12:00:00Z",
            "file_count": claimed ?? files.count,
        ]
        var products: [String: Any] = [:]
        if let pro {
            var value: [String: Any] = ["state": pro]
            if noJamfPro { value["reason"] = BackupProductResult.noJamfProReason }
            products["pro"] = value
        }
        if let protect { products["protect"] = ["state": protect] }
        if emptyProtect { products["protect"] = ["state": "partial", "exit_code": 0] }
        if !products.isEmpty { manifest["products"] = products }
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: folder.appendingPathComponent("manifest.json"))
    }

    private func pad(_ day: Int) -> String { String(format: "%02d", day) }
    /// Noon UTC, so the day the card names is the same in every time zone.
    private func name(_ day: Int) -> String { "202605\(pad(day))T120000" }

    private func remaining(keep: Int) throws -> [String] {
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: keep)
        return try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)
            .filter { $0.hasPrefix("2026") }.sorted()
    }

    /// `remaining`, with `hidden` unreadable until the clean-up says `said`: a share or synced
    /// folder that reads short once and whole a moment later.
    private func remaining(keep: Int, hiding hidden: String, until said: String) throws
        -> [String] {
        let path = backupsRoot.appendingPathComponent(hidden).path
        let restore: @Sendable () -> Void = {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        addTeardownBlock { restore() }
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: keep) { line in
            if line.text.contains(said) { restore() }
        }
        return try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)
            .filter { $0.hasPrefix("2026") }.sorted()
    }

    func testACompleteBackupThatReadShortOnceIsKept() throws {
        let partial = ["computers/1.xml", "_failures.yaml"]
        try backup(1, pro: "ok")
        try backup(2, pro: "partial", protect: "ok", files: partial + ["protect/a.yaml"])
        try backup(3, pro: "partial", files: partial)

        let left = try remaining(
            keep: 1, hiding: name(1) + "/computers", until: "newest complete Jamf Protect backup")

        XCTAssertEqual(left, [name(1), name(2), name(3)])
    }

    func testTheOnlyWholeProtectPartThatReadShortOnceIsKept() throws {
        let partial = ["computers/1.xml", "_failures.yaml"]
        try backup(1, pro: "partial", protect: "ok", files: partial + ["protect/a.yaml"])
        try backup(2, pro: "ok")
        try backup(3, pro: "partial", files: partial)

        let left = try remaining(
            keep: 1, hiding: name(1) + "/protect", until: "newest complete Jamf Pro backup")

        XCTAssertEqual(left, [name(1), name(2), name(3)])
    }

    func testPartialsAloneAreNotHeld() throws {
        for day in 1...5 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }

        XCTAssertEqual(try remaining(keep: 2), [name(4), name(5)])
    }

    func testNewerPartialsNeverPushOutTheLastCompleteBackup() throws {
        try backup(1, pro: "ok")
        for day in 2...5 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }

        XCTAssertEqual(try remaining(keep: 2), [name(1), name(4), name(5)])
    }

    /// A partial export is named by its failures file whatever its manifest says.
    func testAFailuresFileMakesAnOkBackupPartial() throws {
        try backup(1, pro: "ok")
        try backup(2, pro: "ok", files: ["computers/1.xml", "_failures.json"])
        try backup(3, pro: "ok", files: ["computers/1.xml", "_failures.yaml"])

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(3)])
    }

    func testOnceACompleteOneExistsUnknownOnesAgeOut() throws {
        try backup(1, pro: nil)
        try backup(2, pro: "ok")
        try backup(3, pro: "ok")

        XCTAssertEqual(try remaining(keep: 1), [name(3)])
    }

    func testWhileNoneIsCompleteNothingUnknownIsRemoved() throws {
        try backup(1, pro: nil)
        try backup(2, pro: nil)
        for day in 3...4 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2), name(4)])
    }

    /// Fewer files than the manifest counted (a share still syncing) is not complete and does
    /// not end the freeze.
    func testABackupMissingFilesIsKeptAndDoesNotEndTheFreeze() throws {
        try backup(1, pro: nil)
        try backup(2, pro: "ok", files: ["computers/1.xml"], claimed: 3)
        try backup(3, pro: "ok", files: [], claimed: 2)
        try backup(4, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2), name(3), name(4)])
    }

    /// A folder with nothing to restore outside `protect/` is not a complete Jamf Pro backup.
    func testAProtectOnlyFolderIsNotACompleteJamfProBackup() throws {
        try backup(1, pro: "ok")
        try backup(2, pro: "ok", files: ["protect/a.yaml"])

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2)])
    }

    /// Nor is it kept by the freeze: it can never be the last Jamf Pro backup.
    func testAFolderWithNothingToRestoreAgesOutWhileNoneIsComplete() throws {
        try backup(1, pro: "ok", files: ["protect/a.yaml"])
        try backup(2, pro: nil)
        try backup(3, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])

        XCTAssertEqual(try remaining(keep: 1), [name(2), name(3)])
    }

    func testTheNewestCompleteProtectPartIsKept() throws {
        try backup(1, pro: "ok", protect: "ok", files: ["computers/1.xml", "protect/a.yaml"])
        try backup(2, pro: "ok")
        try backup(3, pro: "ok")

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(3)])
    }

    func testAnUnmarkedFolderHoldingOnlyItsManifestIsKeptWhileNoneIsComplete() throws {
        try backup(1, pro: nil, files: [], claimed: 3)
        try backup(2, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2)])
    }

    /// With a failures file an unmarked folder is partial and is counted and pruned like one;
    /// a whole one with fewer files than those stays.
    func testUnmarkedBackupsAreJudgedByTheirFailuresFile() throws {
        let partial = ["computers/1.xml", "computers/2.xml"]
        try backup(1, pro: nil)
        try backup(2, pro: nil, files: partial + ["_failures.yaml"])
        try backup(3, pro: nil, files: partial + ["_failures.json"])
        try backup(4, pro: nil, files: partial + ["_failures.yaml"])

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(4)])
    }

    /// What was there at the upgrade stays while nothing is complete, partial runs stop adding
    /// to the folder count, and the first complete backup lets the old ones go.
    func testWhileNoneIsCompleteTheFolderCountStopsGrowing() throws {
        let partial = ["computers/1.xml", "_failures.yaml", "protect/a.yaml"]
        for day in 1...10 { try backup(day, pro: nil) }
        var counts: [Int] = []
        for day in 11...30 {
            try backup(day, pro: "partial", protect: "ok", files: partial)
            counts.append(try remaining(keep: 10).count)
        }
        XCTAssertEqual(counts, (11...30).map { min($0, 20) })

        try backup(31, pro: "ok")
        XCTAssertEqual(try remaining(keep: 10), (22...31).map { name($0) })
    }

    /// A folder that cannot be listed is not known to be complete, so it releases nothing.
    func testAFolderThatCannotBeListedIsNotComplete() throws {
        try backup(1, pro: nil)
        try backup(2, pro: "ok")
        try backup(3, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        let folder = backupsRoot.appendingPathComponent(name(2), isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o100], ofItemAtPath: folder.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2), name(3)])
    }

    func testAnEmptyProtectExportDoesNotReplaceTheLastPartWithObjects() throws {
        try backup(1, pro: "ok", protect: "ok", files: ["computers/1.xml", "protect/a.yaml"])
        try backup(2, pro: "ok", emptyProtect: true)
        try backup(3, pro: "ok", emptyProtect: true)

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(3)])
    }

    func testTheNewestCompleteJamfProAndProtectAreKeptInTwoFolders() throws {
        let partial = ["computers/1.xml", "_failures.yaml"]
        try backup(1, pro: "partial", protect: "ok", files: partial + ["protect/a.yaml"])
        try backup(2, pro: "ok")
        for day in 3...4 { try backup(day, pro: "partial", files: partial) }

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2), name(4)])
    }

    /// A newer empty export releases the Protect-only backup, which is then older than every
    /// place kept: the last Protect part with objects stays all the same.
    func testTheNewestCompleteProtectPartStaysWhenItIsOutranked() throws {
        try backup(1, pro: "skipped", protect: "ok", files: ["protect/a.yaml"])
        try backup(2, pro: "ok", emptyProtect: true)

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2)])
    }

    /// One dated ahead is left alone and does not stand for the newest complete backup.
    func testABackupDatedAheadIsNotTheProtectedOne() throws {
        try backup(1, pro: "ok")
        try backup(2, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        try backup(31, pro: "ok", madeAt: "2099-01-01T00:00:00Z")

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2), name(31)])
    }

    /// On shared storage another Mac's newer complete backup does not stand for this Mac's.
    func testAPeersNewerCompleteBackupLeavesThisMacsProtected() throws {
        try backup(1, pro: "ok")
        try backup(2, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        try backup(3, pro: "ok")
        func folder(_ day: Int) -> URL {
            backupsRoot.appendingPathComponent(name(day), isDirectory: true)
        }
        for day in 1...2 { BackupMaintenance.stampOwnership(of: folder(day)) }
        try Data("another-mac".utf8).write(
            to: folder(3).appendingPathComponent(BackupMaintenance.ownerStampName))

        BackupMaintenance.pruneScheduledBackups(
            profile: profile, keep: 1, volumeIsLocal: { _ in false })

        for day in 1...3 {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder(day).path), "day \(day)")
        }
    }

    /// What a partial backup's card and log add.
    func testTheSentenceNamesTheNewestCompleteBackupAndCountsNewerPartials() throws {
        let kept = "Newest complete scheduled or command-line Jamf Pro backup on this Mac: "
            + "2026-05-01. Newer partial backups: "
        try backup(1, pro: "ok")
        try backup(2, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        let one = BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 10)
        XCTAssertEqual(one, kept + "1.")

        try backup(3, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        let two = BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 10)
        XCTAssertEqual(two, kept + "2.")

        // A card is sent once a day, however far the count has climbed.
        XCTAssertEqual(
            ScheduledRunSignals.failureFingerprint(one ?? ""),
            ScheduledRunSignals.failureFingerprint(two ?? "-"))
    }

    /// The count is of what is still there after this clean-up.
    func testTheSentenceCountsNoBackupThisCleanUpRemoves() throws {
        try backup(1, pro: "ok")
        for day in 2...4 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }

        XCTAssertEqual(
            BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 2),
            "Newest complete scheduled or command-line Jamf Pro backup on this Mac: 2026-05-01. "
                + "Newer partial backups: 2.")
    }

    func testTheSentenceSaysWhenNothingIsKnownToBeComplete() throws {
        try backup(1, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])

        XCTAssertEqual(
            BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 10),
            "None of this Mac's scheduled or command-line Jamf Pro backups is known to be "
                + "complete.")
    }

    /// A jamf-cli that names this profile and writes one object for `backup`, then `ending`.
    /// Returns it with the version probe it replaced.
    private func standIn(
        _ ending: String, in workspace: URL
    ) throws -> (URL, @Sendable () -> String?) {
        let stub = workspace.appendingPathComponent("stand-in-cli")
        try """
        #!/bin/sh
        out=""; prev=""
        for a in "$@"; do if [ "$prev" = "--output" ]; then out="$a"; fi; prev="$a"; done
        case " $* " in
          *" config list "*)
            echo '[{"name":"\(profile)","url":"https://jamf.example.invalid"}]' ;;
          *" backup "*)
            mkdir -p "$out"
            echo '{"a":1}' > "$out/computers.json"
            \(ending) ;;
          *) echo '[]' ;;
        esac
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let probe = JamfCLIInstaller.installedVersionProbe
        JamfCLIInstaller.installedVersionProbe = { nil }
        ProfileAuthMethod.invalidateCache()
        return (stub, probe)
    }

    /// What bounds the unjudged backups that are kept: none this version writes is one.
    func testABackupThisVersionWritesIsJudged() async throws {
        let workspace = backupsRoot.deletingLastPathComponent()
        let (stub, probe) = try standIn("exit 0", in: workspace)
        defer { JamfCLIInstaller.installedVersionProbe = probe }
        let name = profile

        let folder = try await ExecutableLocator.$standIn.withValue(stub) {
            try await CLIBridge().backupRun(
                profile: name, label: "scheduled-t", onLine: { _ in }).folder
        }

        XCTAssertEqual(BackupMaintenance.jamfProContent(of: try XCTUnwrap(folder)), .complete)
    }

    /// The included CLI cleans up by the same rule, and what it writes is marked partial: by
    /// exit 7, and by a failures file after exit 0.
    func testTheCommandKeepsTheLastCompleteBackupAndMarksItsOwnPartial() async throws {
        let workspace = backupsRoot.deletingLastPathComponent()
        try backup(1, pro: "ok")
        for day in 2...10 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }
        let name = profile

        for ending in ["exit 7", "echo 'computers: boom' > \"$out/_failures.yaml\""] {
            let (stub, probe) = try standIn(ending, in: workspace)
            defer { JamfCLIInstaller.installedVersionProbe = probe }
            let before = Set(try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path))

            let result = try await ExecutableLocator.$standIn.withValue(stub) {
                try await Backup.perform(profile: name)
            }

            XCTAssertEqual(result.0, 7, "\(ending): \(result)")
            let made = Set(try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path))
                .subtracting(before)
            let written = backupsRoot.appendingPathComponent(try XCTUnwrap(made.first))
            XCTAssertEqual(BackupProductResult.pro(inBackup: written)?.state, .partial, ending)
        }

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: backupsRoot.appendingPathComponent(self.name(1)).path))
    }

    /// A schedule tells it too: Failed and one card, where jamf-cli exits 0 beside its list of
    /// what it could not export.
    func testAScheduledBackupThatExitsZeroWithAFailuresFileIsFailed() async throws {
        let workspace = backupsRoot.deletingLastPathComponent()
        let config = "jamf_cli:\n  profile: \(profile)\nnotify:\n  enabled: true\n"
            + "  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let (stub, probe) = try standIn(
            "echo 'computers: boom' > \"$out/_failures.yaml\"", in: workspace)
        defer { JamfCLIInstaller.installedVersionProbe = probe }
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        let schedule = Schedule(
            name: "backup", profile: profile, schedule: "Daily 07:00", cadence: "daily",
            mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.\(profile).backup")

        let outcome = await ExecutableLocator.$standIn.withValue(stub) {
            await runSchedule(schedule, verbose: false)
        }

        XCTAssertEqual(outcome.outcome, .failed, "\(outcome)")
        XCTAssertEqual(outcome.processExitCode, 7)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "\(WebhookCapture.posted)")
    }

    /// The included CLI's `backup` posts its own card, which names it too.
    func testThePartialBackupCommandsCardNamesTheNewestCompleteBackup() async throws {
        let workspace = backupsRoot.deletingLastPathComponent()
        let config = "jamf_cli:\n  profile: \(profile)\nnotify:\n  enabled: true\n"
            + "  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
        try config.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try backup(1, pro: "ok")
        let (stub, probe) = try standIn(
            "echo 'computers: boom' > \"$out/_failures.yaml\"\n    exit 7", in: workspace)
        defer { JamfCLIInstaller.installedVersionProbe = probe }
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        let name = profile

        let result = try await ExecutableLocator.$standIn.withValue(stub) {
            try await Backup.perform(profile: name)
        }

        XCTAssertEqual(result.0, 7, "\(result)")
        XCTAssertEqual(WebhookCapture.posted.count, 1, "\(WebhookCapture.posted)")
        XCTAssertTrue(
            WebhookCapture.posted.first?.contains(
                "Newest complete scheduled or command-line Jamf Pro backup on this Mac: "
                    + "2026-05-01. Newer partial backups: 1.")
                == true, "\(WebhookCapture.posted)")
    }

    /// A mistaken run marked "no Jamf Pro" keeps the rules; after that many in a row they end.
    func testOneBackupRecordingNoJamfProDoesNotEndTheProtection() throws {
        try backup(1, pro: "ok")
        for day in 2...3 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }
        try backup(4, pro: "skipped", protect: "ok", files: ["protect/a.yaml"], noJamfPro: true)

        XCTAssertNil(BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 2))
        XCTAssertEqual(try remaining(keep: 2), [name(1), name(3), name(4)])

        try backup(5, pro: "skipped", protect: "ok", files: ["protect/a.yaml"], noJamfPro: true)
        XCTAssertEqual(try remaining(keep: 2), [name(4), name(5)])
    }

    /// Unjudged backups newer than the newest complete one may be the newest that restores.
    func testUnknownBackupsNewerThanTheNewestCompleteOneAreKept() throws {
        try backup(1, pro: "ok")
        try backup(2, pro: nil)
        try backup(3, pro: nil)
        for day in 4...5 {
            try backup(day, pro: "partial", files: ["computers/1.xml", "_failures.yaml"])
        }

        XCTAssertEqual(
            try remaining(keep: 2), [name(1), name(2), name(3), name(4), name(5)])
    }

    /// A Protect part marked ok with its files gone does not replace the last whole one.
    func testAProtectPartWithItsFilesGoneDoesNotReplaceTheLastWholeOne() throws {
        try backup(
            1, pro: "skipped", protect: "ok", files: ["protect/a.yaml"], noJamfPro: true)
        try backup(
            2, pro: "skipped", protect: "ok", files: ["computers/1.xml"], noJamfPro: true)

        XCTAssertEqual(try remaining(keep: 1), [name(1), name(2)])
    }

    /// A Jamf School workspace has no Jamf Pro, so old Jamf Pro backups age out as before.
    func testAWorkspaceWithoutJamfProKeepsNoJamfProBackupForever() throws {
        try backup(1, pro: nil)
        try backup(2, pro: "skipped", protect: "ok", files: ["protect/a.yaml"], noJamfPro: true)
        try backup(3, pro: "skipped", protect: "ok", files: ["protect/a.yaml"], noJamfPro: true)

        XCTAssertEqual(try remaining(keep: 1), [name(3)])
    }
}
