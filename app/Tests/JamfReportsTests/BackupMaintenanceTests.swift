import XCTest
@testable import JamfReports

/// BackupMaintenance: scheduled-backup retention + abandoned staging cleanup.
/// Production accumulated a months-old `.tmp-*` dir from an interrupted backup.
final class BackupMaintenanceTests: XCTestCase {

    private var profile = ""
    private var backupsRoot: URL!

    override func setUpWithError() throws {
        profile = "bktest\(Int.random(in: 10_000...99_999))"
        guard let root = WorkspacePathGuard.root(for: profile) else {
            throw XCTSkip("workspace root unavailable for test profile")
        }
        backupsRoot = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupsRoot, withIntermediateDirectories: true)
        let rootCopy = root
        addTeardownBlock { try? FileManager.default.removeItem(at: rootCopy) }
    }

    private func makeBackup(
        name: String, label: String, age: TimeInterval, files: Int? = 3,
        made: String = "2026-06-01T00:00:00Z"
    ) throws {
        let dir = backupsRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for index in 0..<(files ?? 0) {
            try Data("x".utf8).write(to: dir.appendingPathComponent("computers\(index).yaml"))
        }
        var manifest: [String: Any] = [
            "label": label, "created_at": made, "products": ["pro": ["state": "ok"]],
        ]
        manifest["file_count"] = files
        let data = try JSONSerialization.data(withJSONObject: manifest)
        try data.write(to: dir.appendingPathComponent("manifest.json"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: dir.path
        )
    }

    // MARK: - RunMode

    func testBackupRunModeRoundTripsRawValue() {
        XCTAssertEqual(Schedule.RunMode(rawValue: "backup"), .backup)
        XCTAssertEqual(Schedule.RunMode.backup.rawValue, "backup")
        XCTAssertTrue(Schedule.RunMode.allCases.contains(.backup))
        XCTAssertTrue(Schedule.RunMode.backup.defaultTiers.isEmpty, "backup never collects")
    }

    // MARK: - Retention

    /// A sync provider re-stamps directory mtimes when it materializes their
    /// contents. Ordering must come from the timestamp in the NAME, or the
    /// prune deletes the newest backups instead of the oldest.
    func testPruneOrdersByDirectoryNameNotModificationDate() throws {
        // mtimes deliberately inverted against the names: the OLDEST name
        // carries the freshest mtime, as a re-sync would leave it.
        try makeBackup(name: "20260501T010101", label: "scheduled-a", age: 1)
        try makeBackup(name: "20260502T010101", label: "scheduled-b", age: 2 * 86_400)
        try makeBackup(name: "20260503T010101", label: "scheduled-c", age: 4 * 86_400)

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 1)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)
        XCTAssertEqual(
            remaining.filter { $0.hasPrefix("2026") },
            ["20260503T010101"],
            "the newest backup by name must survive regardless of mtime"
        )
    }

    /// Deleting is unrecoverable, so an ordering we cannot establish for every
    /// candidate must abort the whole prune rather than guess.
    func testPruneAbortsEntirelyWhenAnyBackupNameIsUnparseable() throws {
        try makeBackup(name: "20260501T010101", label: "scheduled-a", age: 3 * 86_400)
        try makeBackup(name: "20260502T010101", label: "scheduled-b", age: 2 * 86_400)
        // A provider's conflict copy of a backup directory.
        try makeBackup(name: "20260503T010101 2", label: "scheduled-c", age: 86_400)

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 1)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)
            .filter { $0.hasPrefix("2026") }
        XCTAssertEqual(remaining.count, 3, "no backup may be deleted when ordering is ambiguous")
    }

    func testPruneKeepsSameSecondBackupsInSequenceOrder() throws {
        try makeBackup(name: "20260501T010101", label: "scheduled-a", age: 3 * 86_400)
        try makeBackup(name: "20260502T010101", label: "scheduled-b", age: 2 * 86_400)
        try makeBackup(name: "20260502T010101-2", label: "scheduled-c", age: 86_400)

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 1)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)
            .filter { $0.hasPrefix("2026") }
        XCTAssertEqual(remaining, ["20260502T010101-2"], "the -2 sibling is the later write")
    }


    /// Counted as the newest, a folder dated ahead would hold its place for good and cost a real
    /// backup each time.
    func testPruneNeitherCountsNorRemovesABackupDatedAhead() throws {
        for (day, age) in [("01", 3.0), ("02", 2), ("03", 1)] {
            try makeBackup(
                name: "202605\(day)T010101", label: "scheduled-\(day)", age: age * 86_400)
        }
        try makeBackup(name: "20990101T010101", label: "scheduled-x", age: 0)
        try makeBackup(name: "20990102T010101", label: "scheduled-y", age: 0)

        nonisolated(unsafe) var lines: [String] = []
        BackupMaintenance.pruneScheduledBackups(
            profile: profile, keep: 2, now: Date(timeIntervalSince1970: 1_800_000_000),
            onLine: { lines.append($0.text) })

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path).sorted(),
            ["20260502T010101", "20260503T010101", "20990101T010101", "20990102T010101"])
        XCTAssertTrue(
            lines.contains { $0.hasPrefix("[warn] 2 backup folder(s) dated in the future") },
            "\(lines)")
    }

    /// At the limit, a folder that is no recovery point must not push out a real older backup: one
    /// that names no files, and one whose manifest is dated ahead though its name is not (a run
    /// reads the clock once for each).
    func testOnlyARecoveryPointTakesAPlaceInTheCleanUp() throws {
        let odd: [(files: Int?, made: String)] = [
            (0, "2026-05-09T01:01:01Z"), (nil, "2026-05-09T01:01:01Z"), (3, "2099-01-01T00:00:00Z"),
        ]
        for (files, made) in odd {
            let what = "\(String(describing: files)) files, made \(made)"
            for name in try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path) {
                try FileManager.default.removeItem(at: backupsRoot.appendingPathComponent(name))
            }
            for day in ["01", "02", "03"] {
                try makeBackup(name: "202605\(day)T010101", label: "scheduled-\(day)", age: 0)
            }
            try makeBackup(
                name: "20260509T010101", label: "scheduled-odd", age: 0, files: files, made: made)

            BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 2)
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path).sorted(),
                ["20260502T010101", "20260503T010101", "20260509T010101"], what)
            let points = try XCTUnwrap(BackupMaintenance.keptJamfProBackups(in: backupsRoot))
            XCTAssertEqual(
                points.map(\.url.lastPathComponent).sorted(),
                ["20260502T010101", "20260503T010101"], "the alert and the size say the same: \(what)")
        }
    }

    /// Left alone, not for good: once the places are full of newer backups it goes like any other.
    func testAnEmptyBackupGoesOnceNewerOnesFillThePlaces() throws {
        try makeBackup(name: "20260501T010101", label: "scheduled-01", age: 0, files: 0)
        for day in ["02", "03"] {
            try makeBackup(name: "202605\(day)T010101", label: "scheduled-\(day)", age: 0)
        }
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 3)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path).count, 3)
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 2)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path).sorted(),
            ["20260502T010101", "20260503T010101"])
    }

    /// The screen refuses exactly the labels the clean-up deletes by.
    func testALabelTheCleanUpWouldTakeForAScheduledOneIsRefusedOnTheScreen() throws {
        for (label, refused) in [
            ("scheduled-", true), ("scheduled-before upgrade", true), ("Scheduled-x", false),
            ("scheduled", false), ("my scheduled-x", false), ("before upgrade", false), ("", false),
        ] {
            XCTAssertEqual(BackupsView.labelRefusal(label) != nil, refused, label)
            let old = backupsRoot.appendingPathComponent("20260501T010101")
            try makeBackup(name: old.lastPathComponent, label: label, age: 0)
            try makeBackup(name: "20260601T010101", label: "scheduled-20260601", age: 0)
            BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 1)
            XCTAssertEqual(FileManager.default.fileExists(atPath: old.path), !refused, label)
            try FileManager.default.removeItem(at: backupsRoot)
        }
        XCTAssertNotNil(BackupsView.labelRefusal("  scheduled-x "), "a run trims it as well")
    }

    /// Run History has no record of a backup made with New Backup, so no line sends a person
    /// there for it.
    func testTheLatestBackupsLinesNameRunHistoryOnlyWhereItHasTheRun() throws {
        for (label, isRecorded) in [
            ("scheduled-20260601", true), ("before upgrade", false), ("", false),
        ] {
            var latest = BackupRecord(
                name: "20260601T010101", label: label, created: Date(), sizeBytes: 1,
                fileCount: 1, url: backupsRoot)
            XCTAssertNil(latest.missingProNote, label)
            XCTAssertFalse(latest.hasProtectErrorInRunHistory, label)

            latest.protect = BackupProductResult(state: .partial, exitCode: 7)
            XCTAssertEqual(latest.hasProtectErrorInRunHistory, isRecorded, label)
            latest.protect = BackupProductResult(state: .ok, exitCode: 0)
            XCTAssertFalse(latest.hasProtectErrorInRunHistory, label)

            latest.proSkipped = true
            let skipped = try XCTUnwrap(latest.missingProNote)
            XCTAssertEqual(skipped.contains("Run History"), isRecorded, skipped)
            XCTAssertEqual(skipped.contains("manifest.json"), !isRecorded, skipped)
            latest.noJamfPro = true
            XCTAssertNil(latest.missingProNote, "a Jamf School workspace has no such part")

            latest.proFailed = true
            let failed = try XCTUnwrap(latest.missingProNote)
            XCTAssertEqual(failed.contains("Run History"), isRecorded, failed)
            XCTAssertEqual(failed.contains("Backup output"), !isRecorded, failed)
        }
    }

    /// The screen asks the record above, and its error line has no button at all.
    func testTheScreenOffersRunHistoryByWhatTheBackupSays() throws {
        let view = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/BackupsView.swift"),
            encoding: .utf8)
        XCTAssertEqual(
            view.components(separatedBy: "\n").filter { $0.contains("runHistoryAction") }
                .map { $0.trimmingCharacters(in: .whitespaces) },
            ["action: latest.isInRunHistory ? runHistoryAction : nil",
             "action: latestBackup?.hasProtectErrorInRunHistory == true ? runHistoryAction : nil",
             "private var runHistoryAction: InlineBannerAction {"])
        XCTAssertTrue(view.contains("BackupNameCell(backup: backup, notes: backup.rowNotes)"))
    }

    /// The refusal comes before anything of the run, and the label it judges is the one passed on.
    func testNewBackupStartsNoRunForARefusedLabel() throws {
        let view = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/BackupsView.swift"),
            encoding: .utf8)
        let run = try XCTUnwrap(view.components(separatedBy: "private func runBackup() {").last)
        let refusal = try XCTUnwrap(run.range(of: "if let refusal = Self.labelRefusal(label) {"))
        let start = try XCTUnwrap(run.range(of: "isRunningBackup = true"))
        XCTAssertLessThan(refusal.lowerBound, start.lowerBound)
        XCTAssertTrue(run[refusal.upperBound..<start.lowerBound].contains("return"))
        XCTAssertTrue(run.contains("label: label.isEmpty ? nil : label"))
    }

    /// The Backups screen's "latest", and what Diff compares with, is the first of the list.
    func testOnlyAFinishedCurrentBackupIsListedFirst() throws {
        func folder(_ name: String, _ manifest: String?) throws {
            let url = backupsRoot.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appendingPathComponent("scripts.yaml"))
            guard let manifest else { return }
            try Data(manifest.utf8).write(to: url.appendingPathComponent("manifest.json"))
        }
        try folder("20260501T010101", #"{"file_count":1}"#)
        try folder("20260502T010101", #"{"file_count":0}"#)
        try folder("20260601T010101", nil)
        try folder("20260602T010101", #"{"file_count":-1}"#)
        try folder("20990101T010101", #"{"file_count":1}"#)
        XCTAssertEqual(
            BackupLibrary().list(profile: profile, now: Date(timeIntervalSince1970: 1_800_000_000))
                .map(\.name),
            ["20260502T010101", "20260501T010101",
             "20990101T010101", "20260602T010101", "20260601T010101"])

        // By this Mac's own clock too, as the screen asks: the tile, Diff and the table agree.
        let listed = BackupLibrary().list(profile: profile)
        XCTAssertEqual(
            listed.filter(\.isCurrent).map(\.name), ["20260502T010101", "20260501T010101"])
        XCTAssertEqual(BackupRecord.latest(of: listed)?.name, "20260502T010101")
        XCTAssertEqual(BackupRecord.diffTarget(of: listed)?.name, "20260501T010101")
        let odd = listed.filter { !$0.isCurrent }
        XCTAssertNil(BackupRecord.latest(of: odd), "none is finished and current")
        XCTAssertNil(BackupRecord.diffTarget(of: odd))
        // Its row and what VoiceOver says of it give the reason.
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0.notCurrentNote) }),
            ["20260502T010101": nil, "20260501T010101": nil,
             "20990101T010101": "Dated in the future", "20260602T010101": "Not finished",
             "20260601T010101": "Not finished"])
        // A manifest that is there and does not read says nothing about how the run ended.
        try folder("20260603T010101", "{")
        let unread = BackupLibrary().list(profile: profile).first { $0.name == "20260603T010101" }
        XCTAssertEqual(unread?.notCurrentNote, "Its record file could not be read")
        // Why it sorts last does not stand for what became of its Jamf Pro part.
        var row = try XCTUnwrap(unread)
        XCTAssertEqual(row.rowNotes, ["Its record file could not be read"])
        row.proSkipped = true
        XCTAssertEqual(
            row.rowNotes, ["Its record file could not be read", "Jamf Pro part skipped"])
        row.noJamfPro = true
        XCTAssertEqual(row.rowNotes, ["Its record file could not be read"], "it never had one")
        row.proFailed = true
        row.notCurrent = nil
        XCTAssertEqual(row.rowNotes, ["Jamf Pro part failed: Jamf Protect only"])
        XCTAssertEqual(
            unread?.accessibilityLabel.contains(", its record file could not be read"), true)
        XCTAssertEqual(
            listed.map { $0.accessibilityLabel.contains(", not finished") }.filter { $0 }.count, 2)
        XCTAssertEqual(
            listed.map { $0.accessibilityLabel.contains(", dated in the future") }
                .filter { $0 }.count, 1)
        for order in [SortOrder.reverse, .forward] {
            let shown = TableSort.sorted(
                listed, by: .init(column: "created", order: order),
                value: BackupsView.sortValue)
            XCTAssertEqual(
                Set(shown.suffix(3).map(\.name)), Set(odd.map(\.name)), "last either way")
        }
    }

    func testADateIsAheadOnlyPastTomorrow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(BackupMaintenance.isDatedAhead(now.addingTimeInterval(86_400), now: now))
        XCTAssertTrue(BackupMaintenance.isDatedAhead(now.addingTimeInterval(86_401), now: now))
    }

    func testPruneKeepsNewestScheduledAndAllManualBackups() throws {
        // 4 scheduled (oldest..newest) + 1 manual, keep 2 scheduled.
        try makeBackup(name: "20260501T010101", label: "scheduled-20260501", age: 4 * 86_400)
        try makeBackup(name: "20260502T010101", label: "scheduled-20260502", age: 3 * 86_400)
        try makeBackup(name: "20260503T010101", label: "scheduled-20260503", age: 2 * 86_400)
        try makeBackup(name: "20260504T010101", label: "scheduled-20260504", age: 1 * 86_400)
        try makeBackup(name: "20260430T010101", label: "pre-migration-keeper", age: 30 * 86_400)

        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 2)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path).sorted()
        XCTAssertTrue(remaining.contains("20260504T010101"), "newest scheduled kept")
        XCTAssertTrue(remaining.contains("20260503T010101"), "second-newest scheduled kept")
        XCTAssertFalse(remaining.contains("20260502T010101"), "older scheduled pruned")
        XCTAssertFalse(remaining.contains("20260501T010101"), "oldest scheduled pruned")
        XCTAssertTrue(
            remaining.contains("20260430T010101"),
            "manual backups are never pruned regardless of age"
        )
    }

    func testPruneNoOpsUnderKeepCount() throws {
        try makeBackup(name: "20260504T010101", label: "scheduled-20260504", age: 86_400)
        BackupMaintenance.pruneScheduledBackups(profile: profile, keep: 10)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path)
        XCTAssertEqual(remaining.count, 1)
    }

    // MARK: - Stale staging cleanup

    func testCleanStaleTempDirsRemovesOnlyOldStagingDirs() throws {
        // Old abandoned staging dir (the production case).
        let oldTemp = backupsRoot.appendingPathComponent(".tmp-OLD123", isDirectory: true)
        try FileManager.default.createDirectory(at: oldTemp, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3 * 86_400)], ofItemAtPath: oldTemp.path
        )
        // In-flight staging dir (a backup running right now).
        let freshTemp = backupsRoot.appendingPathComponent(".tmp-FRESH456", isDirectory: true)
        try FileManager.default.createDirectory(at: freshTemp, withIntermediateDirectories: true)
        // A real backup (never touched).
        try makeBackup(name: "20260504T010101", label: "scheduled-20260504", age: 5 * 86_400)

        let removed = BackupMaintenance.cleanStaleTempDirs(profile: profile)

        XCTAssertEqual(removed, [".tmp-OLD123"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshTemp.path),
                      "in-flight staging dirs are left alone")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: backupsRoot.appendingPathComponent("20260504T010101").path
        ))
    }

    func testCleanStaleTempDirsNoOpsForMissingWorkspace() {
        XCTAssertEqual(
            BackupMaintenance.cleanStaleTempDirs(profile: "no-such-profile-xyz"), []
        )
    }

    func testDateStampFormat() {
        let stamp = BackupMaintenance.dateStamp(now: Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(stamp.count, 8)
        XCTAssertTrue(stamp.allSatisfy(\.isNumber))
    }

    // MARK: - Post-success housekeeping (CLI/headless parity)

    /// `performPostSuccessHousekeeping` must prune scheduled backups beyond
    /// `keep` AND sweep abandoned `.tmp-*` dirs in a single call — the same
    /// operations `HeadlessRun.swift` and `UtilityCommands` both delegate to this helper.
    func testPerformPostSuccessHousekeepingPrunesAndSweeps() throws {
        // Two scheduled backups where keep=1 → oldest pruned.
        try makeBackup(name: "20260501T010101", label: "scheduled-20260501", age: 2 * 86_400)
        try makeBackup(name: "20260502T010101", label: "scheduled-20260502", age: 1 * 86_400)

        // Stale staging dir (>24 h old) — should be swept.
        let staleTemp = backupsRoot.appendingPathComponent(".tmp-STALE001", isDirectory: true)
        try FileManager.default.createDirectory(at: staleTemp, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -2 * 86_400)], ofItemAtPath: staleTemp.path
        )

        // Dated ahead of this Mac's clock, which nothing here passes in: it takes no real one's
        // place.
        try makeBackup(name: "20990101T010101", label: "scheduled-x", age: 0)

        BackupMaintenance.performPostSuccessHousekeeping(
            profile: profile, justFinished: nil, keep: 1)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: backupsRoot.path).sorted()
        XCTAssertTrue(remaining.contains("20260502T010101"), "newest scheduled backup kept")
        XCTAssertTrue(remaining.contains("20990101T010101"), "not counted and not removed")
        XCTAssertFalse(remaining.contains("20260501T010101"), "older scheduled backup pruned")
        XCTAssertFalse(
            remaining.contains(".tmp-STALE001"),
            "stale staging dir swept by housekeeping"
        )
    }
}
