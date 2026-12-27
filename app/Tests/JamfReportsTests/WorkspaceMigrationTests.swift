import XCTest
@testable import JamfReports

/// MFS-2 — `WorkspaceMigration` tests.
///
/// Asserts the one-shot Spotlight + permissions backfill walks every valid
/// profile directory under `JRC_TEST_WORKSPACES_ROOT`, drops
/// `.metadata_never_index` where missing, tightens permissions to 0600/0700,
/// and is gated by a per-version `UserDefaults` sentinel.
@MainActor
final class WorkspaceMigrationTests: XCTestCase {

    private nonisolated(unsafe) var tempRoot: URL!
    private nonisolated(unsafe) var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", tempRoot.path, 1)

        defaults = InMemoryDefaults(suiteName: "JRC.WorkspaceMigrationTests.\(UUID().uuidString)")
        XCTAssertNotNil(defaults)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let tempRoot { try? FileManager.default.removeItem(at: tempRoot) }
    }

    // MARK: - Mixed-mode workspace gets walked + marker dropped

    func test_run_walksMixedModeWorkspaceTo0600() throws {
        // Two profiles under the (test-only) workspaces root with mixed-mode
        // artifacts and no `.metadata_never_index` markers.
        try makeProfile(
            name: "alpha",
            files: [
                "Generated Reports/report1.xlsx": 0o644,
                "jamf-cli-data/security/2026-04-29.json": 0o644,
                "snapshots/computers_2026-04-30.csv": 0o600,
            ],
            includeMarker: false
        )
        try makeProfile(
            name: "beta",
            files: [
                "Generated Reports/report2.xlsx": 0o644,
            ],
            includeMarker: true   // already has the marker — must not be re-written
        )

        WorkspaceMigration.run(defaults: defaults)

        XCTAssertEqual(try mode(of: profilePath("alpha", "Generated Reports/report1.xlsx")), 0o600)
        XCTAssertEqual(try mode(of: profilePath("alpha", "jamf-cli-data/security/2026-04-29.json")), 0o600)
        XCTAssertEqual(try mode(of: profilePath("alpha", "snapshots/computers_2026-04-30.csv")), 0o600)
        XCTAssertEqual(try mode(of: profilePath("beta", "Generated Reports/report2.xlsx")), 0o600)

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: profilePath("alpha", ".metadata_never_index").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: profilePath("beta", ".metadata_never_index").path
        ))
    }

    // MARK: - Only workspaces are swept

    /// Capitals are valid profile names, so a folder named like one is no longer
    /// proof it is a workspace: a shared root can hold an "Archive" beside them.
    func test_run_sweepsCapitalisedWorkspaceButNotOtherFolders() throws {
        try makeProfile(name: "Acme-Dev", files: ["x.json": 0o644], includeMarker: false)
        let archive = tempRoot.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let kept = archive.appendingPathComponent("notes.txt")
        try Data("n".utf8).write(to: kept)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: kept.path
        )

        let result = WorkspaceMigration.run(defaults: defaults)

        XCTAssertEqual(result.profiles.map(\.profile), ["Acme-Dev"])
        XCTAssertEqual(try mode(of: profilePath("Acme-Dev", "x.json")), 0o600)
        XCTAssertEqual(try mode(of: kept), 0o644, "a folder without config.yaml is not a workspace")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: archive.appendingPathComponent(".metadata_never_index").path
        ))
    }

    /// `lstat` failing with EACCES is no proof of a config.yaml: the folder is left at its mode
    /// and its contents alone, where the sweep would make it 0700 and tighten what is inside.
    /// The control workspace beside it must be swept, so a run that did nothing cannot pass, the
    /// run names the folder it skipped, and the sweep stays unfinished: stamping it would keep
    /// the folder's own sweep from ever running once access returns.
    func test_run_doesNotSweepAFolderItCannotSearch() throws {
        try makeProfile(name: "Control-Ws", files: ["x.json": 0o644], includeMarker: false)
        let unrelated = tempRoot.appendingPathComponent("Unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        let kept = unrelated.appendingPathComponent("notes.txt")
        try Data("n".utf8).write(to: kept)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: kept.path)
        chmod(unrelated.path, 0o600)
        defer { chmod(unrelated.path, 0o700) }
        guard access(kept.path, F_OK) != 0 else { throw XCTSkip("runs as a user that can search it") }

        let result = WorkspaceMigration.run(defaults: defaults)

        XCTAssertEqual(result.profiles, [.init(profile: "Control-Ws", succeeded: true)])
        XCTAssertEqual(result.skippedProfiles, ["Unrelated"])
        XCTAssertFalse(result.allSucceeded, "a folder that was not searched leaves the sweep open")
        XCTAssertEqual(try mode(of: profilePath("Control-Ws", "x.json")), 0o600)
        XCTAssertEqual(try mode(of: unrelated), 0o600)
        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1")
        XCTAssertNil(defaults.string(forKey: WorkspaceMigration.sentinelKey), "not stamped")
        chmod(unrelated.path, 0o700)
        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1")
        XCTAssertEqual(
            defaults.string(forKey: WorkspaceMigration.sentinelKey), "test-v1",
            "stamped once the folder can be searched")
        XCTAssertEqual(try mode(of: unrelated), 0o700)
        XCTAssertEqual(try mode(of: kept), 0o644)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: unrelated.appendingPathComponent(".metadata_never_index").path))
    }

    /// A lookup that fails for a reason a retry may pass is no absence: the folder is not swept,
    /// the run fails on it so the sentinel stays unset, and the control beside it is still swept.
    /// A directory listing cannot produce such an error, so the lookup is passed in.
    func test_run_aFolderWhoseLookupFailedIsNotSweptAndFailsTheRun() throws {
        try makeProfile(name: "Control-Ws", files: ["x.json": 0o644], includeMarker: false)
        try makeProfile(name: "Flaky", files: ["y.json": 0o644], includeMarker: false)

        let result = WorkspaceMigration.run(defaults: defaults) { url in
            url.deletingLastPathComponent().lastPathComponent == "Flaky"
                ? .failed(EIO) : ConfigLoader.lookup(url)
        }

        XCTAssertFalse(result.allSucceeded)
        XCTAssertEqual(result.failedProfiles, ["Flaky"])
        XCTAssertTrue(result.profiles.contains(.init(profile: "Control-Ws", succeeded: true)))
        XCTAssertEqual(try mode(of: profilePath("Control-Ws", "x.json")), 0o600)
        XCTAssertEqual(try mode(of: profilePath("Flaky", "y.json")), 0o644)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: profilePath("Flaky", ".metadata_never_index").path))
    }

    /// A workspaces folder that cannot be listed is no empty one: the run fails, so the
    /// sentinel stays unset, and the same folder swept after it is readable again stamps it.
    func test_runIfNeeded_aRootThatCannotBeListedLeavesTheSentinelUnset() throws {
        try makeProfile(name: "alpha", files: ["doc.json": 0o644], includeMarker: false)
        chmod(tempRoot.path, 0o000)
        defer { chmod(tempRoot.path, 0o700) }
        guard (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path)) == nil else {
            throw XCTSkip("runs as a user that can list it")
        }

        XCTAssertFalse(WorkspaceMigration.run(defaults: defaults).allSucceeded)
        XCTAssertTrue(WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1"))
        XCTAssertNil(defaults.string(forKey: WorkspaceMigration.sentinelKey))

        chmod(tempRoot.path, 0o700)
        XCTAssertTrue(WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1"))
        XCTAssertEqual(defaults.string(forKey: WorkspaceMigration.sentinelKey), "test-v1")
        XCTAssertEqual(
            try mode(of: profilePath("alpha", "doc.json")), 0o600, "the control was swept")
    }

    /// A root that is a file cannot be listed either.
    func test_runIfNeeded_aRootThatIsAFileLeavesTheSentinelUnset() throws {
        let file = tempRoot.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: file)
        setenv("JRC_TEST_WORKSPACES_ROOT", file.path, 1)

        XCTAssertFalse(WorkspaceMigration.run(defaults: defaults).allSucceeded)
        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1")
        XCTAssertNil(defaults.string(forKey: WorkspaceMigration.sentinelKey))
    }

    /// A root that is not there has nothing to sweep: it stamps, as a fresh install does.
    func test_runIfNeeded_anAbsentRootStillStampsTheSentinel() {
        setenv("JRC_TEST_WORKSPACES_ROOT",
               tempRoot.appendingPathComponent("not-made-yet").path, 1)

        XCTAssertTrue(WorkspaceMigration.run(defaults: defaults).allSucceeded)
        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1")
        XCTAssertEqual(defaults.string(forKey: WorkspaceMigration.sentinelKey), "test-v1")
    }

    /// `RenameUpgrade.moveTickerRecord` reads a 2.x window's version. This sweep can run
    /// first, from the window or the tick, so it forgets the record before writing over it.
    func test_runIfNeeded_writingOverA2xVersionForgetsTheTickerRecord() {
        defaults.set("/Applications/Junco.app", forKey: RenameUpgrade.recordPathKey)
        defaults.set("3.0.0", forKey: WorkspaceMigration.sentinelKey)
        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "3.0.1")
        XCTAssertNotNil(
            defaults.string(forKey: RenameUpgrade.recordPathKey), "every update would reload")

        defaults.set("2.12.0", forKey: WorkspaceMigration.sentinelKey)
        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "3.0.1")
        XCTAssertNil(defaults.string(forKey: RenameUpgrade.recordPathKey))
        XCTAssertEqual(defaults.string(forKey: WorkspaceMigration.sentinelKey), "3.0.1")
    }

    /// A sweep that fails writes nothing over a 2.x window's version, so the move of the
    /// background item is still due; the record kept after that move takes the version away.
    func test_runIfNeeded_aFailedSweepLeavesA2xVersionUntilTheRecordIsKept() throws {
        let file = tempRoot.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: file)
        setenv("JRC_TEST_WORKSPACES_ROOT", file.path, 1)
        defaults.set("2.12.0", forKey: WorkspaceMigration.sentinelKey)

        WorkspaceMigration.runIfNeeded(defaults: defaults, version: "3.0.1")
        XCTAssertEqual(defaults.string(forKey: WorkspaceMigration.sentinelKey), "2.12.0")

        RenameUpgrade.keepRecord("/Applications/Junco.app", in: defaults)
        XCTAssertNil(defaults.string(forKey: WorkspaceMigration.sentinelKey))
    }

    /// A dangling link at config.yaml is still an entry: that workspace is swept like any other.
    func test_run_sweepsAWorkspaceWhoseConfigIsADanglingLink() throws {
        let workspace = tempRoot.appendingPathComponent("Linked-Ws", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o755))])
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("config.yaml").path,
            withDestinationPath: tempRoot.appendingPathComponent("gone.yaml").path)

        let result = WorkspaceMigration.run(defaults: defaults)

        XCTAssertEqual(result.profiles.map(\.profile), ["Linked-Ws"])
        XCTAssertEqual(try mode(of: workspace), 0o700)
    }

    /// From 2.8.3 a folder's name encodes its profile. A folder no profile encodes to
    /// (`100%`) is not a workspace even with a config.yaml; `a%2Fb` is profile `a/b`'s.
    func test_run_sweepsEncodedWorkspaceFoldersOnly() throws {
        try makeProfile(
            name: ProfileName.pathComponent("a/b"), files: ["x.json": 0o644], includeMarker: false
        )
        try makeProfile(name: "100%", files: ["y.json": 0o644], includeMarker: false)

        let result = WorkspaceMigration.run(defaults: defaults)

        XCTAssertEqual(result.profiles, [.init(profile: "a/b", succeeded: true)])
        XCTAssertEqual(try mode(of: profilePath("a%2Fb", "x.json")), 0o600)
        XCTAssertEqual(try mode(of: profilePath("100%", "y.json")), 0o644)
    }

    // MARK: - Sentinel gates re-runs

    func test_runIfNeeded_skipsWhenSentinelMatches() throws {
        try makeProfile(name: "gamma",
                        files: ["doc.json": 0o644],
                        includeMarker: false)

        let didRun1 = WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1")
        XCTAssertTrue(didRun1, "first run for a new version must execute")

        // Loosen permissions again — if `runIfNeeded` short-circuits, this stays loose.
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o644))],
            ofItemAtPath: profilePath("gamma", "doc.json").path
        )

        let didRun2 = WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1")
        XCTAssertFalse(didRun2, "second run with same version must short-circuit")
        XCTAssertEqual(try mode(of: profilePath("gamma", "doc.json")), 0o644,
                       "short-circuit must leave the filesystem alone")

        // New version: must run again.
        let didRun3 = WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v2")
        XCTAssertTrue(didRun3)
        XCTAssertEqual(try mode(of: profilePath("gamma", "doc.json")), 0o600)
    }

    // MARK: - Idempotent across consecutive runs

    func test_run_isIdempotentAcrossInvocations() throws {
        try makeProfile(name: "delta",
                        files: ["x.json": 0o644],
                        includeMarker: false)

        WorkspaceMigration.run(defaults: defaults)
        let firstMarkerData = try Data(contentsOf: profilePath("delta", ".metadata_never_index"))
        let firstMarkerMtime = try mtime(of: profilePath("delta", ".metadata_never_index"))

        WorkspaceMigration.run(defaults: defaults)
        let secondMarkerData = try Data(contentsOf: profilePath("delta", ".metadata_never_index"))
        let secondMarkerMtime = try mtime(of: profilePath("delta", ".metadata_never_index"))

        XCTAssertEqual(firstMarkerData, secondMarkerData)
        XCTAssertEqual(firstMarkerMtime, secondMarkerMtime,
                       "marker must not be re-written when already present")
        XCTAssertEqual(try mode(of: profilePath("delta", "x.json")), 0o600)
    }

    // MARK: - Folders the sweep did not reach (R11)

    /// The enumerator starts below the workspace, so the folder itself kept the mode it was made
    /// with.
    func test_run_makesTheWorkspaceFolderItselfOwnerOnly() throws {
        try makeProfile(name: "alpha", files: [:], includeMarker: true)
        WorkspaceMigration.run(defaults: defaults)
        XCTAssertEqual(try mode(of: tempRoot.appendingPathComponent("alpha")), 0o700)
    }

    /// A default root an older build made 0755 becomes owner-only (L102).
    func test_run_makesTheDefaultLocalRootOwnerOnly() throws {
        try makeProfile(name: "alpha", files: [:], includeMarker: true)
        chmod(tempRoot.path, 0o755)
        WorkspaceMigration.run(defaults: defaults, defaultRoot: tempRoot)
        XCTAssertEqual(try mode(of: tempRoot), 0o700)
    }

    /// A root the operator chose may be a team folder: its mode stays theirs.
    func test_run_leavesACustomRootsModeAlone() throws {
        try makeProfile(name: "alpha", files: [:], includeMarker: true)
        chmod(tempRoot.path, 0o755)
        let elsewhere = tempRoot.deletingLastPathComponent().appendingPathComponent("Jamf-Reports")
        WorkspaceMigration.run(defaults: defaults, defaultRoot: elsewhere)
        XCTAssertEqual(try mode(of: tempRoot), 0o755)
        XCTAssertEqual(try mode(of: tempRoot.appendingPathComponent("alpha")), 0o700)
    }

    /// The app's own `_` folders in the root are swept by exact name; an operator's `_notes`
    /// beside them keeps its modes.
    func test_run_sweepsTheAppsUnderscoreFoldersAndLeavesOthers() throws {
        let names = ["_archive", "_archived-launchagents", "_fleet-reports", "_merged", "_notes"]
        for name in names {
            let folder = tempRoot.appendingPathComponent(name, isDirectory: true)
            let inner = folder.appendingPathComponent("inner", isDirectory: true)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: inner.appendingPathComponent("f.txt"))
            chmod(inner.appendingPathComponent("f.txt").path, 0o644)
            chmod(inner.path, 0o755)
            chmod(folder.path, 0o755)
        }

        WorkspaceMigration.run(defaults: defaults)

        for name in names.dropLast() {
            let folder = tempRoot.appendingPathComponent(name, isDirectory: true)
            XCTAssertEqual(try mode(of: folder), 0o700, name)
            XCTAssertEqual(try mode(of: folder.appendingPathComponent("inner")), 0o700, name)
            XCTAssertEqual(try mode(of: folder.appendingPathComponent("inner/f.txt")), 0o600, name)
        }
        let notes = tempRoot.appendingPathComponent("_notes", isDirectory: true)
        XCTAssertEqual(try mode(of: notes), 0o755)
        XCTAssertEqual(try mode(of: notes.appendingPathComponent("inner")), 0o755)
        XCTAssertEqual(try mode(of: notes.appendingPathComponent("inner/f.txt")), 0o644)
    }

    /// An app folder whose lookup failed for a reason a retry may pass is no absent one: the run
    /// fails so the sentinel stays unset, and the folder beside it is still swept.
    func test_run_anAppFolderWhoseLookupFailedFailsTheRun() throws {
        for name in ["_archive", "_merged"] {
            let folder = tempRoot.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            chmod(folder.path, 0o755)
        }

        let result = WorkspaceMigration.run(defaults: defaults) { url in
            url.lastPathComponent == "_archive" ? .failed(EIO) : ConfigLoader.lookup(url)
        }

        XCTAssertFalse(result.allSucceeded)
        XCTAssertEqual(result.failedProfiles, ["_archive"])
        XCTAssertEqual(try mode(of: tempRoot.appendingPathComponent("_merged")), 0o700)
        XCTAssertEqual(try mode(of: tempRoot.appendingPathComponent("_archive")), 0o755)
    }

    /// A link at an allow-listed name is not followed: its target keeps its modes.
    func test_run_leavesALinkedUnderscoreFolderAlone() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-migration-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try Data("x".utf8).write(to: outside.appendingPathComponent("f.txt"))
        chmod(outside.appendingPathComponent("f.txt").path, 0o644)
        chmod(outside.path, 0o755)
        try FileManager.default.createSymbolicLink(
            at: tempRoot.appendingPathComponent("_merged"), withDestinationURL: outside)

        let result = WorkspaceMigration.run(defaults: defaults)

        XCTAssertEqual(result.chmodFailures, 0, "a link is skipped, not a failure")
        XCTAssertEqual(try mode(of: outside), 0o755)
        XCTAssertEqual(try mode(of: outside.appendingPathComponent("f.txt")), 0o644)
    }

    /// One chmod that fails (EPERM on a network root, here an immutable file) is counted, and no
    /// longer keeps the sentinel unstamped, which reran the whole migration on every launch.
    func test_runIfNeeded_aChmodFailureStillStampsTheSentinel() throws {
        try makeProfile(name: "alpha", files: ["locked.json": 0o644], includeMarker: true)
        let locked = profilePath("alpha", "locked.json")
        XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
        addTeardownBlock { chflags(locked.path, 0) }

        XCTAssertEqual(WorkspaceMigration.run(defaults: defaults).chmodFailures, 1)
        XCTAssertTrue(WorkspaceMigration.runIfNeeded(defaults: defaults, version: "test-v1"))
        XCTAssertEqual(defaults.string(forKey: WorkspaceMigration.sentinelKey), "test-v1")
    }

    /// The tick tries at most once a local day, so a failure that leaves the sentinel unstamped
    /// does not rerun the sweep on every 300 s wake.
    func test_runIfNeededAtMostDaily_runsOncePerDay() throws {
        try makeProfile(name: "alpha", files: ["doc.json": 0o644], includeMarker: true)
        let tried = tempRoot.appendingPathComponent("support/workspace-migration-tried")
        try FileManager.default.createDirectory(
            at: tried.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("2026-12-02".utf8).write(to: tried)

        XCTAssertFalse(WorkspaceMigration.runIfNeededAtMostDaily(
            day: "2026-12-02", defaults: defaults, version: "test-v1", triedURL: tried))
        XCTAssertEqual(try mode(of: profilePath("alpha", "doc.json")), 0o644)
        XCTAssertNil(defaults.string(forKey: WorkspaceMigration.sentinelKey))

        XCTAssertTrue(WorkspaceMigration.runIfNeededAtMostDaily(
            day: "2026-12-03", defaults: defaults, version: "test-v1", triedURL: tried))
        XCTAssertEqual(try mode(of: profilePath("alpha", "doc.json")), 0o600)
        XCTAssertEqual(try String(contentsOf: tried, encoding: .utf8), "2026-12-03")
        XCTAssertEqual(try mode(of: tried), 0o600)
    }

    /// A day that cannot be recorded is not tried, or every wake would try again.
    func test_runIfNeededAtMostDaily_skipsWhenTheDayCannotBeRecorded() throws {
        try makeProfile(name: "alpha", files: ["doc.json": 0o644], includeMarker: true)
        let blocker = tempRoot.appendingPathComponent("not-a-folder")
        try Data().write(to: blocker)
        let tried = blocker.appendingPathComponent("workspace-migration-tried")

        XCTAssertFalse(WorkspaceMigration.runIfNeededAtMostDaily(
            day: "2026-12-02", defaults: defaults, version: "test-v1", triedURL: tried))
        XCTAssertEqual(try mode(of: profilePath("alpha", "doc.json")), 0o644)
    }

    /// A version already done costs the tick nothing and writes no stamp.
    func test_runIfNeededAtMostDaily_skipsWhenTheSentinelMatches() throws {
        let tried = tempRoot.appendingPathComponent("workspace-migration-tried")
        defaults.set("test-v1", forKey: WorkspaceMigration.sentinelKey)
        XCTAssertFalse(WorkspaceMigration.runIfNeededAtMostDaily(
            day: "2026-12-02", defaults: defaults, version: "test-v1", triedURL: tried))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tried.path))
    }

    // MARK: - Helpers

    private func makeProfile(
        name: String,
        files: [String: Int],
        includeMarker: Bool
    ) throws {
        let profile = tempRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: NSNumber(value: Int16(0o755))])
        // Every workspace the app makes has one; the sweep keys on it.
        try Data("jamf_cli:\n  profile: \(name)\n".utf8)
            .write(to: profile.appendingPathComponent("config.yaml"))
        for (relPath, mode) in files {
            let url = profile.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: Int16(0o755))]
            )
            try Data("seed".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(mode))],
                ofItemAtPath: url.path
            )
        }
        if includeMarker {
            let marker = profile.appendingPathComponent(".metadata_never_index")
            try Data().write(to: marker)
        }
    }

    private func profilePath(_ profile: String, _ rel: String) -> URL {
        tempRoot.appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent(rel)
    }

    private func mode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o7777
    }

    private func mtime(of url: URL) throws -> Date {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attrs[.modificationDate] as? Date else {
            XCTFail("no mtime for \(url.path)")
            return .distantPast
        }
        return date
    }
}
