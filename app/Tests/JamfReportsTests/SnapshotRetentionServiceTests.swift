import XCTest
@testable import JamfReports

/// v2.2.0 admin-controlled snapshot retention. The core `sweep` is exercised
/// with explicit temp dirs; the once-per-day wiring is not.
final class SnapshotRetentionServiceTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Retention ranks and ages a snapshot by the stamp in its name, so the stamp is made from
    /// `ageDays`; the mtime is set to match unless a test passes its own.
    @discardableResult
    private func writeSnapshot(kind: String, ageDays: Double, ext: String = "json",
                               modifiedDaysAgo: Double? = nil) throws -> URL {
        let dir = root.appendingPathComponent("jamf-cli-data/\(kind)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Self.stampFormatter.string(from: Date(timeIntervalSinceNow: -ageDays * 86_400))
        let url = dir.appendingPathComponent("\(kind)_\(stamp).\(ext)")
        try "[]".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -(modifiedDaysAgo ?? ageDays) * 86_400)],
            ofItemAtPath: url.path
        )
        return url
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private var dataDir: URL { root.appendingPathComponent("jamf-cli-data", isDirectory: true) }
    private var archiveRoot: URL { root.appendingPathComponent("_archive", isDirectory: true) }

    private func policy(mode: SnapshotRetentionService.Mode = .archive,
                        keepDays: Int = 30, keepCount: Int = 0,
                        includeSummaries: Bool = false) -> SnapshotRetentionService.Policy {
        .init(enabled: true, mode: mode, keepDays: keepDays,
              keepCount: keepCount, includeSummaries: includeSummaries)
    }

    // MARK: - Linked kind folder

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ text: String) { lock.lock(); stored.append(text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    /// A peer-planted `<data>/<kind>` link is not swept (retention would move or delete in its
    /// target) and is named once; the real folders beside it are swept as usual.
    func testALinkedKindFolderIsNeitherSweptNorWarnedMoreThanOnce() throws {
        let now = Date(timeIntervalSince1970: 1_780_272_000)
        let oldName = "computers_20250101T000000.json"
        let real = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try "[]".write(to: real.appendingPathComponent(oldName), atomically: true, encoding: .utf8)

        let target = root.appendingPathComponent("elsewhere/policy-status", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let targetFile = target.appendingPathComponent("policy-status_20250101T000000.json")
        try "[]".write(to: targetFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: dataDir.appendingPathComponent("policy-status"), withDestinationURL: target)

        let lines = Lines()
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(), now: now, onLine: { lines.add($0.text) })

        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.appendingPathComponent(oldName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFile.path),
                      "the link's target must not be swept")
        XCTAssertEqual(lines.all.filter { $0.contains("policy-status") && $0.contains("link") }.count, 1)
    }

    // MARK: - Default off

    func testDisabledPolicyIsNoOp() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let pol = SnapshotRetentionService.policy(from: nil)  // disabled
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot, policy: pol
        )
        XCTAssertEqual(acted, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "nothing removed when disabled")
    }

    // MARK: - Archive mode

    /// A same-named file already in the archive is never overwritten: both are kept.
    func testArchiveKeepsAnAlreadyArchivedFileOfTheSameName() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let archived = archiveRoot
            .appendingPathComponent("jamf-cli-data/computers/\(old.lastPathComponent)")
        try FileManager.default.createDirectory(
            at: archived.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "earlier".write(to: archived, atomically: true, encoding: .utf8)
        _ = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 365))
        XCTAssertEqual(try String(contentsOf: archived, encoding: .utf8), "earlier")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        let names = try FileManager.default.contentsOfDirectory(
            atPath: archived.deletingLastPathComponent().path)
        XCTAssertEqual(names.count, 2, "the moved file sits beside the earlier one")
    }

    /// Archive folders inside the workspace are owner-only; an archive folder outside it, which
    /// other people may read, keeps the default mode, as report outputs do.
    func testArchiveFoldersAreOwnerOnlyOnlyInsideTheWorkspace() throws {
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        _ = try writeSnapshot(kind: "computers", ageDays: 400)
        _ = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot, workspace: root,
            policy: policy(mode: .archive, keepDays: 365))
        XCTAssertEqual(try mode(archiveRoot.appendingPathComponent("jamf-cli-data/computers")),
                       0o700)

        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-shared-archive-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        _ = try writeSnapshot(kind: "policies", ageDays: 400)
        _ = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: outside, workspace: root,
            policy: policy(mode: .archive, keepDays: 365))
        XCTAssertEqual(try mode(outside.appendingPathComponent("jamf-cli-data/policies")),
                       0o755, "an outside archive keeps the default mode")
    }

    /// With `name` and `-2` through `-100` taken, the source stays and one warning names it.
    func testArchiveLeavesTheSourceWhenNoNumberedNameIsFree() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let dir = archiveRoot.appendingPathComponent("jamf-cli-data/computers")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = old.deletingPathExtension().lastPathComponent
        try "x".write(to: dir.appendingPathComponent(old.lastPathComponent),
                      atomically: true, encoding: .utf8)
        for n in 2...100 {
            try "x".write(to: dir.appendingPathComponent("\(base)-\(n).json"),
                          atomically: true, encoding: .utf8)
        }
        let lines = RetentionLineCollector()
        _ = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 365),
            onLine: { lines.append($0.text) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "source stays")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 100)
        XCTAssertEqual(lines.texts.filter { $0.contains("no free archive name") }.count, 1)
    }

    /// A dangling link at the archive name is an entry: it is neither followed nor replaced.
    func testArchiveNeitherFollowsNorReplacesADanglingLinkAtTheName() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let dir = archiveRoot.appendingPathComponent("jamf-cli-data/computers")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let link = dir.appendingPathComponent(old.lastPathComponent)
        let target = root.appendingPathComponent("elsewhere.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        _ = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 365))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path),
                       target.path, "the link is still there")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "not followed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "moved aside it")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2)
    }

    /// An archive folder that is the snapshot's own folder moves nothing and warns once.
    func testArchiveFolderEqualToTheSourceLeavesTheFileInPlace() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let lines = RetentionLineCollector()
        _ = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: root,
            policy: policy(mode: .archive, keepDays: 365),
            onLine: { lines.append($0.text) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(lines.texts.filter { $0.contains("is the folder") }.count, 1,
                       "\(lines.texts)")
    }

    /// One folder is judged by device and inode: a link to it matches, a folder that is not
    /// there yet and a different folder do not.
    func testIsSameFolderComparesTheFolderNotItsSpelling() throws {
        let fm = FileManager.default
        let a = root.appendingPathComponent("same-a", isDirectory: true)
        let b = root.appendingPathComponent("same-b", isDirectory: true)
        let link = root.appendingPathComponent("same-link")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        XCTAssertTrue(ReportEngine.isSameFolder(a, link))
        XCTAssertFalse(ReportEngine.isSameFolder(a, b))
        let missing = root.appendingPathComponent("not-there")
        XCTAssertFalse(ReportEngine.isSameFolder(a, missing))
        XCTAssertFalse(ReportEngine.isSameFolder(missing, missing), "judged by identity, not text")
    }

    /// A file name from the snapshot folder is shown through displayText in a warning.
    func testRetentionWarningNamesGoThroughDisplayText() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let dir = archiveRoot.appendingPathComponent("jamf-cli-data/computers")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = old.deletingPathExtension().lastPathComponent
        try "x".write(to: dir.appendingPathComponent(old.lastPathComponent),
                      atomically: true, encoding: .utf8)
        for n in 2...100 {
            try "x".write(to: dir.appendingPathComponent("\(base)-\(n).json"),
                          atomically: true, encoding: .utf8)
        }
        let lines = RetentionLineCollector()
        _ = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 365), onLine: { lines.append($0.text) })
        XCTAssertTrue(lines.texts.contains {
            $0.contains(ConfigSchema.displayText(old.lastPathComponent))
        })
    }

    func testArchiveMovesOldFilesPreservingKind() throws {
        let old = try writeSnapshot(kind: "computers", ageDays: 400)
        let fresh = try writeSnapshot(kind: "computers", ageDays: 1)
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 365)
        )
        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "old moved out")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path), "fresh kept")
        let archived = archiveRoot
            .appendingPathComponent("jamf-cli-data/computers/\(old.lastPathComponent)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archived.path), "old now in archive")
    }

    func testDeleteModeRemovesOldFiles() throws {
        let old = try writeSnapshot(kind: "policies", ageDays: 400)
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 365)
        )
        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: archiveRoot.path),
            "delete mode does not create an archive"
        )
    }

    // MARK: - Keep rules

    func testKeepCountProtectsNewestRegardlessOfAge() throws {
        // All three are old; keepCount 2 protects the two newest.
        let newest = try writeSnapshot(kind: "ea-results", ageDays: 100)
        try writeSnapshot(kind: "ea-results", ageDays: 200)
        try writeSnapshot(kind: "ea-results", ageDays: 300)
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, keepCount: 2)
        )
        XCTAssertEqual(acted, 1, "only the single oldest beyond the 2-newest floor")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newest.path), "newest kept")
    }

    func testAgeHorizonKeepsRecentFiles() throws {
        let recent = try writeSnapshot(kind: "computers", ageDays: 10)
        try writeSnapshot(kind: "computers", ageDays: 100)
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30)
        )
        XCTAssertEqual(acted, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
    }

    // MARK: - Ordered by the stamp in the name, not the mtime

    /// A sync provider restamps mtime on download, so old files it just fetched look newest.
    func testKeepCountRanksByTheNameStampNotTheMtime() throws {
        let newer = try writeSnapshot(kind: "computers", ageDays: 5, modifiedDaysAgo: 300)
        let older = try writeSnapshot(kind: "computers", ageDays: 200, modifiedDaysAgo: 0)
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 0, keepCount: 1)
        )
        XCTAssertEqual(acted, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer.path), "newest-stamped kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: older.path))
    }

    func testAgeHorizonUsesTheNameStampNotTheMtime() throws {
        let stale = try writeSnapshot(kind: "computers", ageDays: 200, modifiedDaysAgo: 0)
        let fresh = try writeSnapshot(kind: "policies", ageDays: 2, modifiedDaysAgo: 300)
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30)
        )
        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testSummariesAreAgedByTheDateInTheirName() throws {
        let summariesDir = root.appendingPathComponent("snapshots/summaries", isDirectory: true)
        func summary(daysAgo: Double, modifiedDaysAgo: Double) throws -> URL {
            let date = Date(timeIntervalSinceNow: -daysAgo * 86_400)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            let url = summariesDir
                .appendingPathComponent("summary_\(formatter.string(from: date)).json")
            try writeFile(url, ageDays: modifiedDaysAgo)
            return url
        }
        let recent = try summary(daysAgo: 2, modifiedDaysAgo: 400)
        let old = try summary(daysAgo: 400, modifiedDaysAgo: 0)

        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: summariesDir, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, includeSummaries: true))

        XCTAssertEqual(acted, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    /// `summary_2026-13-45.json` matches the canonical pattern but is no date, so its mtime
    /// ages it.
    func testASummaryWithAnInvalidDateInItsNameIsAgedByItsMtime() throws {
        let summariesDir = root.appendingPathComponent("snapshots/summaries", isDirectory: true)
        let stale = summariesDir.appendingPathComponent("summary_2026-13-45.json")
        let fresh = summariesDir.appendingPathComponent("summary_2026-02-31.json")
        try writeFile(stale, ageDays: 400)
        try writeFile(fresh, ageDays: 1)

        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: summariesDir, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, includeSummaries: true))

        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    // MARK: - Skip-list

    func testNonSnapshotSubdirsAndArchiveNeverSwept() throws {
        // state + sofa hold old files but must never be touched.
        let stateFile = root.appendingPathComponent("jamf-cli-data/state/overview.last")
        let sofaFile = root.appendingPathComponent("jamf-cli-data/sofa/macos.json")
        for url in [stateFile, sofaFile] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "x".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -400 * 86_400)], ofItemAtPath: url.path)
        }
        // A `_`-prefixed dir (e.g. a stray archive) is also skipped.
        let underscoreFile = root.appendingPathComponent("jamf-cli-data/_archive/old.json")
        try FileManager.default.createDirectory(
            at: underscoreFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: underscoreFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -400 * 86_400)], ofItemAtPath: underscoreFile.path)

        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30)
        )
        XCTAssertEqual(acted, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sofaFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: underscoreFile.path))
    }

    // MARK: - manifest.json is never a retention candidate

    /// manifest.json is written last (hence always the newest file in its kind
    /// dir). If it counted as a snapshot it would occupy a keep_count slot and
    /// could itself be archived/deleted, ahead of a real (older) snapshot.
    func testManifestJSONNeverCountsAsSnapshot() throws {
        let snapshots = try [3.0, 2, 1].map { try writeSnapshot(kind: "ea-results", ageDays: $0) }
        let manifest = dataDir.appendingPathComponent("ea-results/manifest.json")
        try "{}".write(to: manifest, atomically: true, encoding: .utf8)

        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, keepCount: 3)
        )
        XCTAssertEqual(acted, 0, "keep_count 3 protects all 3 real snapshots")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifest.path),
                      "manifest.json must never be deleted by retention")
        for url in snapshots {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
    }

    // MARK: - Summaries

    func testSummariesUntouchedUnlessIncluded() throws {
        let summariesDir = root.appendingPathComponent("snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        let oldSummary = summariesDir.appendingPathComponent("summary_2024-01-01.json")
        try "{}".write(to: oldSummary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -400 * 86_400)], ofItemAtPath: oldSummary.path)

        // include_summaries default false → not passed → untouched.
        _ = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldSummary.path))

        // include_summaries true → summariesDir passed → swept.
        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: summariesDir, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, includeSummaries: true))
        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldSummary.path))
    }

    // MARK: - Only canonical snapshot files are candidates

    private func writeFile(_ url: URL, ageDays: Double) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -ageDays * 86_400)],
            ofItemAtPath: url.path)
    }

    /// A peer-edited `jamf_cli.data_dir` can point at a folder of personal files.
    func testOnlyStampedSnapshotsMoveFromADataDirHoldingOtherFiles() throws {
        let snapshot = try writeSnapshot(kind: "computers", ageDays: 400)
        let dashboard = try writeSnapshot(kind: "dashboard", ageDays: 400, ext: "html")
        let kindDir = dataDir.appendingPathComponent("computers")
        let others = ["notes.docx", "photo.png", "report_20240101T000000.pdf",
                      "computers_20240101T000000 2.json", "manifest.json"]
            .map { kindDir.appendingPathComponent($0) }
        for url in others { try writeFile(url, ageDays: 400) }

        let result = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 30))

        XCTAssertEqual(result.acted, 2)
        XCTAssertEqual(result.failed, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dashboard.path))
        for url in others {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                          "\(url.lastPathComponent) is not a snapshot and must stay")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveRoot
            .appendingPathComponent("jamf-cli-data/computers/\(snapshot.lastPathComponent)").path))
    }

    /// Files that are not snapshots must not take a keep_count slot either.
    func testNonSnapshotFilesDoNotCountTowardKeepCount() throws {
        try writeSnapshot(kind: "computers", ageDays: 400)
        let newer = try writeSnapshot(kind: "computers", ageDays: 399)
        try writeFile(dataDir.appendingPathComponent("computers/notes.docx"), ageDays: 1)

        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, keepCount: 1))

        XCTAssertEqual(acted, 1, "notes.docx is no snapshot, so it takes no keep_count slot")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer.path))
    }

    func testOnlyCanonicalSummariesAreSwept() throws {
        let summariesDir = root.appendingPathComponent("snapshots/summaries", isDirectory: true)
        let summary = summariesDir.appendingPathComponent("summary_2024-01-01.json")
        let others = ["notes.docx", "summary_2024-01-01 2.json", "summary_20240101T000000.json"]
            .map { summariesDir.appendingPathComponent($0) }
        try writeFile(summary, ageDays: 400)
        for url in others { try writeFile(url, ageDays: 400) }

        let acted = SnapshotRetentionService.sweep(
            dataDir: dataDir, summariesDir: summariesDir, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30, includeSummaries: true))

        XCTAssertEqual(acted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: summary.path))
        for url in others {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path),
                          "\(url.lastPathComponent) is not a summary and must stay")
        }
    }

    // MARK: - Policy mapping

    func testPolicyMappingDefaultsAndOverrides() throws {
        XCTAssertFalse(SnapshotRetentionService.policy(from: nil).enabled)
        let json = #"{"enabled":true,"mode":"delete","snapshot_keep_days":90,"snapshot_keep_count":5}"#
        let cfg = try JSONDecoder().decode(RetentionConfig.self, from: Data(json.utf8))
        let pol = SnapshotRetentionService.policy(from: cfg)
        XCTAssertTrue(pol.enabled)
        XCTAssertEqual(pol.mode, .delete)
        XCTAssertEqual(pol.keepDays, 90)
        XCTAssertEqual(pol.keepCount, 5)
        XCTAssertTrue(pol.isActive)
    }

    // MARK: - SweepWithResult failure tracking

    /// `sweepWithResult` returns acted=1, failed=0 on a clean archive.
    func testSweepWithResult_cleanSweepReturnsZeroFailed() throws {
        try writeSnapshot(kind: "computers", ageDays: 400)
        try writeSnapshot(kind: "computers", ageDays: 1)
        let result = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .archive, keepDays: 365)
        )
        XCTAssertEqual(result.acted, 1)
        XCTAssertEqual(result.failed, 0)
    }

    /// `sweepWithResult` returns acted=0, failed=0 when no files are due.
    func testSweepWithResult_nothingDueIsAllZero() throws {
        try writeSnapshot(kind: "computers", ageDays: 5)
        let result = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 365)
        )
        XCTAssertEqual(result.acted, 0)
        XCTAssertEqual(result.failed, 0)
    }

    // MARK: - Marker stamping conditioned on clean sweep

    /// `sweep` (the public API) still returns acted count and archive works correctly
    /// regardless of the marker logic — the existing archive/delete tests above cover this.
    /// These tests verify the `sweepWithResult` result struct propagates correctly
    /// through the failure-count channel.

    /// When a delete fails (file made read-only), sweepWithResult reports failed > 0.
    func testSweepWithResult_deleteFailureIsCountedInFailed() throws {
        let oldFile = try writeSnapshot(kind: "computers", ageDays: 400)
        // Make the file's parent directory read-only so the delete cannot succeed.
        let dir = oldFile.deletingLastPathComponent()
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o555))], ofItemAtPath: dir.path
        )
        defer {
            // Restore permissions so tearDown can clean up.
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: dir.path
            )
        }
        let result = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30)
        )
        XCTAssertEqual(result.acted, 0)
        XCTAssertGreaterThan(result.failed, 0, "permission-denied delete must be counted as a failure")
    }

    /// Failure messages are routed through `onLine` so run logs surface them.
    func testActFailureIsEmittedThroughOnLine() throws {
        let oldFile = try writeSnapshot(kind: "computers", ageDays: 400)
        let dir = oldFile.deletingLastPathComponent()
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o555))], ofItemAtPath: dir.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: dir.path
            )
        }

        let collector = RetentionLineCollector()
        _ = SnapshotRetentionService.sweepWithResult(
            dataDir: dataDir, summariesDir: nil, archiveRoot: archiveRoot,
            policy: policy(mode: .delete, keepDays: 30),
            onLine: { line in collector.append(line.text) }
        )
        let lines = collector.texts
        XCTAssertTrue(
            lines.contains { $0.contains("[warn]") && $0.contains("retention") },
            "a failure through onLine must contain [warn] and 'retention': got \(lines)"
        )
    }
}

/// Thread-safe collector for streamed log-line text. The `onLine` closure is
/// `@Sendable`, so a plainly captured `var` is not allowed under Swift 6.
private final class RetentionLineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _texts: [String] = []

    func append(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        _texts.append(text)
    }

    var texts: [String] {
        lock.lock(); defer { lock.unlock() }
        return _texts
    }
}
