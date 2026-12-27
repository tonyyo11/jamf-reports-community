import Foundation

extension ReportEngine {

    /// In the `state` folder; present once a workspace's mobile snapshots have been rewritten.
    static let lostModeRewriteMarker = "lost-mode-rewrite.done"

    /// Both kinds can hold the text: `mobile-device-inventory-details` is the legacy inventory
    /// snapshot, whose SECURITY section is the same Jamf Pro record. No reader in the app names
    /// the four keys, so their spelling is the one `lostModeTextKeys` already removes.
    private static let lostModeKinds = [MobileFleetService.deviceKind,
                                        MobileFleetService.legacyInventoryKind]

    private struct LostModeTally {
        var rewritten = 0
        var unparsable: [String] = []
        var unreadable: [String] = []
        var writeFailed: [String] = []
        var folderFailed = false

        /// A file that cannot be parsed or can never be read (too large, not regular, a link)
        /// is final: the next pass would fail the same way. Everything else may succeed on a retry.
        var isComplete: Bool {
            unreadable.isEmpty && writeFailed.isEmpty && !folderFailed
        }
    }

    /// Collect's entry: resolves the workspace's data and archive folders, then runs the pass.
    static func rewriteLostModeTextOnce(
        profile: String, workspacePaths: WorkspacePaths.Type,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard let dataDir = try? workspacePaths.dataDir(for: profile) else { return }
        var archive: URL?
        var isArchiveUnknown = false
        if let workspace = ProfileService.workspaceURL(for: profile) {
            let config = SharedConfigPin.effectiveRetention(
                SnapshotRetentionService.loadRetentionConfig(workspace: workspace),
                check: SharedConfigPin.check(profile: profile))
            do {
                if let path = try SnapshotRetentionService.mistypedArchive(in: workspace) {
                    isArchiveUnknown = true
                    warnNotSwept("retention.archive_dir is not used: \(path.reason)", onLine)
                } else {
                    archive = lostModeArchiveRoot(
                        config: config, workspace: workspace, onLine: onLine)
                }
            } catch {
                isArchiveUnknown = true
                warnNotSwept("the archive folder is not known: config.yaml was not read", onLine)
            }
        }
        rewriteLostModeTextOnce(
            dataDir: dataDir, archiveRoot: archive, isArchiveUnknown: isArchiveUnknown,
            onLine: onLine)
    }

    /// The root the retention sweep archives into (`resolvedArchiveRoot`, which falls back to
    /// `_archive` for a refused `archive_dir`), when it resolves inside the workspace;
    /// otherwise nil with one `[warn]`, because a folder outside it is not ours to rewrite.
    static func lostModeArchiveRoot(
        config: RetentionConfig?, workspace: URL,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> URL? {
        let base = workspace.resolvingSymlinksInPath().standardizedFileURL
        let root = SnapshotRetentionService.resolvedArchiveRoot(
            config: config, workspace: workspace, onLine: onLine)
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path == base.path || resolved.path.hasPrefix(base.path + "/") else {
            warnNotSwept("it is outside the workspace", onLine)
            return nil
        }
        return resolved
    }

    private static func warnNotSwept(
        _ why: String, _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        onLine(.init(timestamp: Date(), level: .warn,
            text: "[warn] lost-mode rewrite: the snapshot archive was not checked because "
                + "\(why); old mobile snapshots there may still hold lost-mode text"))
    }

    /// Snapshots written before 2.11, or by a peer Mac on an older build, still hold the lost-mode text `saveCollectedPayload` now
    /// drops, and the folder can sit in a shared workspace. Rewrites each such snapshot in place,
    /// with the reducer collect uses: every file until the marker is written, then only files
    /// whose filename stamp is on or after the marker's day, which each complete pass moves to today. Not a source: it records no failure and
    /// logs no `[partial]`. The marker is written only when no file was unreadable or failed to
    /// write and no folder was refused or unlistable; those retry on the next collect. A file
    /// that cannot be used (not JSON, over the size limit, not a regular file, or a link) is
    /// warned about and not retried. The file's mtime changes and a link
    /// swapped in after the folder check is not caught, as in `saveSnapshot`. The stamp-before-
    /// write ordering assumes `JSONSerialization` with sorted keys gives the same bytes on the
    /// next pass; a peer Mac on another macOS that formats doubles differently would leave a
    /// permanent `.mismatch`. After a crash between the stamp and the write, a generate with no
    /// collect in between refuses on that file until the next collect repairs it.
    static func rewriteLostModeTextOnce(
        dataDir: URL, archiveRoot: URL?, isArchiveUnknown: Bool = false, now: Date = Date(),
        limit: Int = BoundedFile.inventoryLimit,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard let stateDir = WorkspacePaths.confinedFolderOrWarn(
            ["state"], under: dataDir, onLine: onLine) else { return }
        let marker = stateDir.appendingPathComponent(lostModeRewriteMarker)
        // After the marker, only files stamped on or after its day are checked: an older build
        // on a peer Mac keeps writing the text. A future marker counts as today and an unreadable one skips nothing.
        let cutoff = BoundedFile.stateText(marker).flatMap {
            SummaryJSONParser.dateFormatter.date(
                from: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        }.map { min($0, Calendar.current.startOfDay(for: now)) }

        // An archive that is not known now is looked at by a later pass: no marker.
        var tally = LostModeTally(folderFailed: isArchiveUnknown)
        for kind in lostModeKinds {
            if let dir = WorkspacePaths.confinedFolderOrWarn(
                [kind], under: dataDir, onLine: onLine) {
                rewriteLostModeFolder(
                    dir, root: dataDir, label: kind, limit: limit, since: cutoff, tally: &tally)
            } else {
                tally.folderFailed = true
            }
            guard let archiveRoot else { continue }
            do {
                let dir = try WorkspacePaths.confinedFolder(
                    ["jamf-cli-data", kind], under: archiveRoot)
                rewriteLostModeFolder(
                    dir, root: archiveRoot, label: "archive/\(kind)", limit: limit,
                    since: cutoff, tally: &tally)
            } catch {
                tally.folderFailed = true
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] lost-mode rewrite: archive/\(kind) is not used: "
                        + "\(WorkspacePaths.refusal(of: error))"))
            }
        }
        report(tally, onLine)
        // Rewritten after every complete pass, so the next one reads only files stamped since today.
        guard tally.isComplete else { return }
        do {
            try FileManager.default.createDirectory(
                at: stateDir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try AtomicInstall.write(
                Data(SummaryJSONParser.dateFormatter.string(from: now).utf8), to: marker,
                mode: 0o600)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] lost-mode rewrite marker not written: "
                    + "\(error.englishDescription)"))
        }
    }

    private static func report(
        _ tally: LostModeTally, _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        func warn(_ names: [String], _ what: String) {
            guard !names.isEmpty else { return }
            // File names are peer-chosen: displayText strips line breaks that could forge a line.
            let shown = names.sorted().prefix(10).map(ConfigSchema.displayText)
                .joined(separator: ", ")
            let more = names.count > 10 ? " and \(names.count - 10) more" : ""
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] lost-mode rewrite: \(names.count) mobile device snapshot(s) "
                    + "\(what): \(shown)\(more)"))
        }
        warn(tally.unparsable, "cannot be read or parsed and may still contain lost-mode "
            + "text; delete or replace them (they are rechecked only while another failure "
            + "keeps this pass from finishing)")
        warn(tally.unreadable, "could not be read; will retry on the next collect")
        warn(tally.writeFailed, "could not be rewritten; will retry on the next collect")
        if tally.rewritten > 0 {
            onLine(.init(timestamp: Date(), level: .info,
                text: "[info] removed lost-mode text from \(tally.rewritten) mobile device "
                    + "snapshots"))
        }
    }

    /// Each key as JSON writes it, quoted, so `lostModeEnabled` does not match.
    private static let lostModeTextKeyBytes = lostModeTextKeys.map { Data("\"\($0)\"".utf8) }

    /// This pass has always read an evicted cloud placeholder (downloading it) and rewritten it;
    /// it keeps doing so rather than holding its marker on one.
    static let lostModeDependencies: SnapshotRewriteWalk.Dependencies = {
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.downloadsPlaceholders = true
        return deps
    }()

    private static func rewriteLostModeFolder(
        _ dir: URL, root: URL, label: String, limit: Int, since: Date?,
        tally: inout LostModeTally
    ) {
        let listing: SnapshotRewriteWalk.Folder
        switch SnapshotRewriteWalk.list(dir: dir, limit: .max) {
        case .files(let listed): listing = listed
        case .missing: return
        case .folderFailed, .tooManyEntries:
            tally.folderFailed = true
            return
        }
        for file in listing.files {
            if let since {
                guard let stamp = CloudStorage.snapshotTimestamp(of: file), stamp >= since else {
                    continue
                }
            }
            let name = "\(label)/\(file.lastPathComponent)"
            let outcome = SnapshotRewriteWalk.rewrite(
                file: file, in: listing, root: root, limit: limit,
                // Most files carry none of the four keys (`lostModeEnabled` stays: test names).
                prefilter: { data in lostModeTextKeyBytes.contains { data.range(of: $0) != nil } },
                reduce: { droppingLostModeText($0, sortedKeys: true) },
                keepModificationDate: false, dependencies: lostModeDependencies)
            switch outcome {
            case .unchanged: break
            case .rewritten: tally.rewritten += 1
            case .skippedPermanent: tally.unparsable.append(name)
            case .unreadable, .placeholder: tally.unreadable.append(name)
            case .writeFailed, .fileChanged: tally.writeFailed.append(name)
            case .folderFailed: tally.folderFailed = true
            }
        }
    }
}
