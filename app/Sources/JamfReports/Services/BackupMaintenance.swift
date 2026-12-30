import Foundation

/// Housekeeping for the workspace `backups/` directory:
///
/// - **Retention**: scheduled backups (label prefix `scheduled-`) beyond the
///   newest `defaultKeepCount` are pruned after each scheduled backup run.
///   Manual backups (created from BackupsView, any other label) are never
///   touched — deleting an operator's named backup is not housekeeping.
/// - **Stale temp cleanup**: `CLIBridge.backup` stages into `.tmp-<UUID>`
///   before its atomic rename. An interrupted run (crash, force-quit, jamf-cli
///   hang) strands that directory; production showed one months old. Anything
///   matching the pattern and older than 24 hours is safe to delete.
enum BackupMaintenance {

    /// Scheduled backups kept per profile (mirrors `output.keep_latest_runs`).
    static let defaultKeepCount = 10

    /// Scheduled runs a workspace on synced storage keeps backing up Jamf Pro, with the choice
    /// still open, before the backup skips it (`ProBackup.plan`).
    static let graceRunsBeforeAsking = 3

    /// Age past which an orphaned `.tmp-*` staging dir is considered abandoned.
    static let staleTempAge: TimeInterval = 86_400  // 24 hours

    /// What the profile's config.yaml says about sharing (`ConfigLoader.sharedWorkspaceSwitch`).
    /// `unreadable` is a file that exists but cannot be read or that the full decode rejects:
    /// treated as shared, since the folder may be, and said so, since it may be a local disk.
    private enum SharedWorkspaceReading { case shared, notShared, unreadable }

    private static func sharedWorkspaceReading(profile: String) -> SharedWorkspaceReading {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return .notShared }
        func decodes() -> Bool {
            do {
                _ = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
                return true
            } catch {
                return false
            }
        }
        switch ConfigLoader.sharedWorkspaceSwitch(workspace: workspace) {
        case nil: return .notShared
        case .enabled?: return .shared
        // Only an explicit true counts here, the auto case is the path check below. A file the
        // full decode rejects may still say the folder is shared, so it is not read as "not".
        case .disabled? where decodes(): return .notShared
        case .disabled?, .unreadable?: break
        }
        // Reading a config that exists but will not load as "not shared" would unscope the prune
        // and could delete another Mac's backups; keeping more is the safe failure.
        AppLogger.collect.warning(
            "BackupMaintenance: config.yaml unreadable, treating storage as shared")
        return .unreadable
    }

    /// Why `backupsRoot` counts as shared with other Macs, or nil for local storage.
    /// `CloudStorage.sharedStorage` (a sync-provider path, a volume that is not local, a sync
    /// daemon's marker) and `shared_workspace.enabled: true` each suffice: pruning wrongly
    /// scoped to this Mac only keeps backups, while pruning wrongly unscoped deletes another
    /// Mac's.
    static func sharedStorageDescription(
        _ backupsRoot: URL, profile: String,
        volumeIsLocal: @Sendable (URL) -> Bool?,
        syncProbe: CloudStorage.SyncProbe = .live,
        pinnedIsShared: Bool = false,
        appSupport: URL = AppSupport.directory()
    ) -> String? {
        sharedStoragePlace(
            backupsRoot, profile: profile, volumeIsLocal: volumeIsLocal, syncProbe: syncProbe,
            pinnedIsShared: pinnedIsShared, appSupport: appSupport)?.log
    }

    /// Where the shared folder is: `log` in English for logs and for the run reason a skip is
    /// compared against, `screen` in the reader's language for a sentence on screen.
    struct SharedPlace: Sendable, Equatable {
        let log: String
        let screen: String
    }

    /// `sharedStorageDescription` with the text for the screen beside the log text.
    static func sharedStoragePlace(
        _ backupsRoot: URL, profile: String,
        volumeIsLocal: @Sendable (URL) -> Bool?,
        syncProbe: CloudStorage.SyncProbe = .live,
        pinnedIsShared: Bool = false,
        appSupport: URL = AppSupport.directory()
    ) -> SharedPlace? {
        if let storage = CloudStorage.sharedStorage(
            for: backupsRoot, volumeIsLocal: volumeIsLocal, syncProbe: syncProbe) {
            if case .syncMarker = storage {
                return SharedPlace(
                    log: "in \(storage.displayName)", screen: L("in a folder a sync tool manages"))
            }
            return SharedPlace(
                log: "on \(storage.displayName)", screen: L("on \(storage.localizedName)"))
        }
        // A peer can write `shared_workspace.enabled: false`, or break the file, to make a shared
        // workspace look local; a pin on this Mac (`SharedConfigPin.appliesTo`) says it was shared.
        if pinnedIsShared, SharedConfigPin.hasPin(profile: profile, appSupport: appSupport) {
            return sharedWorkspacePlace
        }
        switch sharedWorkspaceReading(profile: profile) {
        case .shared: return sharedWorkspacePlace
        case .unreadable:
            return SharedPlace(
                log: unreadableConfigPlace,
                screen: L("treated as shared while config.yaml cannot be read"))
        case .notShared: return nil
        }
    }

    private static var sharedWorkspacePlace: SharedPlace {
        SharedPlace(log: "in a shared workspace", screen: L("in a shared workspace"))
    }

    /// The place text for a workspace treated as shared only because its config.yaml cannot be
    /// read: no claim about the disk, which may be local.
    static let unreadableConfigPlace = "treated as shared while config.yaml cannot be read"

    /// Whether a backup with this label counts as a scheduled one: for the clean-up, for the few
    /// that run while the shared-storage choice is open, and for the label a person may type.
    /// Upper and lower case differ.
    static func isScheduledLabel(_ label: String?) -> Bool {
        label?.hasPrefix("scheduled-") == true
    }

    /// `yyyyMMdd` stamp for scheduled-backup labels.
    static func dateStamp(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: now)
    }

    /// Delete scheduled backups beyond the newest `keep`, oldest first.
    ///
    /// "Scheduled" is determined by the manifest.json label having the
    /// `scheduled-` prefix — directory names are timestamps and carry no
    /// origin information.
    ///
    /// This is the only unconditional `removeItem` in the app's housekeeping,
    /// so it is deliberately fail-safe in three ways:
    ///
    /// 1. **Ordering comes from the directory NAME**, never mtime. The names
    ///    are `yyyyMMddTHHmmss`; a sync provider re-stamps directory mtimes
    ///    when it materializes children, which would scramble the sort and
    ///    delete the newest backups instead of the oldest.
    /// 2. **Any unparseable name aborts the whole prune.** If we cannot order
    ///    every candidate confidently we delete none of them — growing the
    ///    backups directory is recoverable, deleting the wrong one is not.
    /// 3. **On shared storage, only this machine's own backups are pruned.**
    ///    A shared folder holds every Mac's backups, so an unscoped prune would
    ///    spend this machine's `keep` budget on other people's work and cut
    ///    everyone's retention. Shared means `CloudStorage.sharedStorage` or
    ///    `shared_workspace.enabled: true`. Ownership comes from the
    ///    `.jrc-host` stamp written beside each backup; anything without one — a pre-2.7.0
    ///    backup, or another Mac's — is left alone, because we only delete what
    ///    we can prove is ours. Local storage keeps the original unscoped
    ///    behaviour: there is one writer by definition, and scoping it would
    ///    silently stop pruning every existing single-Mac install.
    ///
    /// A fourth rule (2.11): a backup whose manifest records a partial or failed Jamf
    /// Protect part is left out of the candidates until a newer candidate's Protect part is
    /// complete; from then on it is counted and pruned like any other. A backup whose Jamf
    /// Pro part failed or was skipped (2.12) is held by the same rule, and has `keep` places of
    /// its own (3.0), so it never takes one from a Jamf Pro backup: where Jamf Pro is declined,
    /// every backup is one of these. One without files takes no place and goes; another goes too
    /// once it is older than the oldest of `keep` Jamf Pro backups, or it would stay for good when
    /// those are made again. One recording `BackupProductResult.noJamfProReason` (a Jamf School
    /// workspace's) is counted like any other. At most `keep` (and at least `maxHeldBackups`) are
    /// held; older ones are released the same way.
    ///
    /// A fifth rule: the newest backup whose Jamf Pro part is complete and the newest whose Protect
    /// part is are never removed, and while no backup's Jamf Pro part is complete, none that cannot
    /// be judged is. A Jamf School workspace has no Jamf Pro, so neither of the Jamf Pro rules
    /// applies to it. Returns the sentence a partial backup's card and log carry.
    static let maxHeldBackups = 10

    @discardableResult
    static func pruneScheduledBackups(
        profile: String,
        keep: Int,
        now: Date = Date(),
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil,
        volumeIsLocal: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume,
        syncProbe: CloudStorage.SyncProbe = .live
    ) -> String? {
        guard let backupsRoot = backupsRoot(for: profile) else { return nil }
        let sharedWhere = sharedStorageDescription(
            backupsRoot, profile: profile, volumeIsLocal: volumeIsLocal, syncProbe: syncProbe,
            pinnedIsShared: true)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: backupsRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var candidates = entries.filter { url in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            return isDir && isScheduledLabel(manifestLabel(of: url))
        }

        if let sharedWhere {
            let mine = candidates.filter { ownerHostID(of: $0) == SharedWorkspace.currentHost.id }
            let others = candidates.count - mine.count
            if others > 0 {
                onLine?(.init(
                    timestamp: Date(), level: .info,
                    text: "[info] backups are \(sharedWhere) — pruning only this "
                        + "Mac's \(mine.count) scheduled backup(s); leaving \(others) belonging "
                        + "to another machine (or made before ownership was recorded)."
                ))
            }
            candidates = mine
        }

        let stamped = candidates.compactMap { url -> (url: URL, key: (Date, Int))? in
            guard let parsed = CloudStorage.backupDirectoryTimestamp(
                name: url.lastPathComponent
            ) else {
                return nil
            }
            return (url, (parsed.date, parsed.sequence))
        }
        guard stamped.count == candidates.count else {
            let unparseable = candidates.count - stamped.count
            onLine?(.init(
                timestamp: Date(), level: .warn,
                text: "[warn] \(unparseable) backup folder(s) have non-standard names — "
                    + "skipping prune so none are deleted out of order."
            ))
            return nil
        }

        // Neither counted nor removed: counted, it would hold a place no real backup can take back.
        let current = stamped.filter { !isDatedAhead($0.url, manifestObject(of: $0.url), now: now) }
        if current.count < stamped.count {
            onLine?(.init(
                timestamp: Date(), level: .warn,
                text: "[warn] \(stamped.count - current.count) backup folder(s) dated in the future "
                    + "are not counted and not removed. Check the date on the Mac that made them."
            ))
        }

        // A backup whose Protect part is partial or failed is the only copy of what did land,
        // so retention neither counts nor removes it until a newer Protect part completes. One
        // whose Jamf Pro part failed or was skipped holds only Protect objects: held the same
        // way, then kept in places of its own, so a run of Jamf Pro failures or skips never
        // displaces the newest Jamf Pro backups.
        var newerProtectComplete = false
        var held = 0
        var released = 0
        var superseded: [(url: URL, rank: Int)] = []
        var protectOnly = 0
        // Counted like any other backup from here on; one without a Jamf Pro part has its rank
        // among those like it, or none (nil: the folder holds Jamf Pro files).
        func release(_ url: URL, proMissing: Bool, rank: Int?) -> Bool {
            guard proMissing else { return true }
            // A manifest edited to say failed must not get a Jamf Pro backup removed.
            guard let rank else {
                onLine?(.init(
                    timestamp: Date(), level: .warn,
                    text: "[warn] backup \(url.lastPathComponent): manifest says the "
                        + "Jamf Pro part failed or was skipped but the folder holds Jamf Pro "
                        + "files — kept"
                ))
                return false
            }
            superseded.append((url, rank))
            return false
        }
        let newestFirst = current
            .sorted { lhs, rhs in
                lhs.key.0 == rhs.key.0 ? lhs.key.1 > rhs.key.1 : lhs.key.0 > rhs.key.0
            }
            .map(\.url)
        let scheduled = newestFirst
            .filter { url in
                let protect = BackupProductResult.protect(inBackup: url)
                // A Jamf School backup is Protect alone and counts as an ordinary backup.
                let pro = BackupProductResult.pro(inBackup: url)
                let proMissing = pro?.leavesNoJamfProBackup == true && pro?.isNoJamfPro != true
                var rank: Int?
                if proMissing, holdsOnlyProtectPart(url) {
                    let manifest = manifestObject(of: url) ?? [:]
                    let hasFiles = isRecoveryPoint(url, manifest, now: now)
                    if hasFiles { protectOnly += 1 }
                    // One without files takes no place and gets none.
                    rank = hasFiles ? protectOnly : .max
                }
                defer { if protect?.isComplete == true { newerProtectComplete = true } }
                if newerProtectComplete { return release(url, proMissing: proMissing, rank: rank) }
                guard protect?.keepsBackupFromPruning == true || proMissing else { return true }
                // Only the newest few are held, so a Protect part that fails every day cannot
                // keep every backup forever.
                guard held < max(keep, maxHeldBackups) else {
                    released += 1
                    return release(url, proMissing: proMissing, rank: rank)
                }
                held += 1
                return false
            }
        if held > 0 {
            onLine?(.init(
                timestamp: Date(), level: .info,
                text: "[info] keeping \(held) scheduled backup(s) with an incomplete Jamf "
                    + "Protect or a failed or skipped Jamf Pro part until a later backup's Jamf "
                    + "Protect part completes."
            ))
        }
        if released > 0 {
            onLine?(.init(
                timestamp: Date(), level: .info,
                text: "[info] \(released) older backup(s) with an incomplete part are past the "
                    + "\(held) held and are kept or pruned as usual."
            ))
        }

        // Only a recovery point takes one of the places. Another folder is left alone until the
        // places are full of newer ones, so it never costs a real backup and never stays for good.
        var kept = 0
        var older: Set<URL> = []
        let expired = scheduled.filter { url in
            if kept >= keep { return true }
            if let manifest = manifestObject(of: url), isRecoveryPoint(url, manifest, now: now) {
                kept += 1
                if kept == keep { older = Set(newestFirst.drop { $0 != url }) }
            }
            return false
        }
        let outranked = superseded.filter { $0.rank > keep || older.contains($0.url) }.map(\.url)

        // The Jamf Pro rules end once the newest `keep` all record no Jamf Pro (Jamf School),
        // so one mistaken run does not drop them.
        func recordsNoJamfPro(_ url: URL) -> Bool {
            BackupProductResult.pro(inBackup: url)?.isNoJamfPro == true
        }
        let hasJamfPro = !newestFirst.prefix(max(keep, 1)).allSatisfy(recordsNoJamfPro)
        let newestComplete = hasJamfPro
            ? newestFirst.first { jamfProContent(of: $0) == .complete } : nil
        let newestProtect = newestFirst.first(where: holdsWholeProtectPart)
        // One that cannot be judged and is newer than the newest complete backup (any, while
        // there is none) may be the newest that restores. So may one that read short above and
        // whole now, as a folder still syncing does; a Protect part marked ok counts for the same.
        let undecided = Set(hasJamfPro ? newestFirst.prefix { $0 != newestComplete } : [])
        let undecidedProtect = Set(newestFirst.prefix { $0 != newestProtect }.filter {
            BackupProductResult.protect(inBackup: $0)?.state == .ok
        })
        var unjudged = 0
        let doomed = (expired + outranked).filter { url in
            if url == newestComplete || url == newestProtect {
                let part = url == newestComplete ? "Jamf Pro" : "Jamf Protect"
                onLine?(.init(
                    timestamp: Date(), level: .info,
                    text: "[info] keeping \(url.lastPathComponent): the newest complete \(part) "
                        + "backup"))
                return false
            }
            let unsettled = undecided.contains(url)
                && [.unknown, .complete].contains(jamfProContent(of: url))
            guard unsettled || undecidedProtect.contains(url) else { return true }
            unjudged += 1
            return false
        }
        if unjudged > 0 {
            onLine?(.init(
                timestamp: Date(), level: .warn,
                text: "[warn] keeping \(unjudged) older backup(s) that may be the newest "
                    + "complete one"))
        }
        let note = completeBackupNote(
            newestComplete, kept: newestFirst.filter { !doomed.contains($0) },
            hasJamfPro: newestFirst.first.map(recordsNoJamfPro) != true)
        if let note, note.newerPartial {
            onLine?(.init(timestamp: Date(), level: .warn, text: "[warn] \(note.text)"))
        }
        for url in doomed {
            do {
                try fm.removeItem(at: url)
                onLine?(.init(
                    timestamp: Date(), level: .info,
                    text: "[info] pruned old scheduled backup \(url.lastPathComponent)"
                ))
            } catch {
                onLine?(.init(
                    timestamp: Date(), level: .warn,
                    text: "[warn] could not prune backup \(url.lastPathComponent): \(error.englishDescription)"
                ))
            }
        }
        return note?.text
    }

    /// A Protect part recorded ok with every object it recorded still on disk.
    private static func holdsWholeProtectPart(_ backup: URL) -> Bool {
        guard let part = BackupProductResult.protect(inBackup: backup), part.state == .ok else {
            return false
        }
        let here = ProtectBackup.objectCounts(
            in: backup.appendingPathComponent(ProtectBackup.folderName))
        return here.values.reduce(0, +) >= max(part.objectTotal, 1)
    }

    /// A failed backup's words for its card; a partial one adds `keptNote`, what is still there.
    static func failureDetail(_ failure: String, exit: Int32, keptNote: String?) -> String {
        [failure, exit == CLIBridge.exitCodePartialFailure ? keptNote : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// Counts follow a colon, so a card stays one a day while the count climbs
    /// (`failureFingerprint` flattens digits, not the words around them).
    private static func completeBackupNote(
        _ complete: URL?, kept: [URL], hasJamfPro: Bool
    ) -> (text: String, newerPartial: Bool)? {
        guard hasJamfPro, !kept.isEmpty else { return nil }
        let newer = kept.prefix { $0 != complete }
            .filter { jamfProContent(of: $0) == .partial }.count
        guard let complete else {
            return ("None of this Mac's scheduled or command-line Jamf Pro backups is known to "
                + "be complete.", newer > 0)
        }
        let day = CloudStorage.backupDirectoryTimestamp(name: complete.lastPathComponent)
            .map { SummaryJSONParser.dateFormatter.string(from: $0.date) }
            ?? complete.lastPathComponent
        let partial = newer > 0 ? " Newer partial backups: \(newer)." : ""
        return ("Newest complete scheduled or command-line Jamf Pro backup on this Mac: "
            + "\(day).\(partial)", newer > 0)
    }

    /// Whether this Mac already made a scheduled backup with a Jamf Pro part in `backups/`: the
    /// workspace relied on them before the choice existed. One with a skipped or failed Jamf Pro
    /// part is not that, and neither is a folder without this Mac's `.jrc-host` stamp. A peer can
    /// plant a folder and read this Mac's host ID from `automation/hosts`, so a backup schedule
    /// that succeeded here, on record in this Mac's own state, must back it up.
    static func hasScheduledJamfProBackup(
        profile: String,
        backupRanHere: (String) -> Bool = thisMacRanABackupSchedule(covering:)
    ) -> Bool {
        guard backupRanHere(profile),
              let root = backupsRoot(for: profile),
              let folders = finishedFolders(in: root) else { return false }
        return folders.contains { url in
            isScheduledLabel(manifestLabel(of: url))
                && ownerHostID(of: url) == SharedWorkspace.currentHost.id
                && BackupProductResult.pro(inBackup: url)?.leavesNoJamfProBackup != true
        }
    }

    /// Whether a backup schedule covering `profile` has succeeded on this Mac (`TickState`, which
    /// no peer can write). It asks for the scope as it is now, on or off: one that is
    /// not known to hold this workspace is no sign that it relied on backups. The limit of this
    /// answer: a success is kept by the schedule's label alone, so it can date from before
    /// the workspace was added or let back in, or from another mode under the same name.
    static func thisMacRanABackupSchedule(covering profile: String) -> Bool {
        let succeeded = TickState.load().lastSucceeded
        return WorkspaceStore.loadSchedules(baseProfile: profile).contains { schedule in
            guard schedule.mode == .backup, schedule.covers(profile),
                  let label = schedule.launchAgentLabel else { return false }
            return succeeded[label] != nil
        }
    }

    /// This Mac's enabled backup schedules that back `profile` up: its own, or an all-profiles or
    /// listed one that does not exclude it. A schedule scoped by a group filter is left out, as
    /// its members are not known here. Unlike `thisMacRanABackupSchedule` this asks what is
    /// scheduled, not what has run.
    static func backupSchedules(
        covering profile: String, in schedules: [Schedule]
    ) -> [Schedule] {
        schedules.filter { $0.mode == .backup && $0.runs(for: profile) }
    }

    /// What is at `profile`'s `backups/`. Every reader that says "no backup" asks this first.
    enum BackupsFolder: Equatable, Sendable {
        /// The workspace is not there, as with a share that is not mounted, or the folder did not
        /// answer for a reason that can pass. Nothing is known of its backups.
        case away
        /// The workspace is there and has none yet.
        case notMade
        /// It is a link, not a folder, or this Mac may not open it: no backup can be kept in it,
        /// and none it holds can be seen, until someone puts it right.
        case unusable
        case usable(URL)
    }

    static func backupsFolder(for profile: String) -> BackupsFolder {
        guard let workspace = ProfileService.workspaceURL(for: profile),
              FileManager.default.fileExists(atPath: workspace.path) else { return .away }
        func refused(_ code: Int32) -> Bool { code == EACCES || code == EPERM }
        let path = workspace.appendingPathComponent("backups").path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if refused(errno) { return .unusable }
            // The share can go between the two looks, and takes the folder with it.
            return errno == ENOENT && FileManager.default.fileExists(atPath: workspace.path)
                ? .notMade : .away
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return .unusable }
        guard let handle = opendir(path) else { return refused(errno) ? .unusable : .away }
        closedir(handle)
        return backupsRoot(for: profile).map { .usable($0) } ?? .away
    }

    /// Whether a backup's date is past tomorrow, so it comes from a clock that is wrong. One of
    /// these is never the newest backup: it would stand before every real one from then on.
    static func isDatedAhead(_ date: Date, now: Date = Date()) -> Bool {
        date > now.addingTimeInterval(86_400)
    }

    /// The same of a backup's folder, by both dates it has: the one in its name and its manifest's.
    /// A run reads the clock once for each, and either can be the wrong one.
    static func isDatedAhead(
        _ folder: URL, _ manifest: [String: Any]?, now: Date = Date()
    ) -> Bool {
        [BackupRecord.dateInName(folder.lastPathComponent), made(manifest)]
            .contains { date in date.map { isDatedAhead($0, now: now) } ?? false }
    }

    private static func made(_ manifest: [String: Any]?) -> Date? {
        (manifest?["created_at"] as? String).flatMap(ISO8601Time.parse)
    }

    /// Whether a backup can be gone back to: a run finished it with files in it, and its date has
    /// come. The one rule for a place in the clean-up, the size of the next backup and the
    /// missing-backup alert. Which folders the clean-up may remove is its own question.
    static func isRecoveryPoint(
        _ folder: URL, _ manifest: [String: Any], now: Date = Date()
    ) -> Bool {
        (manifest["file_count"] as? Int ?? 0) > 0 && !isDatedAhead(folder, manifest, now: now)
    }

    /// What a backup's Jamf Pro part can be trusted for.
    enum JamfProContent {
        /// jamf-cli reported success, every file the manifest counted is here, and there is
        /// something to restore.
        case complete
        case partial
        /// Every counted file is here and none is Jamf Pro's: it cannot be the last backup.
        case nothing
        /// The manifest records that Jamf Pro failed or was skipped.
        case absent
        /// Everything else, a folder that cannot be listed included.
        case unknown
    }

    /// jamf-cli's list of what it could not export of Jamf Pro, in the backup's root.
    static func hasFailuresFile(_ backup: URL) -> Bool {
        [ProtectBackup.failuresFileName, "_failures.json"].contains {
            FileManager.default.fileExists(atPath: backup.appendingPathComponent($0).path)
        }
    }

    static func jamfProContent(of backup: URL) -> JamfProContent {
        let pro = BackupProductResult.pro(inBackup: backup)
        if pro?.state == .partial || hasFailuresFile(backup) { return .partial }
        if pro?.leavesNoJamfProBackup == true { return .absent }
        let manifest = manifestObject(of: backup) ?? [:]
        let counted = manifest["file_count"] as? Int ?? 0
        let (here, restorable) = fileTally(backup)
        guard counted > 0, here >= counted else { return .unknown }
        guard restorable else { return .nothing }
        return pro?.state == .ok ? .complete : .unknown
    }

    /// The regular files of a backup as `file_count` counted them (hidden ones and the root
    /// manifest left out), and whether any is neither Protect's nor metadata.
    private static func fileTally(_ backup: URL) -> (count: Int, restorable: Bool) {
        let root = backup.resolvingSymlinksInPath()
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return (0, false) }
        var count = 0
        var restorable = false
        for case let url as URL in files {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let inside = url.resolvingSymlinksInPath().pathComponents
                .dropFirst(root.pathComponents.count)
            if inside.count == 1, url.lastPathComponent == "manifest.json" { continue }
            count += 1
            if inside.first != ProtectBackup.folderName, !url.lastPathComponent.hasPrefix("_") {
                restorable = true
            }
        }
        return (count, restorable)
    }

    /// The backups in `root` that hold a Jamf Pro part, whichever Mac made them: a failed or
    /// skipped part, one dated ahead, and a folder whose manifest is missing or names no files (an
    /// interrupted run, or a folder someone put there) are left out. Nil when `root` cannot be
    /// listed.
    static func keptJamfProBackups(
        in root: URL, now: Date = Date()
    ) -> [(url: URL, made: Date)]? {
        finishedFolders(in: root)?.compactMap { url in
            guard let manifest = manifestObject(of: url), isRecoveryPoint(url, manifest, now: now),
                  BackupProductResult.pro(inManifest: manifest)?.leavesNoJamfProBackup != true
            else { return nil }
            let date = BackupRecord.created(
                manifest: made(manifest), name: url.lastPathComponent, modified: mtime(url))
            return isDatedAhead(date, now: now) ? nil : (url, date)
        }
    }

    /// The folders of `root` a backup run finished (staging ones are hidden); nil when it cannot
    /// be listed.
    static func finishedFolders(in root: URL) -> [URL]? {
        let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles])
        return entries?.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
    }

    /// Whether `backup` holds only what a failed or skipped Jamf Pro part leaves: `protect/`, the
    /// manifest
    /// and dotfiles (`.jrc-host`). A folder that cannot be listed does not.
    static func holdsOnlyProtectPart(_ backup: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: backup.path)
        else { return false }
        return names.allSatisfy { $0 == "protect" || $0 == "manifest.json" || $0.hasPrefix(".") }
    }

    /// Post-success housekeeping run by both the `jamf-reports backup` command
    /// (`UtilityCommands`) and the headless `--scheduled-run` path (`HeadlessRun.swift`).
    /// Prunes old scheduled backups and sweeps abandoned `.tmp-*` staging dirs.
    /// Both paths must call this and nothing else — do not inline the two steps
    /// at call sites or they will diverge again. `justFinished` is the folder the run wrote,
    /// nil when it wrote none; only that folder is stamped, never the newest one on disk, which
    /// on shared storage may be a peer's. Returns `pruneScheduledBackups`' sentence.
    @discardableResult
    static func performPostSuccessHousekeeping(
        profile: String,
        justFinished: URL?,
        keep: Int = defaultKeepCount,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> String? {
        // Stamp first: retention below can only scope to this machine on shared
        // storage if the backup that just finished says who made it.
        if let justFinished { stampOwnership(of: justFinished) }
        let note = pruneScheduledBackups(profile: profile, keep: keep, onLine: onLine)
        cleanStaleTempDirs(profile: profile)
        return note
    }

    /// Delete `.tmp-*` staging directories older than `staleTempAge`.
    /// Returns the names of the directories removed (for logging/tests).
    @discardableResult
    static func cleanStaleTempDirs(
        profile: String, now: Date = Date(),
        volumeIsLocal: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume,
        syncProbe: CloudStorage.SyncProbe = .live
    ) -> [String] {
        guard let backupsRoot = backupsRoot(for: profile) else { return [] }
        // Staleness here can only come from mtime — a `.tmp-<UUID>` name carries
        // no timestamp. On synced storage that mtime is the provider's, and the
        // directory may belong to another Mac's in-flight backup, so don't sweep.
        if sharedStorageDescription(
            backupsRoot, profile: profile, volumeIsLocal: volumeIsLocal, syncProbe: syncProbe,
            pinnedIsShared: true) != nil {
            return []
        }
        let fm = FileManager.default
        // .tmp-* dirs are dot-prefixed → must NOT skip hidden files here.
        guard let entries = try? fm.contentsOfDirectory(
            at: backupsRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: []
        ) else { return [] }

        var removed: [String] = []
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix(".tmp-"),
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  now.timeIntervalSince(mtime(url)) >= staleTempAge else {
                continue
            }
            do {
                try fm.removeItem(at: url)
                removed.append(name)
                AppLogger.cli.info(
                    "BackupMaintenance: removed abandoned staging dir \(name, privacy: .private)"
                )
            } catch {
                AppLogger.cli.warning(
                    "BackupMaintenance: could not remove \(name, privacy: .private): \(error.englishDescription, privacy: .private)"
                )
            }
        }
        return removed
    }

    // MARK: - Private

    static func backupsRoot(for profile: String) -> URL? {
        guard let workspace = ProfileService.workspaceURL(for: profile),
              let root = WorkspacePaths.confinedFolderOrWarn(["backups"], under: workspace)
        else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir),
              isDir.boolValue else {
            return nil
        }
        return root
    }

    /// The `label` field from a backup directory's manifest.json, or nil.
    /// Filename of the ownership stamp written beside a scheduled backup.
    static let ownerStampName = ".jrc-host"

    /// Record which machine produced `backupDir`.
    ///
    /// Best-effort: a backup without a stamp is simply never auto-pruned on
    /// shared storage, which is the safe direction.
    static func stampOwnership(of backupDir: URL) {
        let url = backupDir.appendingPathComponent(ownerStampName)
        try? AtomicInstall.write(Data(SharedWorkspace.currentHost.id.utf8), to: url, mode: 0o600)
    }

    /// Host id recorded for `backupDir`, or nil when unstamped.
    static func ownerHostID(of backupDir: URL) -> String? {
        let url = backupDir.appendingPathComponent(ownerStampName)
        guard let data = try? BoundedFile.read(url, limit: 512, followSymlinks: false),
              let id = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func manifestLabel(of backupDir: URL) -> String? {
        manifestObject(of: backupDir)?["label"] as? String
    }

    private static func manifestObject(of backupDir: URL) -> [String: Any]? {
        let manifestURL = backupDir.appendingPathComponent("manifest.json")
        guard let data = try? BoundedFile.read(
                manifestURL, limit: BoundedFile.documentLimit, followSymlinks: false)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func mtime(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }
}
