import Foundation

/// The folder listing and one-file rewrite every in-place snapshot pass shares. Each pass owns
/// its loop (order, stop checks, what it logs); this type owns confinement of the read, the
/// manifest ordering and the write.
enum SnapshotRewriteWalk {
    enum Listing: Equatable {
        case files([URL])
        case folderFailed(String)
    }

    enum Outcome: Equatable {
        case unchanged
        case rewritten
        /// A link, a second hard link, an oversize or non-regular file, or bytes the reducer
        /// cannot parse: the next pass would fail the same way.
        case skippedPermanent(String)
        case unreadable(Int32)
        case writeFailed
        /// An evicted cloud placeholder, left unread: reading it would download it.
        case placeholder
    }

    struct Dependencies: Sendable {
        var isPlaceholder: @Sendable (URL) -> Bool
        var read: @Sendable (_ file: URL, _ limit: Int, _ root: URL) throws -> Data
        var stamp: @Sendable (_ file: URL, _ data: Data) throws -> Void
        var write: @Sendable (_ data: Data, _ file: URL) throws -> Void

        static let live = Dependencies(
            isPlaceholder: { file in
                var info = stat()
                return lstat(file.path, &info) == 0 && isDataless(flags: info.st_flags)
            },
            read: { file, limit, root in
                try BoundedFile.read(file, limit: limit, followSymlinks: false, inside: root)
            },
            stamp: { try SnapshotManifest.record(snapshotFile: $0, data: $1) },
            write: { try AtomicInstall.write($0, to: $1, mode: 0o600) })
    }

    /// `st_flags` of an evicted cloud placeholder: its bytes are not on this Mac.
    static func isDataless(flags: UInt32) -> Bool { flags & UInt32(SF_DATALESS) != 0 }

    /// The `.json` entries of `dir` other than `manifest.json` (sync-conflict copies included,
    /// hidden staging files not), unsorted. Links and other non-regular entries are listed so
    /// `rewrite` can count them. A missing folder lists nothing; a link, a non-folder, one that
    /// cannot be listed or one with more than `limit` entries is `folderFailed`.
    static func list(dir: URL, limit: Int) -> Listing {
        var info = stat()
        guard lstat(dir.path, &info) == 0 else {
            return errno == ENOENT ? .files([]) : .folderFailed(String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .folderFailed("not a folder") }
        guard let listed = FileManager.snapshotFolderEntries(
            in: dir, includingPropertiesForKeys: nil) else {
            return .folderFailed("could not be listed")
        }
        guard listed.count <= limit else { return .folderFailed("more than \(limit) entries") }
        return .files(listed.filter {
            $0.pathExtension.lowercased() == "json"
                && $0.lastPathComponent != SnapshotManifest.fileName
        })
    }

    /// Reads `file` (below its folder, links refused), and when `prefilter` finds something,
    /// writes `reduce`'s bytes at 0600. A manifest entry that verifies against the original is
    /// stamped with the new hash BEFORE the write and put back if the write fails: a crash in
    /// between leaves an entry the next pass reproduces exactly, provided `reduce` gives the
    /// same bytes for the same input (key-sorted JSON). A mismatched entry is left as it is.
    static func rewrite(
        file: URL, limit: Int, prefilter: (Data) -> Bool, reduce: (Data) -> Data?,
        keepModificationDate: Bool, dependencies deps: Dependencies = .live
    ) -> Outcome {
        if deps.isPlaceholder(file) { return .placeholder }
        let dir = file.deletingLastPathComponent()
        var info = stat()
        let modified = lstat(file.path, &info) == 0 ? info.st_mtimespec : nil
        let data: Data
        do {
            data = try deps.read(file, limit, dir)
        } catch {
            return readFailure(error)
        }
        guard prefilter(data) else { return .unchanged }
        guard let reduced = reduce(data) else { return .skippedPermanent("not JSON") }
        if reduced == data { return .unchanged }
        let restamp = SnapshotManifest.entries(in: dir)[file.lastPathComponent]?.lowercased()
            == SnapshotManifest.sha256Hex(data)
        if restamp, (try? deps.stamp(file, reduced)) == nil { return .writeFailed }
        do {
            // A crash never tears a snapshot, and a link planted at the name is replaced.
            try deps.write(reduced, file)
        } catch {
            if restamp { try? deps.stamp(file, data) }
            return .writeFailed
        }
        if keepModificationDate, let modified {
            // shortcut: a date that cannot be put back keeps the write's own, unreported (the
            // bytes are right); add an outcome if a pass must know.
            var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), modified]
            _ = utimensat(AT_FDCWD, file.path, &times, AT_SYMLINK_NOFOLLOW)
        }
        return .rewritten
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
