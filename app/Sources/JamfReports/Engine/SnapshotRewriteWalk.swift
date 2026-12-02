import Foundation

/// The folder listing and one-file rewrite every in-place snapshot pass shares. Each pass owns
/// its loop (order, stop checks, what it logs); this type owns confinement of the read, the
/// manifest ordering and the write.
enum SnapshotRewriteWalk {
    /// A listed folder and the identity it had then, which `rewrite` checks again before it
    /// reads, stamps and writes, so a folder swapped for a link after listing is never used.
    struct Folder: Equatable, Sendable {
        let url: URL
        let files: [URL]
        let device: dev_t
        let inode: ino_t
    }

    enum Listing: Equatable {
        case files(Folder)
        case missing
        case folderFailed(String)
        case tooManyEntries(Int)
    }

    enum Outcome: Equatable {
        case unchanged
        case rewritten
        /// A link, a second hard link, an oversize or non-regular file, or bytes the reducer
        /// cannot parse: the next pass would fail the same way.
        case skippedPermanent(String)
        case unreadable(Int32)
        case writeFailed
        /// The folder is no longer the one listed (swapped, moved or removed); nothing written.
        case folderFailed
        /// An evicted cloud placeholder, left unread: reading it would download it.
        case placeholder
    }

    struct Dependencies: Sendable {
        var isPlaceholder: @Sendable (URL) -> Bool
        var read: @Sendable (_ file: URL, _ limit: Int, _ root: URL) throws -> Data
        var stamp: @Sendable (_ file: URL, _ data: Data) throws -> Void
        var write: @Sendable (_ data: Data, _ file: URL, _ modified: timespec?) throws -> Void
        /// Read an evicted placeholder (downloading it) instead of reporting `placeholder`.
        var downloadsPlaceholders = false

        static let live = Dependencies(
            isPlaceholder: { file in
                var info = stat()
                return lstat(file.path, &info) == 0 && isDataless(flags: info.st_flags)
            },
            read: { file, limit, root in
                try BoundedFile.read(file, limit: limit, followSymlinks: false, inside: root)
            },
            stamp: { try SnapshotManifest.record(snapshotFile: $0, data: $1) },
            write: { try AtomicInstall.write($0, to: $1, mode: 0o600, modificationTime: $2) })
    }

    static func isSnapshotFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "json"
            && url.lastPathComponent != SnapshotManifest.fileName
    }

    /// `st_flags` of an evicted cloud placeholder: its bytes are not on this Mac.
    static func isDataless(flags: UInt32) -> Bool { flags & UInt32(SF_DATALESS) != 0 }

    /// The `.json` entries of `dir` other than `manifest.json` (sync-conflict copies included,
    /// hidden staging files not), or those `including` names, unsorted. Links and other
    /// non-regular entries are listed so `rewrite` can count them. A missing folder is `missing`;
    /// a link, a non-folder or one that cannot be listed is `folderFailed`; more than `limit`
    /// such entries is `tooManyEntries`.
    static func list(
        dir: URL, limit: Int, including: (URL) -> Bool = isSnapshotFile
    ) -> Listing {
        var info = stat()
        guard lstat(dir.path, &info) == 0 else {
            return errno == ENOENT ? .missing : .folderFailed(String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .folderFailed("not a folder") }
        guard let listed = FileManager.snapshotFolderEntries(
            in: dir, includingPropertiesForKeys: nil) else {
            return .folderFailed("could not be listed")
        }
        let files = listed.filter(including)
        guard files.count <= limit else { return .tooManyEntries(limit) }
        return .files(Folder(url: dir, files: files, device: info.st_dev, inode: info.st_ino))
    }

    /// Reads `file`, a file of `folder`, below the caller's trusted `root` (the data folder or
    /// an archive root) with no link followed below it, and when `prefilter` finds something,
    /// writes `reduce`'s bytes at 0600. A manifest entry that verifies against the original is
    /// stamped with the new hash BEFORE the write and put back if the write fails: a crash in
    /// between leaves an entry the next pass reproduces exactly, provided `reduce` gives the
    /// same bytes for the same input (key-sorted JSON). A mismatched entry is left as it is.
    static func rewrite(
        file: URL, in folder: Folder, root: URL, limit: Int,
        prefilter: (Data) -> Bool, reduce: (Data) -> Data?,
        keepModificationDate: Bool, dependencies deps: Dependencies = .live
    ) -> Outcome {
        if !deps.downloadsPlaceholders, deps.isPlaceholder(file) { return .placeholder }
        // `root`'s own links are followed (a synced or /var root), so it is resolved as the
        // folder below it was.
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        guard isUnchanged(folder) else { return .folderFailed }
        var info = stat()
        let modified = lstat(file.path, &info) == 0 ? info.st_mtimespec : nil
        let data: Data
        do {
            data = deps.downloadsPlaceholders
                ? try deps.read(file, limit, root)
                : try withoutDownloading { try deps.read(file, limit, root) }
        } catch {
            return readFailure(error)
        }
        guard prefilter(data) else { return .unchanged }
        guard let reduced = reduce(data) else { return .skippedPermanent("not JSON") }
        if reduced == data { return .unchanged }
        let restamp = SnapshotManifest.entries(in: folder.url)[file.lastPathComponent]?
            .lowercased() == SnapshotManifest.sha256Hex(data)
        // The stamp and the write go by path, so the folder is checked right before each.
        guard isUnchanged(folder) else { return .folderFailed }
        if restamp, (try? deps.stamp(file, reduced)) == nil { return .writeFailed }
        guard isUnchanged(folder) else { return .folderFailed }
        do {
            // A crash never tears a snapshot, and a link planted at the name is replaced. The
            // kept date is set on the staged file, so the write fails rather than leave it new.
            try deps.write(reduced, file, keepModificationDate ? modified : nil)
        } catch {
            if restamp { try? deps.stamp(file, data) }
            return .writeFailed
        }
        return .rewritten
    }

    private static func isUnchanged(_ folder: Folder) -> Bool {
        var info = stat()
        return lstat(folder.url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            && info.st_dev == folder.device && info.st_ino == folder.inode
    }

    /// Runs `body` with this thread's reads of an evicted placeholder failing instead of
    /// downloading it, in case one was evicted after the `isPlaceholder` check.
    private static func withoutDownloading<T>(_ body: () throws -> T) rethrows -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { if previous >= 0 { _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, previous) } }
        return try body()
    }

    private static func readFailure(_ error: Error) -> Outcome {
        switch error as? BoundedFile.Failure {
        case .tooLarge: return .skippedPermanent("larger than the read limit")
        case .notRegular: return .skippedPermanent("not a regular file")
        case .unreadable(ELOOP): return .skippedPermanent("a link")
        case .unreadable(EMLINK): return .skippedPermanent("a hard link")
        case .unreadable(let code): return .unreadable(code)
        case nil: return .unreadable(EIO)
        }
    }
}
