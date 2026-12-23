import Foundation

/// Filesystem utilities shared across workspace-reading services.
///
/// Every snapshot picker in the app resolves "newest" through this one rule.
/// It used to be duplicated: four readers (`CoreDashboard.loadLatestJSONData`,
/// `HtmlReport.loadJSON`, the Protect picker, `DeviceInventoryService`) kept
/// their own mtime-ordered copies, so on a synced workspace — where the
/// provider re-stamps mtimes and leaves `… 2.json` conflict copies — the
/// workbook and the dashboards read different days with no error shown.
extension FileManager {

    /// Returns the URL of the newest `.json` file in `dir`, or nil if the
    /// directory doesn't exist, can't be read, or contains no JSON files.
    /// Skips hidden files.
    ///
    /// Epic #103: entries are canonicalized and must stay inside `dir`, so a
    /// symlink planted in a snapshot directory cannot point readers at a file
    /// outside the workspace.
    static func newestJSONFile(in dir: URL) -> URL? {
        newestSnapshot(inDirectory: dir, extensions: ["json"])
    }

    /// Newest snapshot file in `dir`. Same rule as `newestJSONFile` — the two
    /// names are kept because callers read differently (one is "any JSON in
    /// this dir", the other "the snapshot for this kind"), but they must never
    /// disagree about which file is newest.
    static func newestSnapshotFile(in dir: URL) -> URL? {
        newestSnapshot(inDirectory: dir, extensions: ["json"])
    }

    /// Newest `.html` snapshot in `dir`, by the same rule. jamf-cli's `dashboard`
    /// is the one kind saved as a page rather than JSON.
    static func newestHTMLSnapshot(in dir: URL) -> URL? {
        newestSnapshot(inDirectory: dir, extensions: ["html"])
    }

    /// "<name>: not a regular file" when the newest `fileExtension` entry by stamp in `dir` is a
    /// link, folder or other non-regular file. The pickers above drop a link that resolves
    /// outside `dir`, so one planted at the newest stamp would read as "never collected"; a
    /// caller that claims something about the cache (the collect's "using cached" note, the
    /// dashboard section) asks this first. A screen that only reads data keeps the drop, unless
    /// it asks `isUnreadableSnapshotFolder` as Security Posture, Compliance Posture and the
    /// Scoring card do: a refused link is not data. A link that stays inside `dir` is reported
    /// too, though the pickers would have resolved it: nothing here writes one. The listing
    /// follows a folder swapped for a link after the caller confined it; nothing is opened,
    /// only the newest name is read.
    static func plantedNewestSnapshot(in dir: URL, fileExtension: String) -> String? {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        guard let newest = newestSnapshot(
                among: entries.filter { $0.pathExtension.lowercased() == fileExtension }),
              !isRegularFile(newest) else { return nil }
        return ConfigSchema.displayText(newest.lastPathComponent) + ": not a regular file"
    }

    /// Whether something is there at the kind folder `dir` and it cannot be read as a snapshot
    /// folder: a link or a plain file where the folder should be, a folder that cannot be
    /// listed, or a newest `fileExtension` entry that is not a regular file. A reader that
    /// would otherwise say "none collected" for such a folder asks this first. Nothing there at
    /// all is not unreadable: that is a folder never collected into. `entries: false` asks only
    /// about the folder itself (a link, a plain file, a folder that cannot be listed), not about
    /// its newest entry.
    static func isUnreadableSnapshotFolder(
        _ dir: URL, fileExtension: String = "json", entries: Bool = true
    ) -> Bool {
        guard let why = unreadableSnapshotFolderReason(
            dir, fileExtension: fileExtension, entries: entries)
        else {
            return false
        }
        // The screen says only that the folder is not used; this names which check failed.
        AppLogger.event(
            .ui, .notice,
            "\(ConfigSchema.displayText(dir.lastPathComponent)) is not read as a snapshot "
                + "folder: \(why)")
        return true
    }

    /// `isUnreadableSnapshotFolder` for the folder of each spelling of one kind under `dataDir`:
    /// the question a report asks before it says a kind was never collected. The freshness sweep
    /// does not ask it: a fresh collect does not repair a link where the folder should be.
    /// A plain file beside a spelling that has a snapshot is skipped by the pick, as it is here.
    static func hasUnreadableSnapshotFolder(kinds: [String], in dataDir: URL) -> Bool {
        let refused = kinds.filter {
            isUnreadableSnapshotFolder(dataDir.appendingPathComponent($0, isDirectory: true))
        }
        guard !refused.isEmpty else { return false }
        return !(refused.allSatisfy { isRegularFile(dataDir.appendingPathComponent($0)) }
            && CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir) != nil)
    }

    /// `hasUnreadableSnapshotFolder` for a report that reads the one newest snapshot of a kind, as
    /// the audit does: a snapshot that can be picked, from either layout and any spelling, is the
    /// file the reader opens and says it refused, so a link or plain file at another spelling's
    /// folder, or an older entry that is not a file, does not make a good audit unread. The
    /// folders are asked about only when nothing can be picked, except `current`, the spelling the
    /// app collects into: a link, a plain file or an unlistable folder there means a collect
    /// cannot land, so an older file elsewhere is not today's audit, and it is asked first so
    /// the log names the folder. A failure scan keeps the plain question: a link at its folder
    /// hides files an older spelling's must not stand in for.
    static func hasUnreadableSnapshotFolderWithNothingPicked(
        kinds: [String], current: String, in dataDir: URL
    ) -> Bool {
        if isUnreadableSnapshotFolder(
            dataDir.appendingPathComponent(current, isDirectory: true), entries: false) {
            return true
        }
        return CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir) == nil
            && hasUnreadableSnapshotFolder(kinds: kinds, in: dataDir)
    }

    private static func unreadableSnapshotFolderReason(
        _ dir: URL, fileExtension: String, entries: Bool
    ) -> String? {
        kindFolderProblem(dir)
            ?? (entries ? plantedNewestSnapshot(in: dir, fileExtension: fileExtension) : nil)
    }

    /// Why `dir`, a kind folder, cannot be listed as one: it is a link or a plain file, or it
    /// cannot be listed. Nil for a folder that is not there, which is a kind never collected.
    static func kindFolderProblem(_ dir: URL) -> String? {
        var info = stat()
        // ENOTDIR: a folder above `dir` is a plain file, so the data folder is not one.
        guard lstat(dir.path, &info) == 0 else {
            return errno == ENOENT ? nil : "it cannot be inspected"
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return "it is not a folder" }
        guard snapshotFolderEntries(in: dir, includingPropertiesForKeys: nil) != nil else {
            return "it cannot be listed"
        }
        return nil
    }

    /// `lstat`, so a link is not followed.
    static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// The date of the newest snapshot among `urls`, as every freshness check dates it: regular
    /// files only (`lstat`, so a planted link counts for nothing), the pickers' exclusions
    /// (manifest, conflict copy, `.partial`), the stamp in the name before the mtime, and a file
    /// dated further ahead of `now` than its kind allows (`CloudStorage.futureStampLimit` for a stamp, `SharedWorkspace.clockSkewTolerance` for an mtime) left out, since a peer
    /// can name or touch one for the year 2999 and make a folder look fresh for good.
    static func newestSnapshotDate(among urls: [URL], now: Date = Date()) -> Date? {
        let candidates = urls.filter { url in
            guard isRegularFile(url), let date = snapshotDate(of: url, now: now) else { return false }
            // A stamp is local time in any zone; an mtime is absolute, so it gets no zone slack.
            let limit = CloudStorage.snapshotTimestamp(of: url) == nil
                ? SharedWorkspace.clockSkewTolerance : CloudStorage.futureStampLimit
            return date.timeIntervalSince(now) <= limit
        }
        return newestSnapshot(among: candidates, now: now).flatMap { snapshotDate(of: $0, now: now) }
    }

    /// Shared body: enumerate, confine to `dir`, filter, order. The candidate comes back as
    /// `dir` as given plus the entry's name, never as the resolved target, so a link at the
    /// newest name reaches the reader as a link and is refused there (`BoundedFile` opens with
    /// `O_NOFOLLOW`). A `dir` that is itself a link is no snapshot folder at all.
    private static func newestSnapshot(inDirectory dir: URL, extensions: Set<String>) -> URL? {
        guard let files = snapshotFolderEntries(in: dir) else { return nil }
        let dirPrefix = dir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let confined = files
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .filter {
                $0.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(dirPrefix)
            }
            .map { dir.appendingPathComponent($0.lastPathComponent) }
        return newestSnapshot(among: confined)
    }

    /// The entries of a snapshot kind folder: nil when `dir` is missing, unreadable or itself a
    /// link, so every listing of a kind folder applies the one rule the pickers do. (The data
    /// folder above the kind folders may be a link; a kind folder may not.)
    static func snapshotFolderEntries(
        in dir: URL,
        includingPropertiesForKeys keys: [URLResourceKey]? = [.contentModificationDateKey],
        options: DirectoryEnumerationOptions = [.skipsHiddenFiles]
    ) -> [URL]? {
        guard !isLink(dir) else { return nil }
        return try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: options)
    }

    /// `lstat` says `url` is a symbolic link.
    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    /// The newest snapshot file for `kind` under `dataDir`, from its subdirectory and the flat
    /// `<kind>_*.json` pattern. The shared picker decides which is newest, so an HTML report, the
    /// workbook and the freshness sweep never read different days.
    static func newestSnapshotURL(kind: String, in dataDir: URL) -> URL? {
        CoreDashboard.newestSnapshot(names: [kind], dataDir: dataDir)
    }

    /// The newest snapshot across `kinds` (one kind saved under several spellings) is there and is
    /// not a list of rows: unreadable, truncated, `null` (a kind whose empty answer is `[]`), an
    /// object or a scalar. Only the newest file is asked, so an older spelling's damaged file
    /// does not mark a newer clean one. The one answer the HTML report ("not read") and the
    /// freshness sweep (not fresh, so replace it) both ask.
    static func newestSnapshotIsNotAList(kinds: [String], in dataDir: URL) -> Bool {
        guard let url = CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir) else {
            return false
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(url, kind: kinds, inside: dataDir),
              let object = try? JSONSerialization.jsonObject(
                with: data, options: .fragmentsAllowed)
        else { return true }
        return !(object is [[String: Any]])
    }

    /// Newest of an arbitrary candidate list, applying the same exclusions and
    /// the same ordering. Readers that assemble candidates themselves (several
    /// scan a kind subdirectory *and* a flat `<kind>_*.json` pattern) call this
    /// so they cannot drift from the directory helpers above.
    static func newestSnapshot(among urls: [URL], now: Date = Date()) -> URL? {
        urls.filter(isSelectableSnapshot)
            .map { (url: $0, key: SnapshotOrderKey($0, now: now)) }
            .max { $0.key.isOlder(than: $1.key) }?.url
    }

    /// Filename-level exclusions every snapshot picker applies before ordering.
    ///
    /// - `manifest.json` is integrity metadata, never data — and `ReportEngine`
    ///   writes it *after* the snapshot it describes, so it is always the newest
    ///   `.json` by mtime. Without this, enabling `jamf_cli.require_manifest`
    ///   would resolve every kind to the manifest and read zero rows.
    /// - A sync provider's conflict copy (`computers_… 2.json`) parses as valid
    ///   JSON and carries a fresh mtime, so it would outrank the real snapshot.
    /// - A `.partial` file is a staging artifact of an interrupted write.
    static func isSelectableSnapshot(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.lowercased() != SnapshotManifest.fileName
            && !name.contains(".partial")
            && !CloudStorage.isLikelySyncConflict(name)
    }

    /// Ordering for every snapshot picker: the canonical timestamp in the
    /// FILENAME wins, because on a synced volume the file provider re-stamps
    /// mtimes when it materializes a file. A stamped file always beats an
    /// unstamped one, and mtime only separates two files that both lack a stamp
    /// — which preserves the prior behaviour for non-snapshot directories and
    /// for the inventory CSV, whose export names carry no canonical stamp.
    /// (Bool isn't Comparable, so this can't be a tuple compare.)
    static func isOlderSnapshot(_ lhs: URL, than rhs: URL, now: Date = Date()) -> Bool {
        SnapshotOrderKey(lhs, now: now).isOlder(than: SnapshotOrderKey(rhs, now: now))
    }

    /// `items` in `isOlderSnapshot` order, each name parsed once: a sort that asked
    /// `isOlderSnapshot` per comparison parsed two filenames every time.
    static func sortedBySnapshotAge<T>(
        _ items: [T], newestFirst: Bool = false, now: Date = Date(), url: (T) -> URL
    ) -> [T] {
        items.map { (item: $0, key: SnapshotOrderKey(url($0), now: now)) }
            .sorted { newestFirst ? $1.key.isOlder(than: $0.key) : $0.key.isOlder(than: $1.key) }
            .map(\.item)
    }

    /// What `isOlderSnapshot` compares, read from one file once.
    private struct SnapshotOrderKey {
        /// The filename stamp, nil when there is none or it is too far ahead to trust.
        let stamp: Date?
        /// Separates equal stamps and unstamped files: `snapshotDate`, `.distantPast` without one.
        let tie: Date

        init(_ url: URL, now: Date) {
            if let raw = CloudStorage.snapshotTimestamp(of: url) {
                stamp = raw.timeIntervalSince(now) <= CloudStorage.futureStampLimit ? raw : nil
                tie = stamp ?? .distantPast
            } else {
                stamp = nil
                tie = FileManager.snapshotDate(of: url, now: now) ?? .distantPast
            }
        }

        func isOlder(than other: SnapshotOrderKey) -> Bool {
            switch (stamp, other.stamp) {
            case let (.some(a), .some(b)): return a == b ? tie < other.tie : a < b
            case (.some, .none): return false
            case (.none, .some): return true
            case (.none, .none): return tie < other.tie
            }
        }
    }

    /// The date a snapshot file represents: its filename stamp when it has one,
    /// mtime only when it does not. Freshness captions read this so they cannot
    /// report a sync re-stamp as the collection time of the file being rendered.
    static func snapshotDate(of url: URL) -> Date? { snapshotDate(of: url, now: Date()) }

    static func snapshotDate(of url: URL, now: Date) -> Date? {
        // A stamp the zone spread cannot explain is a lie, not "no stamp": no date, never mtime.
        if CloudStorage.snapshotTimestamp(of: url) != nil {
            return CloudStorage.trustedSnapshotTimestamp(of: url, now: now)
        }
        // An mtime is absolute, so only the clock-skew allowance: one far ahead is no date.
        guard let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate,
              mtime.timeIntervalSince(now) <= SharedWorkspace.clockSkewTolerance else { return nil }
        return mtime
    }
}
