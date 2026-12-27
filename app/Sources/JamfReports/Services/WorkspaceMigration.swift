import Foundation

/// One-shot migrations applied at app launch.
///
/// MFS-2 (security audit C-02): existing workspaces created before
/// `.metadata_never_index` was added by `OnboardingFlow` may already be
/// Spotlight-indexed (the Track C audit observed 5,474 indexed items under
/// `~/Jamf-Reports`). Wave 1 closed the going-forward gap by dropping the
/// marker on workspace creation; this migration backfills:
///
/// 1. Drops `.metadata_never_index` into every existing profile workspace
///    that doesn't already have one.
/// 2. Calls `mdutil -i off <path>` per workspace (best-effort; logs but does
///    not fail on non-zero exit — the marker file alone is sufficient for
///    `mdimport` to skip future indexing of those trees).
/// 3. Triggers `WorkspacePermissionHardener.tighten(profile:)` on each
///    workspace to backfill 0644 artifacts created by older app builds or
///    by CLI runs that bypassed Wave 1 hooks.
/// 4. (2.13, R11) Makes each workspace folder itself 0700 and sweeps the root's own
///    `_archive`, `_archived-launchagents`, `_fleet-reports` and `_merged` folders.
///
/// The migration is idempotent — it gates on a per-version `UserDefaults`
/// sentinel (`JRC_SpotlightPurge_DoneForVersion`) and short-circuits when
/// the sentinel matches the current `CFBundleShortVersionString`. New
/// profiles created after the migration runs are still picked up by the
/// going-forward hooks in `OnboardingFlow.createWorkspace`.
enum WorkspaceMigration {

    /// `UserDefaults` key — value is the app version string the migration last completed under.
    static let sentinelKey = "JRC_SpotlightPurge_DoneForVersion"

    /// Run the one-shot Spotlight + permissions backfill for the current app version.
    ///
    /// Idempotent: re-running for the same version is a no-op for already-processed
    /// profiles (the marker file is skipped if present, the hardener walk converges to
    /// owner-only on second run, and `mdutil -i off` is itself idempotent). Newly added
    /// profiles between runs *will* be processed because the migration walks the
    /// workspace root each invocation.
    @discardableResult
    static func runIfNeeded(
        defaults: UserDefaults = AppSupport.defaults,
        version: String = currentAppVersion()
    ) -> Bool {
        if defaults.string(forKey: sentinelKey) == version {
            return false
        }
        let result = run(defaults: defaults)
        // SF-5: only stamp the sentinel when every profile reported success.
        // Otherwise leave it unset so the next launch retries.
        if result.allSucceeded {
            // Written over, a 2.x window's version would be lost to the next launch's check.
            if RenameUpgrade.anOldWindowRan(defaults) {
                RenameUpgrade.keepRecord(nil, in: defaults)
            }
            defaults.set(version, forKey: sentinelKey)
        } else {
            let list = result.rootUnlistable
                ? "workspaces folder not listed"
                : result.rootLinkedToSharedStorage
                ? "workspaces folder is a link into shared storage"
                : (result.failedProfiles + result.skippedProfiles).joined(separator: ", ")
            AppLogger.collect.error(
                "WorkspaceMigration: sentinel NOT stamped — failures: \(list, privacy: .private)"
            )
        }
        return true
    }

    /// Where the tick records the local day it last tried the migration (`yyyy-MM-dd`).
    static func triedURL() -> URL {
        AppSupport.directory().appendingPathComponent("workspace-migration-tried")
    }

    /// `runIfNeeded` for the tick, at most once per local `day`: a failure that leaves the
    /// sentinel unstamped would otherwise rerun the whole sweep on every 300 s wake. The day is
    /// recorded before the run, and a day that cannot be recorded skips it.
    @discardableResult
    static func runIfNeededAtMostDaily(
        day: String, defaults: UserDefaults = AppSupport.defaults,
        version: String = currentAppVersion(), triedURL: URL = triedURL()
    ) -> Bool {
        guard defaults.string(forKey: sentinelKey) != version else { return false }
        let tried = (try? BoundedFile.read(triedURL, limit: 64, followSymlinks: false))
            .map { String(decoding: $0, as: UTF8.self) }
        guard tried != day else { return false }
        do {
            try AtomicInstall.write(Data(day.utf8), to: triedURL, mode: 0o600)
        } catch {
            AppLogger.collect.warning(
                "WorkspaceMigration: day not recorded, skipped: \(error.englishDescription, privacy: .private)")
            return false
        }
        return runIfNeeded(defaults: defaults, version: version)
    }

    /// Per-profile migration outcome — `succeeded` is the AND of marker drop,
    /// Spotlight disable, and the permission sweep for the profile.
    struct ProfileResult: Sendable, Equatable {
        let profile: String
        let succeeded: Bool
    }

    /// Aggregate of every profile processed in a `run`. Callers (notably
    /// `runIfNeeded`) gate the per-version sentinel on `allSucceeded`.
    struct RunResult: Sendable, Equatable {
        let profiles: [ProfileResult]
        /// Entries a chmod failed on. Counted apart: one EPERM on a network root must not keep
        /// the sentinel unstamped and rerun the migration on every launch.
        var chmodFailures = 0
        /// Entries whose mode the run changed.
        var tightened = 0
        /// Folders this user cannot search, left alone: that proves nothing about what is in
        /// them, so the sweep stays unfinished and runs again, instead of being stamped and
        /// never reaching them once access returns.
        var skippedProfiles: [String] = []
        /// The workspaces folder is there but could not be listed, so nothing was swept.
        var rootUnlistable = false
        /// The workspaces folder is a link into shared storage, which a peer could repoint:
        /// nothing was swept, as a config save is refused there.
        var rootLinkedToSharedStorage = false

        var allSucceeded: Bool {
            !rootUnlistable && !rootLinkedToSharedStorage && skippedProfiles.isEmpty && profiles.allSatisfy { $0.succeeded }
        }
        var failedProfiles: [String] { profiles.filter { !$0.succeeded }.map { $0.profile } }
    }

    /// Force a run, ignoring the sentinel. Exposed for tests; production callers
    /// should use `runIfNeeded` so we don't walk the workspace on every launch.
    @discardableResult
    static func run(
        defaults: UserDefaults = AppSupport.defaults,
        defaultRoot: URL = WorkspaceRootStore.defaultRoot,
        lookup: (URL) -> ConfigLoader.Lookup = ConfigLoader.lookup,
        isSharedStorage: (URL) -> Bool = { ConfigService.sharedForLinkRefusal($0) }
    ) -> RunResult {
        let root = ProfileService.workspacesRoot()
        // `fileExists` answers false for a lookup that failed as well as for no folder.
        guard ConfigLoader.lookup(root) != .absent else {
            AppLogger.collect.info("WorkspaceMigration: workspaces root absent — skipping")
            return RunResult(profiles: [])
        }
        // The sweep writes (chmod, a marker, `mdutil`) wherever the root leads; a link a peer could
        // repoint is refused here as it is for a config save.
        do {
            try ConfigService.rejectLinkedWorkspacesFolder(
                for: "permission sweep", under: root, isSharedStorage: isSharedStorage)
        } catch {
            return RunResult(profiles: [], rootLinkedToSharedStorage: true)
        }
        let found: Discovery
        do {
            found = try discoverProfiles(under: root, lookup: lookup)
        } catch {
            AppLogger.collect.error("""
                WorkspaceMigration: workspaces folder could not be listed: \
                \(error.englishDescription, privacy: .private)
                """)
            return RunResult(profiles: [], rootUnlistable: true)
        }
        let profiles = found.profiles
        AppLogger.collect.info(
            "WorkspaceMigration: starting Spotlight + permissions backfill for \(profiles.count, privacy: .public) profile(s)"
        )

        var counts = RunResult(profiles: [])
        var results = found.failed.map { ProfileResult(profile: $0, succeeded: false) }
        var skipped = found.skipped
        // Older builds made the default root 0755, so other accounts could list the
        // workspace names; new installs make it 0700. A custom root may be a team folder.
        if isLocalDefaultFolder(root, defaultRoot: defaultRoot) { counts.add(ownerOnly(root)) }
        for profile in profiles {
            guard let workspace = ProfileService.workspaceURL(for: profile) else {
                results.append(ProfileResult(profile: profile, succeeded: false))
                continue
            }
            let marker = dropNeverIndexMarker(at: workspace)
            let spotlight = disableSpotlight(at: workspace)
            // The hardener's walk starts below the workspace, so the folder itself is done here.
            counts.add(ownerOnly(workspace))
            let sweep = WorkspacePermissionHardener.tighten(profile: profile)
            counts.add(sweep)
            results.append(ProfileResult(
                profile: profile, succeeded: marker && spotlight && sweep.enumerated))
        }
        for name in appFolderNames {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            switch lookup(folder) {
            case .absent: continue
            case .unsearchable:
                AppLogger.collect.notice("""
                    WorkspaceMigration: skipping \(name, privacy: .private), \
                    this user cannot search it
                    """)
                skipped.append(name)
                continue
            case .failed(let code):
                AppLogger.collect.error("""
                    WorkspaceMigration: lookup failed for \(name, privacy: .private) \
                    (error \(code, privacy: .public)), not swept
                    """)
                results.append(ProfileResult(profile: name, succeeded: false))
                continue
            case .present: break
            }
            // Exact names only, and a link at one is never followed.
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            counts.add(ownerOnly(folder))
            counts.add(WorkspacePermissionHardener.tighten(directory: folder, followingRootLink: false))
        }
        let result = RunResult(
            profiles: results, chmodFailures: counts.chmodFailures, tightened: counts.tightened,
            skippedProfiles: skipped)
        if result.tightened > 0 || result.chmodFailures > 0 {
            let line = "permission sweep: tightened \(result.tightened) entries,"
                + " chmod failed on \(result.chmodFailures)"
            AppLogger.collect.notice("WorkspaceMigration: \(line, privacy: .public)")
            log(line)
        }
        return result
    }

    /// The app's own folders in the workspaces root, which hold no `config.yaml`. An operator's
    /// other `_` folders (`_notes`) are never touched.
    static let appFolderNames = ["_archive", "_archived-launchagents", "_fleet-reports", "_merged"]

    private static func log(_ line: String) {
        do { try LegacyResidueLog.append(line) } catch {
            AppLogger.collect.warning(
                "legacy-cleanup.log not written: \(error.englishDescription, privacy: .private)")
        }
    }

    /// `root` is the default root, a real folder (not a link) and not on shared storage.
    private static func isLocalDefaultFolder(_ root: URL, defaultRoot: URL) -> Bool {
        guard root.standardizedFileURL.path == defaultRoot.standardizedFileURL.path else {
            return false
        }
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        return !CloudStorage.isSharedStorage(root)
    }

    /// `folder` itself to 0700 through a descriptor opened without following a link.
    private static func ownerOnly(_ folder: URL) -> WorkspacePermissionHardener.SweepResult {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .init(touched: 0, failed: 1, enumerated: true) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return .init(touched: 0, failed: 1, enumerated: true) }
        if info.st_mode & 0o7777 == 0o700 { return .init(touched: 1, failed: 0, enumerated: true) }
        guard fchmod(fd, 0o700) == 0 else {
            return .init(touched: 0, failed: 1, enumerated: true)
        }
        return .init(touched: 1, failed: 0, enumerated: true, changed: 1)
    }

    /// Helper: app's `CFBundleShortVersionString`, falling back to a constant
    /// so unit tests (no host bundle) don't trip on a nil version.
    static func currentAppVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.0.0-test"
    }

    // MARK: - Private

    /// What the workspaces folder holds: `profiles` to sweep, `skipped` (this user cannot search
    /// the folder) and `failed` (the lookup failed for a reason a retry may pass). Neither of the
    /// last two is swept: a failed lookup is no more proof that a folder is a workspace than that
    /// it is not. `failed` fails the run, so the sentinel stays unset and the next launch tries
    /// again.
    private struct Discovery {
        var profiles: [String] = []
        var skipped: [String] = []
        var failed: [String] = []
    }

    /// Profiles of the immediate subdirectories of the workspaces root whose names
    /// encode a valid profile and that hold a `config.yaml`. Mirrors
    /// `ProfileService.discoverLocal`'s disk-walk filter but skips the jamf-cli
    /// enrichment because we only need directory names here. The config check
    /// keeps the chmod sweep off other folders in a root that is shared, such as
    /// an "Archive" beside the workspaces now that capitals are valid.
    /// A config.yaml that is a dangling link still marks a workspace (`lookup` looks at the entry,
    /// not its target), so that workspace is tightened and marked like any other. A folder this
    /// user cannot search does not: the sweep would change a folder that may be no workspace at
    /// all. Throws when the root itself cannot be listed.
    private static func discoverProfiles(
        under root: URL, lookup: (URL) -> ConfigLoader.Lookup
    ) throws -> Discovery {
        let entries = try ProfileService.rootEntries(of: root, options: [.skipsHiddenFiles])
        var found = Discovery()
        for url in entries {
            let name = url.lastPathComponent
            let vals: URLResourceValues
            do {
                vals = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            } catch {
                AppLogger.collect.error("""
                    WorkspaceMigration: could not look at \(name, privacy: .private), not swept: \
                    \(error.englishDescription, privacy: .private)
                    """)
                found.failed.append(name)
                continue
            }
            // C-13: skip symlinks so a planted directory symlink at the workspace
            // root (one pointing at another folder of the user's) cannot
            // trick the hardener into chmodding the link target.
            // `URL.resourceValues(.isSymbolicLinkKey)` reports the link itself,
            // not the resolved target, which is exactly what we want.
            if vals.isSymbolicLink == true {
                AppLogger.collect.warning(
                    "WorkspaceMigration: skipping symlink entry \(name, privacy: .private)"
                )
                continue
            }
            guard vals.isDirectory == true,
                  let profile = ProfileName.name(fromPathComponent: name),
                  ProfileService.isValid(profile) else { continue }
            switch lookup(url.appendingPathComponent("config.yaml")) {
            case .present:
                found.profiles.append(profile)
            case .absent:
                break
            case .unsearchable:
                AppLogger.collect.notice("""
                    WorkspaceMigration: skipping \(name, privacy: .private), \
                    this user cannot search it
                    """)
                found.skipped.append(profile)
            case .failed(let code):
                AppLogger.collect.error("""
                    WorkspaceMigration: config.yaml lookup failed in \(name, privacy: .private) \
                    (error \(code, privacy: .public)), not swept
                    """)
                found.failed.append(profile)
            }
        }
        return found
    }

    /// Returns true when the marker is present after the call (already-existed
    /// counts as success). Returns false only when a write was attempted and
    /// failed — that's the case where SF-5 must keep the sentinel unstamped.
    /// Every place that creates a workspace folder calls it too.
    @discardableResult
    static func dropNeverIndexMarker(at workspace: URL) -> Bool {
        let marker = workspace.appendingPathComponent(".metadata_never_index")
        // Only a regular file counts: a link at the name is replaced, never followed.
        var info = stat()
        if lstat(marker.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG { return true }
        do {
            try AtomicInstall.write(Data(), to: marker, mode: 0o600)
            AppLogger.collect.info(
                "WorkspaceMigration: dropped .metadata_never_index in \(workspace.lastPathComponent, privacy: .private)"
            )
            return true
        } catch {
            AppLogger.collect.warning(
                "WorkspaceMigration: failed to write .metadata_never_index: \(error.englishDescription, privacy: .private)"
            )
            return false
        }
    }

    /// Returns true when Spotlight indexing was successfully toggled off (or
    /// when mdutil exited non-zero with the benign "already disabled" message,
    /// which the marker file still covers). Returns false only when the
    /// invocation itself failed.
    /// SF-6: log when `/usr/bin/mdutil` is missing so install-audit reports
    /// show why the marker file became the sole defense.
    private static func disableSpotlight(at workspace: URL) -> Bool {
        let mdutil = URL(fileURLWithPath: "/usr/bin/mdutil")
        guard FileManager.default.isExecutableFile(atPath: mdutil.path) else {
            AppLogger.collect.warning(
                "WorkspaceMigration: mdutil unavailable — relying on .metadata_never_index marker only"
            )
            // Marker alone is sufficient for `mdimport` to skip indexing, so we
            // treat this as a successful migration step rather than a failure.
            return true
        }
        let result = JamfCLIInstaller.runProcessSync(
            executable: mdutil, arguments: ["-i", "off", workspace.path],
            environment: CLIBridge.environmentForJamfCLI(), timeout: 30)
        // runProcessSync reports a launch failure as exit -1 with the reason in stderr.
        if result.timedOut || result.exitCode == -1 {
            let reason = result.timedOut ? "timed out" : result.stderr
            AppLogger.collect.warning(
                "WorkspaceMigration: mdutil invocation failed: \(reason, privacy: .private)")
            return false
        }
        if result.exitCode != 0 {
            // Common: a workspace that was never indexed returns non-zero with
            // "Indexing and searching disabled." — informational, not a failure.
            AppLogger.collect.info(
                "WorkspaceMigration: mdutil -i off exited \(result.exitCode, privacy: .public) (best-effort)"
            )
        }
        return true
    }
}

private extension WorkspaceMigration.RunResult {
    mutating func add(_ sweep: WorkspacePermissionHardener.SweepResult) {
        chmodFailures += sweep.failed
        tightened += sweep.changed
    }
}
