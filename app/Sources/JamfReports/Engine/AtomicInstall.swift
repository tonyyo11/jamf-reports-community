import Foundation
import os

/// Puts a staged file or folder at its final name in one step, never following a link at that
/// name: `renamex_np` swaps the two entries (or, with nothing there, links the staged one in
/// exclusively), and the entry swapped out is removed after an `lstat`, so a link planted at the
/// final name is dropped, not written through. `FileManager.replaceItemAt` does neither check.
enum AtomicInstall {

    /// `staged` and `final` must be on one volume (stage in the final folder's own folder).
    /// On a volume without swap support (some network shares) the old entry is renamed aside,
    /// the staged one renamed in, and the old one removed, which leaves a short gap with no
    /// entry at the final name but still never follows a link.
    /// A real folder at `final` is replaced only by a folder, and only when `replacingFolderIf`
    /// says of the old folder and the new one that nothing is lost: the swap removes the old one
    /// and its contents with no Trash. By default no real folder is ever replaced. Returns where
    /// the old folder is when it had to be kept (`discardReplaced`), else nil.
    @discardableResult
    static func install(
        _ staged: URL, at final: URL,
        replacingFolderIf replaceable: (_ old: URL, _ new: URL) -> Bool = { _, _ in false }
    ) throws -> URL? {
        var lastError: Int32 = EEXIST
        for _ in 0..<2 {
            let exists = isEntry(final)
            // Each pass: a folder that appeared at `final` since the last one is checked too.
            if exists { try checkFolderSwap(staged, at: final, replaceable) }
            let flags = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
            if renamex_np(staged.path, final.path, flags) == 0 {
                return exists ? discardReplaced(staged, by: final, replaceable) : nil
            }
            lastError = errno
            switch lastError {
            case EEXIST, ENOENT: continue  // something appeared or went in between: look again
            case ENOTSUP, EINVAL: return try installByRename(staged, at: final, replaceable)
            default: throw POSIXError(POSIXErrorCode(rawValue: lastError) ?? .EIO)
            }
        }
        throw POSIXError(POSIXErrorCode(rawValue: lastError) ?? .EIO)
    }

    /// The rename that never replaces: 0 or its error. A test stands in for a volume without it.
    @TaskLocal static var renameExclusive: @Sendable (String, String) -> Int32 = {
        renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    /// Puts `staged` at `final` only when nothing is there: `renamex_np` with `RENAME_EXCL`. An
    /// entry at `final` (a link included) throws `EEXIST` and is left as it is; `staged` is the
    /// caller's to discard. On a volume without the flag, a rename after an `lstat` check, which
    /// another Mac's file can land between; `strict` throws there instead, for a caller that can
    /// leave `staged` where it is and say so.
    static func installExclusive(_ staged: URL, at final: URL, strict: Bool = false) throws {
        let error = renameExclusive(staged.path, final.path)
        if error == 0 { return }
        guard !strict, error == ENOTSUP || error == EINVAL else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        // shortcut: the check and the rename are two calls on such a volume (SMB, NFS shares).
        // The tick lock is local to this Mac; only the advisory shared claim covers peers there.
        var info = stat()
        guard lstat(final.path, &info) != 0 else { throw POSIXError(.EEXIST) }
        // A name that cannot be looked at is not a free one.
        guard errno == ENOENT else { throw posixError() }
        guard rename(staged.path, final.path) == 0 else { throw posixError() }
    }

    /// Trades the entries at `a` and `b` in one step, so neither name is ever empty; nothing
    /// changes when it throws (`ENOENT` when one is missing).
    /// shortcut: a volume without `RENAME_SWAP` throws `ENOTSUP`; add a fallback when a caller
    /// works outside this Mac's Application Support folder.
    static func exchange(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw posixError() }
    }

    /// Folders `write` has already swept in this process: a crash leftover is from an earlier
    /// run, so one sweep per folder is enough and a busy writer does not list it every time.
    private static let sweptFolders = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Writes `data` to `final` through a hidden sibling opened exclusively (`O_EXCL|O_NOFOLLOW`),
    /// then `install`s it, so a link planted at `final` is replaced and a crash leaves the old
    /// file or the new one. `mode` is the file's permission bits; nil keeps those of a regular
    /// file already at `final` (as `replaceItemAt` did), else the process default. `exclusive`
    /// never replaces anything at `final` and throws `CocoaError(.fileWriteFileExists)` instead.
    /// `scope` is what the first write into a folder sweeps; nil sweeps nothing (a folder a
    /// person chose, where another tool's `.tmp-` files may sit).
    /// `modificationTime` is set on the staged file before it is installed (rename keeps it).
    static func write(
        _ data: Data, to final: URL, mode: mode_t? = nil, exclusive: Bool = false,
        now: Date = Date(), sweeping scope: StagingScope? = .workspace,
        modificationTime: timespec? = nil
    ) throws {
        let folder = final.deletingLastPathComponent()
        if let scope, sweptFolders.withLock({ $0.insert(folder.path).inserted }) {
            removeStaleStaging(in: folder, now: now, scope: scope)
        }
        var existing = stat()
        let held = lstat(final.path, &existing) == 0 && (existing.st_mode & S_IFMT) == S_IFREG
            ? existing.st_mode & 0o777 : nil
        let exact = mode ?? held
        let staged = stagedURL(for: final)
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, exact ?? 0o666)
        guard fd >= 0 else { throw posixError() }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            if let exact, fchmod(fd, exact) != 0 { throw posixError() }
            try handle.write(contentsOf: data)
            if let modificationTime {
                var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), modificationTime]
                guard futimens(fd, &times) == 0 else { throw posixError() }
            }
            try handle.close()
            if exclusive {
                do { try installExclusive(staged, at: final) } catch let error as POSIXError
                    where error.code == .EEXIST { throw CocoaError(.fileWriteFileExists) }
            } else {
                try install(staged, at: final)
            }
        } catch {
            discard(staged)
            throw error
        }
    }

    /// Keeps `bytes`, the contents of `file` a read judged invalid, as
    /// `<file>.broken-<stamp>-<id>` beside it, before a save replaces the file. The id makes the
    /// name this copy's own: a second writer in the same second cannot reach it, which a look for
    /// a free name does not promise on a volume without `RENAME_EXCL`, where one writer's
    /// `discardCopy` could then take the other's only copy. A failed write leaves no partial
    /// file. A caller refuses its save when this throws: the file is the only copy.
    static func copyAside(_ bytes: Data, of file: URL) throws -> URL {
        let stamp = ScheduledRunRecorder.timestamp(from: Date())
        let id = UUID().uuidString.prefix(8).lowercased()
        let copy = file.appendingPathExtension("broken-\(stamp)-\(id)")
        try write(bytes, to: copy, mode: 0o600, exclusive: true)
        return copy
    }

    /// After a save that failed: removes `copy` only while `file` still holds what it copied. A
    /// write that replaced the file before it failed leaves the copy as the only record of it.
    static func discardCopy(_ copy: URL, of file: URL) {
        guard FileManager.default.contentsEqual(atPath: file.path, andPath: copy.path) else {
            return
        }
        try? FileManager.default.removeItem(at: copy)
    }

    /// A real folder at `final` is swapped out only for a folder, and only one `replaceable`
    /// accepts.
    private static func checkFolderSwap(
        _ staged: URL, at final: URL, _ replaceable: (URL, URL) -> Bool
    ) throws {
        guard isRealFolder(final) else { return }
        guard isRealFolder(staged) else { throw POSIXError(.EISDIR) }
        guard replaceable(final, staged) else { throw POSIXError(.ENOTEMPTY) }
    }

    /// Removes the entry `final` took the place of, now under a hidden name. A real folder is
    /// judged once more: with a file that came in after the first look, or one that cannot be
    /// removed, it is kept as `<name>.recovered-<stamp>`, and that place is returned. A link or a
    /// file that cannot be removed was to go: it keeps the hidden name, which is returned, so a
    /// sweep can take it where one runs. `isFolder` is the test seam.
    static func discardReplaced(
        _ old: URL, by final: URL, isFolder: (URL) -> Bool = isRealFolder,
        _ replaceable: (URL, URL) -> Bool
    ) -> URL? {
        guard isFolder(old) else {
            // `unlink` refuses a folder, which this is when a share failed that one look.
            if unlink(old.path) == 0 { return nil }
            let failure = posixError()
            if hasGone(old) { return nil }
            var info = stat()
            guard lstat(old.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFDIR else {
                return recover(old, of: final)
            }
            logLeft(old.lastPathComponent, failure)
            return old
        }
        let judged = RunManifest.entries(of: old)?.map(\.lastPathComponent) ?? []
        guard replaceable(old, final) else { return recover(old, of: final) }
        do { try removeFolder(old, holding: judged); return nil } catch {
            return recover(old, of: final)
        }
    }

    /// Removes the files `names` from the real folder `url`, then the folder, which stays when
    /// it holds anything else: a writer that had it open can add a file at any moment. Through
    /// the folder's descriptor, so a link put in its place cannot send the removal elsewhere. One
    /// that has gone meanwhile counts as removed. `removeEmpty` is the test seam.
    static func removeFolder(
        _ url: URL, holding names: [String], removeEmpty: (String) -> Int32 = { rmdir($0) }
    ) throws {
        do {
            let folder = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else {
                let failure = posixError()
                if hasGone(url) { return }
                throw failure
            }
            // Closed before the rmdir: a share can refuse to remove a folder that is open.
            defer { close(folder) }
            for name in names + [".DS_Store"] {
                let removed = unlinkat(folder, name, 0) == 0
                guard removed || errno == ENOENT else { throw posixError() }
            }
        }
        guard removeEmpty(url.path) != 0 else { return }
        let failure = posixError()
        guard hasGone(url) else { throw failure }
    }

    /// Nothing is at `url` while the folder it was in still answers: an unmounted share has "no
    /// such file" for everything on it, and a link to a folder there outlives it.
    static func hasGone(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
            && stat(url.deletingLastPathComponent().path, &info) == 0
    }

    private static func installByRename(
        _ staged: URL, at final: URL, _ replaceable: (URL, URL) -> Bool
    ) throws -> URL? {
        guard isEntry(final) else {
            guard rename(staged.path, final.path) == 0 else { throw posixError() }
            return nil
        }
        try checkFolderSwap(staged, at: final, replaceable)
        let aside = stagedURL(for: final, isDirectory: false)
        guard rename(final.path, aside.path) == 0 else { throw posixError() }
        // A rename keeps the old mtime, which a sweep would read as stale at once.
        lutimes(aside.path, nil)
        guard rename(staged.path, final.path) == 0 else {
            let failure = posixError()
            if rename(aside.path, final.path) != 0 { recover(aside, of: final) }
            throw failure
        }
        return discardReplaced(aside, by: final, replaceable)
    }

    /// The old entry renamed aside could not go back, or holds a file that came in late: give it a
    /// name the staging sweep never matches, `<name>.recovered-<stamp>`, and log where it is, so it
    /// is not removed a day later.
    /// An earlier recovery of the same second is not written over: the stamp moves on.
    @discardableResult
    static func recover(_ aside: URL, of final: URL, now: Date = Date()) -> URL {
        let named = { (stamp: Int) in
            final.deletingLastPathComponent().appendingPathComponent(
                "\(final.lastPathComponent).recovered-\(stamp)")
        }
        let kept = firstFreeRecoveryStamp(from: Int(now.timeIntervalSince1970)) {
            try installExclusive(aside, at: named($0))
        }.map(named) ?? aside
        AppLogger.collect.error(
            "AtomicInstall: \(final.lastPathComponent, privacy: .private) was not put back or removed; the earlier copy is at \(kept.path, privacy: .private)\(kept == aside ? stagingNameNote : "")")
        return kept
    }

    /// How many `.recovered-<stamp>` names a recovery tries (one a second onward) before it
    /// leaves the entry under its staging name, which the sweep removes a day later. Two Macs
    /// recovering one name in the same second are the only reason to try a second.
    static let recoveryNames = 1_000

    /// Said in the log when no recovered name was free: the entry stays under its staging name.
    private static let stagingNameNote = " (its staging name, which the sweep removes after a day)"

    /// Offers `attempt` each of `recoveryNames` consecutive stamps from `stamp` until one lands
    /// and returns it. A name that is taken (EEXIST) moves on to the next; any other error ends
    /// the search, since a folder that cannot be written would otherwise cost a round trip, on a
    /// share, for every name.
    static func firstFreeRecoveryStamp(from stamp: Int, _ attempt: (Int) throws -> Void) -> Int? {
        for candidate in stamp..<stamp + recoveryNames {
            do {
                try attempt(candidate)
                return candidate
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    /// True when something, a dangling link included, is at `url`.
    static func isEntry(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// How long a staging entry a crashed run left behind is kept before the next run removes it.
    static let staleStagingAge: TimeInterval = 24 * 3600

    /// Most entries of a folder `removeStaleStaging` looks at; a folder with more is swept only
    /// as far as that.
    static let maxStagingEntriesRead = 500

    /// The one staging name: a hidden sibling `.<name>.tmp-<uuid>`. Every stager (`write`, the
    /// rename-aside fallback, `Workbook.write`, the CSV folder) builds its name here and
    /// `removeStaleStaging` reads it back, so the two cannot drift.
    static func stagedURL(for final: URL, isDirectory: Bool = false) -> URL {
        final.deletingLastPathComponent().appendingPathComponent(
            stagedName(for: final.lastPathComponent), isDirectory: isDirectory)
    }

    static func stagedName(for final: String) -> String {
        ".\(final)\(stagingMarker)\(UUID().uuidString)"
    }

    private static let stagingMarker = ".tmp-"

    /// The hidden folders `stagedURL(for: final, isDirectory: true)` named and a crash left
    /// beside `final`: real folders only (a link or a file at that name is not one), the UUID
    /// parsed back as `removeStaleStaging` does. Looks only; nothing is removed. Nil when the
    /// parent cannot be listed or holds more hidden names than a sweep reads, so a caller never
    /// takes "unknown" for "none".
    static func stagedFolders(for final: URL) -> [URL]? {
        let prefix = ".\(final.lastPathComponent)\(stagingMarker)"
        return listStagedFolders(in: final.deletingLastPathComponent()) { name in
            name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        }
    }

    /// Every staged folder in `parent`, whatever it was staged for: `.<name>.tmp-<uuid>` with a
    /// name and a parsing UUID, real folders only. The live backup recorder's own `.tmp-<uuid>`
    /// has no name before the marker and is not one. Same nil as `stagedFolders(for:)`.
    static func stagedFolders(in parent: URL) -> [URL]? {
        listStagedFolders(in: parent) { name in
            guard let marker = name.range(of: stagingMarker, options: .backwards),
                  marker.lowerBound > name.index(after: name.startIndex),
                  UUID(uuidString: String(name[marker.upperBound...])) != nil else { return false }
            return true
        }
    }

    private static func listStagedFolders(
        in parent: URL, matching isStagedName: (String) -> Bool
    ) -> [URL]? {
        var info = stat()
        if lstat(parent.path, &info) != 0 { return errno == ENOENT ? [] : nil }
        // A link or a file at the parent is not a folder to list: the caller says "unknown".
        guard info.st_mode & S_IFMT == S_IFDIR,
              access(parent.path, R_OK | X_OK) == 0 else { return nil }
        var unreadable = false
        guard let entries = FileManager.default.enumerator(
            at: parent, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in unreadable = true; return false })
        else { return nil }
        var found: [URL] = []
        var hidden = 0
        for case let url as URL in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix(".") else { continue }
            hidden += 1
            if hidden > maxStagingEntriesRead { return nil }
            if isStagedName(name), isRealFolder(url) { found.append(url) }
        }
        return unreadable ? nil : found
    }

    /// Which staged shapes a sweep removes. `reports`: the folder a person chose for reports,
    /// so only what the report writers stage (a `.xlsx`, run manifest or `.tsr` file, a `_csv`
    /// folder). `workspace`: a
    /// folder the app confines and owns, so any staged regular file (`.json`, `.last`, config);
    /// a staged folder is a `_csv` one in both scopes.
    enum StagingScope: Sendable {
        case reports, workspace

        fileprivate func stages(original: Substring, isDirectory: Bool) -> Bool {
            if isDirectory { return original.hasSuffix(ReportEngine.csvFolderSuffix) }
            return self == .workspace || original.hasSuffix(".xlsx")
                || original.hasSuffix(RunManifest.manifestSuffix)
                || original.hasSuffix("." + RunManifest.timestampExtension)
        }
    }

    /// The date a staging entry's age is judged by: its status-change time, which a
    /// `RENAME_SWAP` updates. `SnapshotRewriteWalk` stages bytes under the file's OLD mtime, so
    /// that name holds a live rewrite (or the swapped-out original) with an old mtime a peer's
    /// sweep must not take. A test cannot backdate a ctime and binds a reader of the mtime.
    @TaskLocal static var stagingAgeStamp: @Sendable (stat) -> Date = {
        Date(timeIntervalSince1970: TimeInterval($0.st_ctimespec.tv_sec))
    }

    /// Removes the staging entries a crash, or the tick's give-up exit, left in `parent`, older
    /// than `staleStagingAge` (by `stagingAgeStamp`): hidden `.<name>.tmp-<uuid>` entries (the UUID must parse) of the
    /// shapes `scope` lists, each `lstat`-checked; a link is never touched. Another tool's
    /// `.tmp-` files in a folder a person chose are left alone.
    static func removeStaleStaging(
        in parent: URL, now: Date, scope: StagingScope = .reports
    ) {
        guard let entries = FileManager.default.enumerator(
            at: parent, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants])
        else { return }
        var read = 0
        for case let url as URL in entries {
            let name = url.lastPathComponent
            // The cap counts hidden names only: a snapshot folder of thousands of files must
            // not hide its staging leftovers past the cap.
            guard name.hasPrefix(".") else { continue }
            read += 1
            if read > maxStagingEntriesRead { return }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            if isStaleStaging(name, info, now: now, scope: scope) { discard(url) }
        }
    }

    private static func isStaleStaging(
        _ name: String, _ info: stat, now: Date, scope: StagingScope
    ) -> Bool {
        guard let marker = name.range(of: stagingMarker, options: .backwards),
              UUID(uuidString: String(name[marker.upperBound...])) != nil else { return false }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR,
              scope.stages(original: name[..<marker.lowerBound], isDirectory: kind == S_IFDIR)
        else { return false }
        return now.timeIntervalSince(stagingAgeStamp(info)) > staleStagingAge
    }

    static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Removes what `url` names: a real folder with its contents, anything else (a link
    /// included) as the one entry. Never follows a link. False, and logged, when it may still be
    /// there: under its hidden name nobody would find it.
    @discardableResult
    static func discard(_ url: URL) -> Bool {
        do {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw posixError() }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                try FileManager.default.removeItem(at: url)
            } else if unlink(url.path) != 0 {
                throw posixError()
            }
            return true
        } catch {
            if hasGone(url) { return true }
            logLeft(url.lastPathComponent, error)
            return false
        }
    }

    private static func logLeft(_ name: String, _ error: any Error) {
        let text = "\(name) could not be removed or checked: \(error.englishDescription)"
        AppLogger.collect.error("AtomicInstall: \(text, privacy: .private)")
    }

    // MARK: - In a folder held open
    // Every name is one entry of the folder open as `folder`, so the folder's path naming
    // something else after it was opened changes nothing.

    static func installExclusive(
        _ staged: String, as final: String, inFolder folder: Int32
    ) throws {
        if renameatx_np(folder, staged, folder, final, UInt32(RENAME_EXCL)) == 0 { return }
        let error = errno
        guard error == ENOTSUP || error == EINVAL else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        try renameIfFree(staged, as: final, inFolder: folder)
    }

    /// The fallback where a volume has no `RENAME_EXCL`: a look, then a rename.
    static func renameIfFree(_ staged: String, as final: String, inFolder folder: Int32) throws {
        // shortcut: two calls, as in the path version above.
        var info = stat()
        guard fstatat(folder, final, &info, AT_SYMLINK_NOFOLLOW) != 0 else {
            throw POSIXError(.EEXIST)
        }
        guard errno == ENOENT else { throw posixError() }
        guard renameat(folder, staged, folder, final) == 0 else { throw posixError() }
    }

    @discardableResult
    static func recover(
        _ aside: String, of final: String, inFolder folder: Int32, now: Date = Date()
    ) -> String {
        let named = { (stamp: Int) in "\(final).recovered-\(stamp)" }
        let kept = firstFreeRecoveryStamp(from: Int(now.timeIntervalSince1970)) {
            try installExclusive(aside, as: named($0), inFolder: folder)
        }.map(named) ?? aside
        AppLogger.collect.error(
            "AtomicInstall: \(final, privacy: .private) could not be put back; the earlier copy is \(kept, privacy: .private)\(kept == aside ? stagingNameNote : "")")
        return kept
    }

    /// `data` at `name`, staged and renamed over what is there (a link is replaced, never
    /// written through). A regular file's mode is kept. Nothing is swept.
    static func write(_ data: Data, name: String, inFolder folder: Int32) throws {
        var existing = stat()
        let held = fstatat(folder, name, &existing, AT_SYMLINK_NOFOLLOW) == 0
            && (existing.st_mode & S_IFMT) == S_IFREG ? existing.st_mode & 0o777 : nil
        let staged = stagedName(for: name)
        let fd = openat(
            folder, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, held ?? 0o666)
        guard fd >= 0 else { throw posixError() }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            if let held, fchmod(fd, held) != 0 { throw posixError() }
            try handle.write(contentsOf: data)
            try handle.close()
            guard renameat(folder, staged, folder, name) == 0 else { throw posixError() }
        } catch {
            if unlinkat(folder, staged, 0) != 0, errno != ENOENT { logLeft(staged, posixError()) }
            throw error
        }
    }

    /// `removeStaleStaging` for that folder.
    static func removeStaleStaging(inFolder folder: Int32, now: Date, scope: StagingScope) {
        let names = BoundedFile.entryNames(inFolder: folder, limit: maxFolderNamesSwept) ?? []
        for name in names.filter({ $0.hasPrefix(".") }).prefix(maxStagingEntriesRead) {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if isStaleStaging(name, info, now: now, scope: scope) {
                discard(name, inFolder: folder)
            }
        }
    }

    private static let maxFolderNamesSwept = 10_000

    /// `discard` for one entry: a folder with the files in it (a staged CSV folder holds no
    /// folders), anything else as the one entry. One that stays is logged.
    static func discard(_ name: String, inFolder folder: Int32) {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno != ENOENT { logLeft(name, posixError()) }
            return
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            if unlinkat(folder, name, 0) != 0, errno != ENOENT { logLeft(name, posixError()) }
            return
        }
        let sub = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if sub >= 0 {
            for child in BoundedFile.entryNames(inFolder: sub, limit: maxStagingEntriesRead) ?? [] {
                unlinkat(sub, child, 0)
            }
            close(sub)
        }
        if unlinkat(folder, name, AT_REMOVEDIR) != 0, errno != ENOENT {
            logLeft(name, posixError())
        }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
