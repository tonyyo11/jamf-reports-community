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
        /// The file changed after it was read (a peer appending, or a new file at the name).
        case fileChanged
    }

    struct Dependencies: Sendable {
        var isPlaceholder: @Sendable (URL) -> Bool
        var read: @Sendable (_ file: URL, _ limit: Int, _ root: URL) throws -> Data
        var stamp: @Sendable (_ file: URL, _ data: Data) throws -> Void
        /// Read an evicted placeholder (downloading it) instead of reporting `placeholder`.
        var downloadsPlaceholders = false
        /// The written file's permission bits; nil keeps those of the file read.
        var mode: mode_t? = 0o600
        /// Asked before the manifest stamp and again right before the file is replaced; false
        /// writes nothing more (`writeFailed`).
        var mayWrite: @Sendable () -> Bool = { true }

        static let live = Dependencies(
            isPlaceholder: { file in
                var info = stat()
                return lstat(file.path, &info) == 0 && isDataless(flags: info.st_flags)
            },
            read: { file, limit, root in
                try BoundedFile.read(file, limit: limit, followSymlinks: false, inside: root)
            },
            stamp: { try SnapshotManifest.record(snapshotFile: $0, data: $1) })
    }

    /// Runs right after `rewrite` puts the reduced file at its name; a test writes there.
    @TaskLocal static var afterInstall: @Sendable (URL) -> Void = { _ in }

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
    /// writes `reduce`'s bytes (mode `deps.mode`). A manifest entry that verifies against the
    /// original is stamped with the new hash BEFORE the write and put back if the write fails: a
    /// crash in between leaves an entry the next pass reproduces exactly, provided `reduce` gives
    /// the same bytes for the same input (key-sorted JSON). A mismatched entry is left as it is.
    /// The write is staged and swapped in through a descriptor on the listed folder, and only
    /// while the file at the name is still the one read (device, inode, size, date). `finished`
    /// gets the size and date of the file as read for `.unchanged` and, with
    /// `keepModificationDate`, as written for `.rewritten`.
    static func rewrite(
        file: URL, in folder: Folder, root: URL, limit: Int,
        prefilter: (Data) -> Bool, reduce: (Data) -> Data?,
        keepModificationDate: Bool, dependencies deps: Dependencies = .live,
        finished: (_ size: off_t, _ modified: timespec) -> Void = { _, _ in }
    ) -> Outcome {
        if !deps.downloadsPlaceholders, deps.isPlaceholder(file) { return .placeholder }
        // `root`'s own links are followed (a synced or /var root), so it is resolved as the
        // folder below it was.
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let dfd = open(folder.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dfd >= 0 else { return .folderFailed }
        defer { close(dfd) }
        var held = stat()
        // Opened without following a link at the name and checked to be the folder listed.
        guard fstat(dfd, &held) == 0, held.st_dev == folder.device, held.st_ino == folder.inode
        else { return .folderFailed }
        let name = file.lastPathComponent
        // What the swap must take out; a file only there after this reads as changed then.
        var before = stat()
        _ = fstatat(dfd, name, &before, AT_SYMLINK_NOFOLLOW)
        let data: Data
        do {
            data = deps.downloadsPlaceholders
                ? try deps.read(file, limit, root)
                : try withoutDownloading { try deps.read(file, limit, root) }
        } catch {
            return readFailure(error)
        }
        guard prefilter(data) else {
            finished(before.st_size, before.st_mtimespec)
            return .unchanged
        }
        guard let reduced = reduce(data) else { return .skippedPermanent("not JSON") }
        if reduced == data {
            finished(before.st_size, before.st_mtimespec)
            return .unchanged
        }
        // The stamp below reads the manifest, which would download an evicted one. Not
        // `placeholder`: the file itself is here.
        if !deps.downloadsPlaceholders,
           deps.isPlaceholder(folder.url.appendingPathComponent(SnapshotManifest.fileName)) {
            return .writeFailed
        }
        let restamp = SnapshotManifest.entries(in: folder.url)[name]?
            .lowercased() == SnapshotManifest.sha256Hex(data)
        guard deps.mayWrite() else { return .writeFailed }
        // The stamp goes by path, so the folder is checked right before it.
        guard isUnchanged(folder) else { return .folderFailed }
        if restamp, (try? deps.stamp(file, reduced)) == nil { return .writeFailed }
        guard isUnchanged(folder) else { return .folderFailed }
        let outcome: Outcome
        do {
            // A crash never tears the file. The kept date is set on the staged file, so the
            // write fails rather than leave it new.
            outcome = try install(
                reduced, in: dfd, folder: folder.url, name: name, mode: deps.mode,
                modified: keepModificationDate ? before.st_mtimespec : nil, replacing: before,
                mayWrite: deps.mayWrite)
        } catch {
            outcome = .writeFailed
        }
        if outcome == .rewritten {
            if keepModificationDate { finished(off_t(reduced.count), before.st_mtimespec) }
            afterInstall(file)
        }
        if outcome != .rewritten, restamp { try? deps.stamp(file, data) }
        return outcome
    }

    /// Stages `data` beside `name` in the held folder and swaps it in when `mayWrite` agrees; the
    /// entry swapped out must be `replacing`, else it is swapped back (`.fileChanged`).
    private static func install(
        _ data: Data, in dfd: Int32, folder: URL, name: String, mode: mode_t?,
        modified: timespec?, replacing expected: stat, mayWrite: () -> Bool
    ) throws -> Outcome {
        let staged = AtomicInstall.stagedURL(for: folder.appendingPathComponent(name))
            .lastPathComponent
        let fd = openat(dfd, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var installed = false
        defer { if !installed { unlinkat(dfd, staged, 0) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, mode ?? (expected.st_mode & 0o777)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try handle.write(contentsOf: data)
        if let modified {
            var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), modified]
            guard futimens(fd, &times) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        try handle.close()
        guard mayWrite() else { return .writeFailed }
        if renameatx_np(dfd, staged, dfd, name, UInt32(RENAME_SWAP)) == 0 {
            installed = true
            // Checked on the entry swapped out, so nothing can change in between: the file
            // read, neither replaced nor written to since (a peer appending), or it goes back.
            if isSameFile(dfd, staged, as: expected) {
                unlinkat(dfd, staged, 0)
                return .rewritten
            }
            // Changed between the check and the swap: put it back and drop ours.
            if renameatx_np(dfd, staged, dfd, name, UInt32(RENAME_SWAP)) == 0 {
                unlinkat(dfd, staged, 0)
            } else {
                let why = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).englishDescription
                AtomicInstall.recover(
                    folder.appendingPathComponent(staged), of: folder.appendingPathComponent(name),
                    because: why)
            }
            return .fileChanged
        }
        guard errno == ENOTSUP || errno == EINVAL else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // shortcut: no swap on this volume (some network shares): checked, then renamed over.
        guard isSameFile(dfd, name, as: expected) else { return .fileChanged }
        guard renameat(dfd, staged, dfd, name) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        installed = true
        return .rewritten
    }

    /// `name` in the held folder is the file `expected` describes: same device, inode, size and
    /// modification date, so neither replaced nor written to since.
    private static func isSameFile(_ dfd: Int32, _ name: String, as expected: stat) -> Bool {
        var info = stat()
        return fstatat(dfd, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_dev == expected.st_dev && info.st_ino == expected.st_ino
            && info.st_size == expected.st_size
            && info.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec
            && info.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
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
