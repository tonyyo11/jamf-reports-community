import Foundation

/// Admin-controlled jamf-cli snapshot lifecycle (v2.2.0).
///
/// **Default is OFF — nothing is ever removed.** Raw snapshots are a reporting
/// input (per-device day-over-day / week-over-week history, especially mSCP),
/// and many deployments host `~/Jamf-Reports` on cloud storage where capacity
/// is not a concern. Cleanup runs only when the operator sets `retention.enabled`.
///
/// When enabled, the default mode is `archive`: files past the horizon are MOVED
/// to `<archive>/jamf-cli-data/<kind>/` (still on disk; the admin chooses whether
/// to trash them), not deleted. `delete` mode removes them. The durable trend
/// `summaries/` are never touched unless `include_summaries` is true.
///
/// Non-snapshot subdirectories (`state`, `sofa`) and the archive itself are never
/// swept, and inside a swept folder only files named like our snapshots are touched.
/// The once-per-day marker lives at the workspace root, OUTSIDE the swept
/// `jamf-cli-data/` tree.
enum SnapshotRetentionService {

    enum Mode: Sendable, Equatable { case archive, delete }

    struct Policy: Sendable {
        var enabled: Bool
        var mode: Mode
        var keepDays: Int
        var keepCount: Int
        var includeSummaries: Bool

        /// Nothing to do when disabled or when neither an age nor a count rule
        /// would ever remove a file.
        var isActive: Bool { enabled && (keepDays > 0 || keepCount > 0) }
    }

    /// `jamf-cli-data` subdirectories that are NOT device snapshots and must
    /// never be on a snapshot-retention horizon.
    static let nonSnapshotSubdirs: Set<String> = ["state", "sofa"]

    /// Result of a `sweepIfDue` call — separates acted count from failure count
    /// so the caller can decide whether to stamp the once-per-day marker.
    struct SweepResult: Sendable {
        let acted: Int
        let failed: Int
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func policy(from config: RetentionConfig?) -> Policy {
        guard let config else {
            return Policy(enabled: false, mode: .archive, keepDays: 365,
                          keepCount: 0, includeSummaries: false)
        }
        return Policy(
            enabled: config.isEnabled,
            mode: config.resolvedMode == .delete ? .delete : .archive,
            keepDays: config.keepDays,
            keepCount: config.keepCount,
            includeSummaries: config.includesSummaries
        )
    }

    // MARK: - Once-per-day wiring (call site: ReportEngine.collect)

    /// Sweep at most once per calendar day, only when retention is enabled.
    /// Reads config + marker itself, so every collect path can call it safely;
    /// best-effort (never throws into the collect).
    ///
    /// The once-per-day `.retention-last` marker is stamped **only when the sweep
    /// completed with zero per-file failures**, matching the Python twin's behaviour.
    /// A partially-failed sweep leaves the marker unwritten so the next collect
    /// retries it — consistent with the archive-not-delete ethos.
    ///
    /// Per-file failures (archive move or delete errors) are surfaced through the
    /// `onLine` channel so the run log shows them rather than silently swallowing them.
    ///
    /// Returns the number of files successfully acted on.
    @discardableResult
    static func sweepIfDue(
        profile: String,
        now: Date = Date(),
        onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) -> Int {
        guard ProfileService.isValid(profile),
              let workspace = ProfileService.workspaceURL(for: profile) else { return 0 }
        // A retention change another Mac made to a shared config.yaml archives, never deletes.
        let typed = loadRetentionConfig(workspace: workspace, onLine: onLine)
        let config = SharedConfigPin.effectiveRetention(
            typed, check: SharedConfigPin.check(profile: profile))
        let pol = policy(from: config)
        guard pol.isActive else { return 0 }

        let today = dayFormatter.string(from: now)
        let marker = workspace.appendingPathComponent(".retention-last")
        if BoundedFile.stateText(marker)?
            .trimmingCharacters(in: .whitespacesAndNewlines) == today { return 0 }

        // Neither the folder config.yaml names nor the default one in its place: which of them
        // is this workspace's cannot be told now. No marker, so the next collect asks again.
        guard !SharedConfigPin.pathOverrides(workspace: workspace).foldersUnlisted else {
            let msg = "[warn] retention: no snapshots are removed, because "
                + ConfigLoader.unreadableText(for: ConfigLoader.LoadError.folderNotListed)
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: now, level: .warn, text: msg))
            return 0
        }
        guard let dataDir = sweptFolder(
            for: profile, in: workspace, policy: pol, now: now, onLine: onLine) else { return 0 }
        noteHeldDelete(typed, policy: pol, now: now, onLine: onLine)
        let archiveRoot = resolvedArchiveRoot(config: config, workspace: workspace, onLine: onLine)
        // The default `_archive` as a symlink would carry archived snapshots to a peer's folder.
        let defaultArchive = workspace.appendingPathComponent("_archive", isDirectory: true)
        if pol.mode == .archive, archiveRoot == defaultArchive,
           WorkspacePaths.confinedFolderOrWarn(["_archive"], under: workspace, onLine: onLine)
            == nil { return 0 }
        // Not the default folder in place of a mistyped one, as for the snapshots.
        let sweepsSummaries = pol.includeSummaries
            && WorkspacePaths.mistypedHistoryLine(for: profile) == nil
        let summariesDir = sweepsSummaries ? try? WorkspacePaths.summariesDir(for: profile) : nil

        let result = sweepWithResult(
            dataDir: dataDir, summariesDir: summariesDir,
            archiveRoot: archiveRoot, workspace: workspace, policy: pol, now: now, onLine: onLine
        )

        // Stamp the marker only when the sweep completed with zero per-file failures.
        // A partially-failed sweep leaves the marker unwritten so the next collect
        // retries — mirrors the Python twin.
        if result.failed == 0 {
            try? AtomicInstall.write(Data(today.utf8), to: marker, mode: 0o600)
        } else {
            onLine(.init(
                timestamp: now, level: .warn,
                text: "[warn] retention: \(result.failed) file(s) could not be " +
                    "\(pol.mode == .archive ? "archived" : "deleted") for \(profile) — " +
                    "will retry next collect"
            ))
        }
        if result.acted > 0 {
            let verb = pol.mode == .archive ? "archived" : "deleted"
            onLine(.init(timestamp: now, level: .info,
                         text: "[info] retention: \(verb) \(result.acted) snapshot file(s) for \(profile)"))
        }
        return result.acted
    }

    /// The data folder to sweep, or nil with one line that says why nothing is: it, or the
    /// folder its files would be moved to, is not known.
    private static func sweptFolder(
        for profile: String, in workspace: URL, policy: Policy, now: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> URL? {
        do {
            if policy.mode == .archive, let path = try mistypedArchive(in: workspace) {
                throw WorkspacePaths.PathError.mistyped(path)
            }
            return try WorkspacePaths.dataDir(for: profile)
        } catch {
            let msg = "[warn] retention: no snapshots are removed, because "
                + WorkspacePaths.refusal(of: error, workspace: workspace)
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: now, level: .warn, text: msg))
            return nil
        }
    }

    /// `retention.archive_dir` typed and not read: which folder holds the archive is not known.
    /// Every caller of `resolvedArchiveRoot` asks first and leaves the archive alone, also when
    /// this throws because the file cannot be read.
    static func mistypedArchive(in workspace: URL) throws -> MistypedPath? {
        let config = workspace.appendingPathComponent("config.yaml")
        guard ConfigLoader.isPresent(config) else { return nil }
        return MistypedPath.find(
            ["retention", "archive_dir"], in: try ConfigLoader.readText(at: config))
    }

    /// Resolved raw-snapshot archive root: `retention.archive_dir` if set and allowed, else
    /// `<workspace>/_archive`. Distinct from the reports archive
    /// (`output.archive_dir`) so the two never collide.
    /// A refused folder says why in one `[warn]` line on `onLine`, as `output_dir` does.
    static func resolvedArchiveRoot(
        config: RetentionConfig?, workspace: URL,
        onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) -> URL {
        let defaultArchive = workspace.appendingPathComponent("_archive", isDirectory: true)
        do {
            return try typedArchiveRoot(config: config, workspace: workspace) ?? defaultArchive
        } catch {
            let typed = ConfigSchema.displayText(config?.resolvedArchiveDir ?? "")
            let msg = "[warn] retention.archive_dir \"\(typed)\" is not used: "
                + "\(WorkspacePaths.refusal(of: error, workspace: workspace)). Archiving to "
                + "_archive in the workspace instead."
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
            return defaultArchive
        }
    }

    /// `retention.archive_dir` resolved the way `output.archive_dir` is (`WorkspacePaths`):
    /// nil when unset; throws when it leaves the workspace without
    /// `output.allow_absolute_paths`, or names a system folder.
    static func typedArchiveRoot(config: RetentionConfig?, workspace: URL) throws -> URL? {
        let raw = config?.resolvedArchiveDir ?? ""
        guard !raw.isEmpty else { return nil }
        return try WorkspacePaths.resolve(
            rawValue: raw, fallback: "_archive",
            workspace: workspace.resolvingSymlinksInPath().standardizedFileURL,
            reportsFolder: true)
    }

    static func loadRetentionConfig(
        workspace: URL, onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) -> RetentionConfig? {
        // An unreadable config.yaml reads as no retention policy, which is off: nothing is removed.
        let effect = "retention stays off and no snapshots are removed"
        return ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"), defaultsEffect: effect,
            warn: { effect, reason in
                AppLogger.collect.warning("""
                    config.yaml could not be read, so \(effect, privacy: .public): \
                    \(reason, privacy: .private)
                    """)
                onLine(.init(timestamp: Date(), level: .warn, text: "[warn] retention: "
                    + "config.yaml could not be read, so \(effect): "
                    + ConfigSchema.displayText(reason)))
            })?.retention
    }

    /// Says that config.yaml asks to delete and this Mac archives (`effectiveRetention`).
    private static func noteHeldDelete(
        _ typed: RetentionConfig?, policy: Policy, now: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard policy.mode == .archive, typed?.resolvedMode == .delete else { return }
        onLine(.init(timestamp: now, level: .warn, text: "[warn] retention: archiving instead "
            + "of deleting until retention.mode is confirmed on this Mac (Config Doctor)"))
    }

    // MARK: - Core sweep (testable with explicit dirs)

    /// Sweep every snapshot kind under `dataDir` (skipping non-snapshot subdirs
    /// and any `_`-prefixed dir), plus `summariesDir` when provided. Returns the
    /// number of files archived/deleted.
    ///
    /// This is the externally-testable entry point. For the internal `sweepIfDue`
    /// flow, `sweepWithResult` is used so the once-per-day marker stamping can be
    /// conditioned on zero failures.
    @discardableResult
    static func sweep(
        dataDir: URL,
        summariesDir: URL?,
        archiveRoot: URL,
        policy: Policy,
        now: Date = Date(),
        onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) -> Int {
        sweepWithResult(
            dataDir: dataDir, summariesDir: summariesDir,
            archiveRoot: archiveRoot, policy: policy, now: now, onLine: onLine
        ).acted
    }

    /// Like `sweep`, but returns both the number of files acted on AND the number of
    /// per-file failures (archive-move or delete errors). Used by `sweepIfDue` to
    /// decide whether to stamp the once-per-day marker.
    /// `workspace` decides the archive folders' mode (`WorkspacePaths.createFolder`): owner-only
    /// inside it, the default outside it; nil is outside.
    static func sweepWithResult(
        dataDir: URL,
        summariesDir: URL?,
        archiveRoot: URL,
        workspace: URL? = nil,
        policy: Policy,
        now: Date = Date(),
        onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) -> SweepResult {
        guard policy.isActive else { return SweepResult(acted: 0, failed: 0) }
        let fm = FileManager.default
        var totalActed = 0
        var totalFailed = 0

        let subdirs = (try? fm.contentsOfDirectory(
            at: dataDir, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
        )) ?? []
        for subdir in subdirs {
            let name = subdir.lastPathComponent
            if nonSnapshotSubdirs.contains(name) || name.hasPrefix("_") { continue }
            // A link here is a peer's, and sweeping it would move or delete in its target.
            // (`isDirectoryKey` reports the link itself, so the check below would skip it
            // without a word.)
            if FileManager.isLink(subdir) {
                onLine(.init(timestamp: Date(), level: .warn, text:
                    "[warn] retention: \(ConfigSchema.displayText(name)) is a link, not swept"))
                continue
            }
            guard (try? subdir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            else { continue }
            let dirResult = sweepDirectory(
                subdir, archiveSubpath: "jamf-cli-data/\(name)",
                archiveRoot: archiveRoot, workspace: workspace, policy: policy, now: now, fm: fm,
                isCandidate: isSnapshotFile, onLine: onLine
            )
            totalActed += dirResult.acted
            totalFailed += dirResult.failed
        }

        if let summariesDir {
            // WARNING: when mode == .delete this permanently removes durable trend summaries.
            // Both include_summaries and enabled must be explicitly opted into (both default false).
            let summaryResult = sweepDirectory(
                summariesDir, archiveSubpath: "summaries",
                archiveRoot: archiveRoot, workspace: workspace, policy: policy, now: now, fm: fm,
                isCandidate: { CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent) },
                onLine: onLine
            )
            totalActed += summaryResult.acted
            totalFailed += summaryResult.failed
        }
        return SweepResult(acted: totalActed, failed: totalFailed)
    }

    /// A file our writers produced: `<kind>_<yyyyMMddTHHmmss>.json`, or `.html` for the
    /// dashboard. `jamf_cli.data_dir` can be set to any folder with
    /// `output.allow_absolute_paths`, so a name we did not write is never swept.
    /// This also keeps `manifest.json` and a sync provider's conflict copies out.
    static func isSnapshotFile(_ url: URL) -> Bool {
        ["json", "html"].contains(url.pathExtension.lowercased())
            && CloudStorage.snapshotTimestamp(of: url) != nil
    }

    private static func sweepDirectory(
        _ dir: URL,
        archiveSubpath: String,
        archiveRoot: URL,
        workspace: URL?,
        policy: Policy,
        now: Date,
        fm: FileManager,
        isCandidate: (URL) -> Bool,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> SweepResult {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let entries = FileManager.snapshotFolderEntries(
            in: dir, includingPropertiesForKeys: keys
        ) else { return SweepResult(acted: 0, failed: 0) }

        // Ranked and aged by the date in the name, as every snapshot picker orders: a sync
        // provider restamps mtime on download, so mtime would put old downloads ahead of newer
        // local snapshots. mtime is a last resort for a name that carries no valid date. A date
        // past `now` (a skewed clock) counts as now, so it cannot outrank real snapshots for good.
        let files: [(url: URL, date: Date)] = entries.compactMap { url in
            // Anything else in the folder is not ours to count or remove. That includes
            // manifest.json, written last and so always newest, which would otherwise
            // take a keep_count slot.
            guard isCandidate(url) else { return nil }
            let vals = try? url.resourceValues(forKeys: Set(keys))
            guard vals?.isRegularFile == true, let modified = vals?.contentModificationDate
            else { return nil }
            let named = CloudStorage.snapshotTimestamp(of: url)
                ?? CloudStorage.summaryDate(of: url)
            return (url, min(named ?? modified, now))
        }
        guard !files.isEmpty else { return SweepResult(acted: 0, failed: 0) }

        // Newest first → index == rank.
        let sorted = files.sorted {
            $0.date != $1.date
                ? $0.date > $1.date
                : $0.url.lastPathComponent > $1.url.lastPathComponent
        }
        let cutoff = now.addingTimeInterval(-Double(policy.keepDays) * 86_400)

        // Keep a file if EITHER rule protects it: within the count floor (N newest) OR within
        // the age horizon. Act only when neither does.
        let due = sorted.enumerated().filter { rank, entry in
            let protectedByCount = policy.keepCount > 0 && rank < policy.keepCount
            let protectedByAge = policy.keepDays > 0 && entry.date >= cutoff
            return !(protectedByCount || protectedByAge)
        }.map(\.element)
        guard !due.isEmpty else { return SweepResult(acted: 0, failed: 0) }

        // Archive folders below `_archive` can be links a peer planted; refuse once per folder,
        // and only when a file is due, so a protected folder neither warns nor blocks the marker.
        var archiveDir: URL?
        if policy.mode == .archive {
            do {
                archiveDir = try WorkspacePaths.confinedFolder(
                    archiveSubpath.split(separator: "/").map(String.init), under: archiveRoot)
            } catch {
                let msg = "[warn] retention: \(archiveSubpath) is not used as an archive "
                    + "folder: \(WorkspacePaths.refusal(of: error)); \(due.count) file(s) kept"
                AppLogger.collect.warning("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
                return SweepResult(acted: 0, failed: due.count)
            }
        }

        var acted = 0
        var failed = 0
        for entry in due {
            if act(on: entry.url, archiveDir: archiveDir, workspace: workspace,
                   policy: policy, fm: fm, onLine: onLine) {
                acted += 1
            } else {
                failed += 1
            }
        }
        return SweepResult(acted: acted, failed: failed)
    }

    /// A numbered name (`<stem>-2.json`) is not a canonical snapshot name, so a later reader
    /// by `CloudStorage.snapshotTimestamp` sees it as unstamped; rare, needs a name collision.
    /// Most numbered names tried (`-2` through `-100`) before an archive move gives up.
    static let maxArchiveNameTries = 100

    /// Archive (move) or delete one file. Returns true on success.
    ///
    /// Failures are emitted through `onLine` (as well as `AppLogger`) so the run log
    /// shows them rather than silently swallowing them.
    private static func act(
        on url: URL,
        archiveDir: URL?,
        workspace: URL?,
        policy: Policy,
        fm: FileManager,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> Bool {
        switch policy.mode {
        case .delete:
            do { try fm.removeItem(at: url); return true }
            catch {
                let name = ConfigSchema.displayText(url.lastPathComponent)
                let desc = error.englishDescription
                AppLogger.collect.warning(
                    "SnapshotRetentionService: delete failed for \(name, privacy: .private): \(desc, privacy: .private)"
                )
                onLine(.init(
                    timestamp: Date(), level: .warn,
                    text: "[warn] retention: delete failed for \(name): \(desc)"
                ))
                return false
            }
        case .archive:
            guard let destDir = archiveDir else { return false }
            let name = ConfigSchema.displayText(url.lastPathComponent)
            func warn(_ detail: String) {
                AppLogger.collect.warning(
                    "SnapshotRetentionService: \(detail, privacy: .private) for \(name, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn,
                             text: "[warn] retention: \(detail) for \(name)"))
            }
            // Moving a file into the folder it is in would replace it with itself.
            guard !ReportEngine.isSameFolder(url.deletingLastPathComponent(), destDir) else {
                warn("the archive folder is the folder it is in, not archived")
                return false
            }
            let stem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
            do {
                try WorkspacePaths.createFolder(destDir, inside: workspace)
                // An archived entry is never replaced or followed: the move is exclusive and
                // the newcomer takes the next numbered name. A peer can fill the archive, so
                // the search is bounded; none free leaves the source where it is.
                for n in 1...maxArchiveNameTries {
                    let dest = destDir.appendingPathComponent(
                        n == 1 ? url.lastPathComponent : "\(stem)-\(n)\(ext)")
                    do {
                        try AtomicInstall.installExclusive(url, at: dest)
                        return true
                    } catch let error as POSIXError where error.code == .EEXIST {
                        continue
                    } catch let error as POSIXError where error.code == .EXDEV {
                        // shortcut: across volumes the check and the copy are two calls.
                        var held = stat()
                        guard lstat(dest.path, &held) != 0 else { continue }
                        try fm.moveItem(at: url, to: dest)
                        return true
                    }
                }
                warn("no free archive name, left in place")
                return false
            } catch {
                warn("archive failed (\(error.englishDescription))")
                return false
            }
        }
    }
}
