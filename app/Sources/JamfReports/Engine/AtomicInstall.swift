import Foundation
import os

/// Puts a staged file (`install`) or folder (`installFolder`) at its final name, whole, never
/// following a link at that name: a planted one is replaced, not written through.
/// `FileManager.replaceItemAt` does not check for one.
enum AtomicInstall {

    /// The rename that replaces a file or a link: 0 or its error. A test stands in for a share.
    @TaskLocal static var renameOver: @Sendable (String, String) -> Int32 = {
        rename($0, $1) == 0 ? 0 : errno
    }

    /// Renames `source` to `target` with `rename`: 0 or its error. A share can do a rename and
    /// report an error. The entry that was at `source`, by its device and file number, is then at
    /// `target` and no longer at `source`: that is 0. Where a renamed entry gets a new number the
    /// error stands.
    static func moved(
        _ source: URL, to target: URL, by rename: (String, String) -> Int32
    ) -> Int32 {
        var before = stat(), after = stat()
        let isKnown = lstat(source.path, &before) == 0
        let error = rename(source.path, target.path)
        let landed = error != 0 && isKnown && lstat(target.path, &after) == 0
            && before.st_dev == after.st_dev && before.st_ino == after.st_ino && !isEntry(source)
        return landed ? 0 : error
    }

    /// Puts the file `staged` at `final`, on one volume (stage in the final folder's own folder).
    /// One `rename`: the old file is never under a second name, and a folder at `final` is
    /// refused (`installFolder`). `staged` is the caller's to discard after a failure, with
    /// `discard(_:after:)`: a share could remove the old file and then refuse, twice, and
    /// `staged` may then be the only copy. It gets a name no version's sweep deletes, or keeps its
    /// hidden one when that is refused too (`OnlyCopyKept`).
    static func install(_ staged: URL, at final: URL) throws {
        let wasEmpty = hasGone(final)
        var failure = POSIXError(.EIO)
        for _ in 0..<2 {
            let error = moved(staged, to: final, by: renameOver)
            if error == 0 { return }
            failure = POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            // Only an entry that is seen proves that the old file is still there.
            if wasEmpty || isEntry(final) { throw failure }
        }
        let (stamp, _) = recoveryStamp(Date()) {
            try installExclusive(staged, at: recoveredURL(for: final, stamp: $0))
        }
        let place = stamp.map { recoveredURL(for: final, stamp: $0) } ?? staged
        AppLogger.collect.error(
            "AtomicInstall: \(place.path, privacy: .private) may be the only copy left")
        throw OnlyCopyKept(
            file: final.lastPathComponent, visible: stamp == nil ? nil : place.lastPathComponent,
            underlying: failure)
    }

    /// The new file is not at its name, and the old one is no longer seen there.
    struct OnlyCopyKept: Error, LocalizedError {
        let file: String
        /// Its new name; nil when it kept its hidden one.
        let visible: String?
        let underlying: POSIXError

        /// Of the hidden name only the start: its random end would make every retry a new failure
        /// to the once-a-day card (`ScheduledRunSignals.failureFingerprint`, which skips digits).
        var errorDescription: String? {
            let file = ConfigSchema.fullDisplayText(file).text
            if let visible {
                let visible = ConfigSchema.fullDisplayText(visible).text
                return L("""
                    “\(file)” could not be saved, and the file that was there can no longer be \
                    seen. The new one may be the only copy: it is in the same folder, as \
                    “\(visible)”.
                    """) + " " + ReportWriteFailure.reason(of: underlying)
            }
            let hidden = ".\(file)\(stagingMarker)"
            return L("""
                “\(file)” could not be saved, and the file that was there can no longer be seen. \
                The new one may be the only copy: it is in the same folder, as a hidden file \
                whose name starts with “\(hidden)”. Rename it within a day, before the app \
                clears it away.
                """) + " " + ReportWriteFailure.reason(of: underlying)
        }
    }

    /// Removes `staged` after `error` kept it from its place, unless it may be the only copy.
    static func discard(_ staged: URL, after error: any Error) {
        if !(error is OnlyCopyKept) { discard(staged) }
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
        let error = moved(staged, to: final, by: renameExclusive)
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
        let plain = moved(staged, to: final) { rename($0, $1) == 0 ? 0 : errno }
        if plain != 0 { throw POSIXError(POSIXErrorCode(rawValue: plain) ?? .EIO) }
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
            discard(staged, after: error)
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

    /// What `installFolder` could not remove or put back: where it is, and why, for the run log.
    struct Kept: Equatable {
        let place: URL
        let why: String
    }

    /// The new folder is not in its place, and neither could the old one go back to it.
    struct FolderNotInstalled: Error, LocalizedError {
        let kept: Kept

        var errorDescription: String? {
            "it could not be put in its place, and the earlier one is kept as "
                + SecurityPolicyConfigLoader.stripped(kept.place.lastPathComponent)
                + ": " + kept.why
        }
    }

    /// Puts the folder `staged` at `final` in the place of what is there, which first gets the
    /// visible name `<name>.recovered-<stamp>`. No version's staging sweep deletes that name, so
    /// wherever this stops, and whatever a share answers, a file that came into the old folder
    /// meanwhile is still there. For a moment there is no entry at `final`.
    /// `reasonToKeep` says why the old folder may not go, nil when it may. It is asked before
    /// anything moves (`ENOTEMPTY`, with all as it was), and again once the new folder is in
    /// place: what cannot be removed then stays, and is returned.
    static func installFolder(
        _ staged: URL, at final: URL, unless reasonToKeep: (_ old: URL, _ new: URL) -> String?
    ) throws -> Kept? {
        if isRealFolder(final), reasonToKeep(final, staged) != nil { throw POSIXError(.ENOTEMPTY) }
        guard let old = try setAside(final) else {
            try installExclusive(staged, at: final)
            return nil
        }
        do { try installExclusive(staged, at: final) } catch {
            do { try installExclusive(old, at: final) } catch let back {
                let why = error.englishDescription + "; going back: " + back.englishDescription
                throw FolderNotInstalled(kept: kept(old, because: why))
            }
            throw error
        }
        return removeReplaced(old, by: final, unless: reasonToKeep)
    }

    /// Gives what is at `final` its visible name and returns that place; nil when nothing was
    /// there. Where `moved` cannot tell that a share did the rename and reported an error, even
    /// that the name is taken, the old entry is where it was sent: that name was free just before,
    /// and no other run has its number (`recoveryNumber`). A name that is taken, by a folder kept
    /// earlier or another Mac's, is passed over: it is never judged, removed or put back.
    private static func setAside(_ final: URL) throws -> URL? {
        if hasGone(final) { return nil }
        var tried = final
        do {
            _ = try firstFreeRecoveryStamp(from: recoveryNumber(Date())) {
                let name = recoveredURL(for: final, stamp: $0)
                if isEntry(name) { throw POSIXError(.EEXIST) }  // not this run's: never adopted
                tried = name
                do { try installExclusive(final, at: tried) } catch where hasGone(final) {
                    throw POSIXError(.ENOENT)  // no further name: `tried` is where it went
                }
            }
            return tried
        } catch {
            guard hasGone(final) else { throw error }
            return isEntry(tried) ? tried : nil
        }
    }

    /// Removes `old`, which `final` has taken the place of, or says where it is and why.
    /// `isFolder` is the test seam.
    static func removeReplaced(
        _ old: URL, by final: URL, isFolder: (URL) -> Bool = isRealFolder,
        unless reasonToKeep: (_ old: URL, _ new: URL) -> String?
    ) -> Kept? {
        guard isFolder(old) else {
            // Only a link goes unjudged: a file may be a person's, and a share can fail that look.
            var info = stat()
            guard lstat(old.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else {
                return hasGone(old) ? nil : kept(old, because: "it was not seen to be a folder")
            }
            if unlink(old.path) == 0 { return nil }
            let failure = posixError()
            return hasGone(old) ? nil : kept(old, because: failure.englishDescription)
        }
        let judged = RunManifest.entries(of: old)?.map(\.lastPathComponent) ?? []
        if let why = reasonToKeep(old, final) { return kept(old, because: why) }
        do { try removeFolder(old, holding: judged); return nil } catch {
            return kept(old, because: error.englishDescription)
        }
    }

    private static func kept(_ place: URL, because why: String) -> Kept {
        AppLogger.collect.error(
            "AtomicInstall: kept \(place.path, privacy: .private): \(why, privacy: .private)")
        return Kept(place: place, why: why)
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

    /// An old entry under a staging name could not go back, for the reason `why`: give it a name
    /// the staging sweep never matches, `<name>.recovered-<stamp>`, and log where it is, so it is
    /// not removed a day later.
    /// An earlier recovery of the same second is not written over: the stamp moves on.
    @discardableResult
    static func recover(
        _ aside: URL, of final: URL, because why: String, now: Date = Date()
    ) -> URL {
        let (stamp, refusal) = recoveryStamp(now) {
            try installExclusive(aside, at: recoveredURL(for: final, stamp: $0))
        }
        let kept = stamp.map { recoveredURL(for: final, stamp: $0) } ?? aside
        let text = "\(final.lastPathComponent) was not put back or removed (\(why)); the earlier "
            + "copy is at \(kept.path)\(refusal)"
        AppLogger.collect.error("AtomicInstall: \(text, privacy: .private)")
        return kept
    }

    /// The number a recovery name starts from: the second, then nine random digits, 19 in all, so
    /// two Macs that recover one name in one second do not try the same one. What a run finds at
    /// its own number it may take for its own, and a volume without `RENAME_EXCL` could write one
    /// file over the other. A test names the number.
    @TaskLocal static var recoveryNumber: @Sendable (Date) -> Int = {
        Int($0.timeIntervalSince1970) * 1_000_000_000 + Int.random(in: 0..<1_000_000_000)
    }

    private static func recoveredURL(for final: URL, stamp: Int) -> URL {
        final.deletingLastPathComponent().appendingPathComponent(
            "\(final.lastPathComponent).recovered-\(stamp)")
    }

    /// The first free stamp from `now`; or none and the words for the log: the entry stays under
    /// its staging name.
    private static func recoveryStamp(
        _ now: Date, _ attempt: (Int) throws -> Void
    ) -> (Int?, String) {
        do {
            return (try firstFreeRecoveryStamp(from: recoveryNumber(now), attempt), "")
        } catch {
            return (nil, " (its staging name, which the sweep removes after a day: "
                + error.englishDescription + ")")
        }
    }

    /// How many `.recovered-<stamp>` names a recovery tries (one number onward each) before it
    /// leaves the entry under its staging name, which the sweep removes a day later.
    static let recoveryNames = 1_000

    /// Offers `attempt` each of `recoveryNames` consecutive stamps from `stamp` until one lands
    /// and returns it. A name that is taken (EEXIST) moves on to the next; any other error ends
    /// the search and is thrown, since a folder that cannot be written would otherwise cost a
    /// round trip, on a share, for every name.
    static func firstFreeRecoveryStamp(
        from stamp: Int, _ attempt: (Int) throws -> Void
    ) throws -> Int {
        for candidate in stamp..<stamp + recoveryNames {
            do {
                try attempt(candidate)
                return candidate
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        throw POSIXError(.EEXIST)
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
    /// included) as the one entry. Never follows a link. Returns why, and logs it, when it may
    /// still be there: under its hidden name nobody would find it.
    @discardableResult
    static func discard(_ url: URL) -> (any Error)? {
        do {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw posixError() }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                try FileManager.default.removeItem(at: url)
            } else if unlink(url.path) != 0 {
                throw posixError()
            }
            return nil
        } catch {
            if hasGone(url) { return nil }
            logLeft(url.lastPathComponent, error)
            return error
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
        _ aside: String, of final: String, inFolder folder: Int32, because why: String,
        now: Date = Date()
    ) -> String {
        let named = { (stamp: Int) in "\(final).recovered-\(stamp)" }
        let (stamp, refusal) = recoveryStamp(now) {
            try installExclusive(aside, as: named($0), inFolder: folder)
        }
        let kept = stamp.map(named) ?? aside
        let text = "\(final) could not be put back (\(why)); the earlier copy is \(kept)\(refusal)"
        AppLogger.collect.error("AtomicInstall: \(text, privacy: .private)")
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
