import CryptoKit
import Foundation

/// The per-Mac legacy-residue passes (2.13, W9): this Mac's own files outside every workspace,
/// run by the tick after its due schedules and by the GUI at launch, off the main actor. Each
/// step finds nothing to do once done, so there is no marker. What a step changed is one line
/// with counts in `legacy-cleanup.log`; nothing is deleted without a copy elsewhere.
enum LegacyResidueCleanup {

    /// Every outside effect, so a test never touches the real home folder.
    struct Dependencies: Sendable {
        /// The workspaces roots to look under: the current one and the default.
        var roots: @Sendable () -> [URL]
        /// `~/Library/Application Support/JamfReports/archived-launchagents`.
        var archiveDir: URL
        var isShared: @Sendable (URL) -> Bool
        var log: @Sendable (String) -> Void
        var logOncePerDay: @Sendable (_ key: String, _ line: String) -> Void
        var claimDay: @Sendable (_ key: String) -> Bool
        /// `~/Library/LaunchAgents`.
        var agentsDir: URL
        /// The running app's executable, which a plist the retire takes must run; nil retires
        /// nothing.
        var ownExecutable: URL?
        var bootout: LaunchAgentService.LaunchctlCall
        /// `launchctl print`, whose 113 says the job is not loaded.
        var loadedState: LaunchAgentService.LaunchctlCall
        /// Called before each write into the archive folder and before a source is removed, so a
        /// test can stage what a racing sweep (the tick beside the GUI) does there.
        var interleave: @Sendable (Race, URL) -> Void = { _, _ in }

        static var live: Dependencies {
            Dependencies(
                roots: {
                    #if DEBUG
                    // The default root is the real `~/Jamf-Reports` even in a test process.
                    if NSClassFromString("XCTestCase") != nil { return [] }
                    #endif
                    return [ProfileService.workspacesRoot(), WorkspaceRootStore.defaultRoot]
                },
                archiveDir: LaunchAgentService.archivedAgentsDir(),
                isShared: { CloudStorage.isSharedStorage($0) },
                log: { line in
                    do { try LegacyResidueLog.append(line) } catch { noteLogFailure(error) }
                },
                logOncePerDay: { key, line in
                    do { try LegacyResidueLog.appendOncePerDay(key: key, line) } catch {
                        noteLogFailure(error)
                    }
                },
                claimDay: { LegacyResidueLog.claimDay(key: $0) },
                agentsDir: LaunchAgentService.agentsDir,
                ownExecutable: Bundle.main.executableURL,
                bootout: { LaunchAgentService.launchctl("bootout", $0) },
                loadedState: { LaunchAgentService.launchctl("print", $0) })
        }

        private static func noteLogFailure(_ error: Error) {
            AppLogger.schedule.warning(
                "legacy-cleanup.log not written: \(error.englishDescription, privacy: .private)")
        }
    }

    enum Race: Sendable { case beforeRead, beforeWrite, beforeRemove }

    static func sweepPerMac(deps: Dependencies = .live) {
        moveArchivedPlists(deps: deps)
    }

    // MARK: - R5

    /// R5: the tick just ran `label`'s schedule to the end (`TickLoop.runDue`), so a pre-2.8
    /// plist launchd still fires for it is a second copy. `<label>.plist` is retired through
    /// `LaunchAgentService.archiveAndRemove` (reserved labels too) only when the schedule is
    /// enabled and the plist runs this app: its `ProgramArguments[0]`, links resolved, is
    /// `ownExecutable`, links resolved. A Python-era plist, one at another path and a disabled
    /// schedule's are left for the Doctor row. Nothing is stored, so a plist laid down again is
    /// retired at the next success; a kept one is logged once a local day and tried again then.
    static func retireAfterSuccess(
        label: String, enabled: Bool, keptBecause: String? = nil, deps: Dependencies
    ) {
        guard enabled, label != AutomationHealth.tickerLabel, let own = deps.ownExecutable
        else { return }
        let url = deps.agentsDir.appendingPathComponent("\(label).plist")
        var info = stat()
        // The common case on every run: no plist, one file check.
        guard lstat(url.path, &info) == 0 else { return }
        if let keptBecause {
            // Said only for a plist the retire would take; another is left to the Doctor row.
            guard let bytes = try? BoundedFile.read(
                      url, limit: BoundedFile.documentLimit, followSymlinks: false,
                      inside: deps.agentsDir),
                  runs(own, bytes) else { return }
            deps.logOncePerDay("r5-kept-\(label)", "kept the pre-2.8 plist \(label): "
                + "\(keptBecause); the next run that finishes tries again")
            return
        }
        let result = LaunchAgentService.archiveAndRemove(
            labels: [label], includingManaged: true, in: deps.agentsDir,
            archiveDir: deps.archiveDir, bootout: deps.bootout, loadedState: deps.loadedState,
            accept: { runs(own, $0) })
        if result.removed == [label] {
            let notify = result.notifyLabels.isEmpty ? ""
                : "; its --notify webhook was not carried over (redacted in the archive copy)"
            deps.log("retired the pre-2.8 plist \(label): archived and removed, since the "
                + "background item runs this schedule\(notify)")
        } else if result.rejected == [label] {
            deps.logOncePerDay("r5-kept-\(label)", "kept the pre-2.8 plist \(label): launchd "
                + "did not confirm its job is unloaded, or it could not be archived or removed; "
                + "the next successful run tries again")
        }
    }

    /// The plist's program, links resolved, is `own`.
    private static func runs(_ own: URL, _ plist: Data) -> Bool {
        guard let dict = try? PropertyListSerialization.propertyList(from: plist, format: nil)
                as? [String: Any],
              let program = (dict["ProgramArguments"] as? [String])?.first, program.hasPrefix("/")
        else { return false }
        return URL(fileURLWithPath: program).resolvingSymlinksInPath().path
            == own.resolvingSymlinksInPath().path
    }

    // MARK: - R10

    static let oldArchiveFolderName = "_archived-launchagents"
    /// Most entries of one old folder looked at per sweep; the rest wait for the next one.
    static let maxEntries = 500
    /// Most names tried for one file (`a.plist`, `a-2.plist`, ...) before it is left in place.
    static let maxSuffix = 100

    struct ArchiveTally: Equatable {
        var redacted = 0, moved = 0, alreadyThere = 0, renamed = 0, foldersRemoved = 0, left = 0
        var changed: Bool { redacted + moved + alreadyThere + foldersRemoved > 0 }
        var line: String {
            "archived plists under the workspaces root: redacted \(redacted), moved \(moved)"
                + " (\(renamed) under a new name), already there \(alreadyThere),"
                + " folders removed \(foldersRemoved), left \(left)"
        }
    }

    /// R10: plists 2.2-2.9 archived into `<root>/_archived-launchagents`. Each is redacted in
    /// place (`--notify` values; 0600, its date kept); on a local root it is then copied into
    /// `archiveDir` under a name nothing holds, and the source is removed only once a file there
    /// has its exact bytes. A shared root keeps its files, redacted.
    @discardableResult
    static func moveArchivedPlists(deps: Dependencies) -> ArchiveTally {
        var tally = ArchiveTally()
        // The two roots are one folder on most Macs; the second pass then finds nothing.
        for root in deps.roots() { sweepOldArchive(under: root, deps: deps, tally: &tally) }
        if tally.changed {
            deps.log(tally.line)
        } else if tally.left > 0 {
            deps.logOncePerDay("r10-left", tally.line)
        }
        return tally
    }

    /// The old folder, opened once without following a link. Rewrites and removals go through
    /// `fd`, reads are confined below `root`, and a path step checks `isStill` first, so a folder
    /// swapped for a link or another folder after it was opened is never acted on.
    struct HeldFolder {
        let url: URL
        let root: URL
        let fd: Int32
        let identity: (dev: dev_t, ino: ino_t)

        var isStill: Bool {
            var info = stat()
            return lstat(url.path, &info) == 0
                && info.st_dev == identity.dev && info.st_ino == identity.ino
        }

        func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    }

    private static func sweepOldArchive(
        under root: URL, deps: Dependencies, tally: inout ArchiveTally
    ) {
        let url = root.appendingPathComponent(oldArchiveFolderName, isDirectory: true)
        // A link at the folder's name (ELOOP) or a file there (ENOTDIR) is never followed.
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno != ENOENT { tally.left += 1 }
            return
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { tally.left += 1; return }
        let folder = HeldFolder(url: url, root: root, fd: fd, identity: (info.st_dev, info.st_ino))
        let shared = deps.isShared(url)
        // A shared folder is a peer's too and can hold 500 files of 1 MB: once a local day.
        let key = "r10-shared-" + SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
            .hexString.prefix(16)
        if shared, !deps.claimDay(key) { return }
        guard let names = names(in: fd) else { tally.left += 1; return }
        for name in names {
            // A rewrite a crash left half done would keep the folder from ever emptying.
            if !shared, isStaleStaging(name, in: folder) {
                unlinkat(folder.fd, name, 0)
                continue
            }
            guard name.hasSuffix(".plist") else { continue }
            deps.interleave(.beforeRead, folder.file(name))
            guard let (bytes, mtime) = redactInPlace(name, in: folder, tally: &tally), !shared
            else { continue }
            moveOne(name, bytes: bytes, mtime: mtime, in: folder, deps: deps, tally: &tally)
        }
        // rmdir removes only an empty folder.
        if !shared, folder.isStill, rmdir(url.path) == 0 { tally.foldersRemoved += 1 }
    }

    /// `name` is a regular file staged as `AtomicInstall.stagedURL` names it (`.<name>.tmp-<uuid>`)
    /// and older than `AtomicInstall.staleStagingAge`.
    private static func isStaleStaging(_ name: String, in folder: HeldFolder) -> Bool {
        guard name.hasPrefix("."), let marker = name.range(of: ".tmp-", options: .backwards),
              UUID(uuidString: String(name[marker.upperBound...])) != nil else { return false }
        var info = stat()
        guard fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return false }
        let age = Date().timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec)
        return age > AtomicInstall.staleStagingAge
    }

    /// The names in the folder `fd` holds, at most `maxEntries` read: a peer can fill a shared
    /// folder, so the listing itself is bounded.
    private static func names(in fd: Int32) -> [String]? {
        let copy = dup(fd)
        guard copy >= 0 else { return nil }
        guard let dir = fdopendir(copy) else { close(copy); return nil }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard name != ".", name != ".." else { continue }
            guard names.count < maxEntries else { break }
            names.append(name)
        }
        return names
    }

    /// The bytes of `name` after redaction and its modification date, or nil (counted as left)
    /// when it is not a regular file with one link, cannot be read or cannot be rewritten.
    private static func redactInPlace(
        _ name: String, in folder: HeldFolder, tally: inout ArchiveTally
    ) -> (Data, timespec)? {
        var info = stat()
        // Gone: a racing sweep took it.
        guard fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        guard let data = try? BoundedFile.read(
            folder.file(name), limit: BoundedFile.documentLimit, followSymlinks: false,
            inside: folder.root)
        else { tally.left += 1; return nil }
        guard let redacted = LaunchAgentService.redactedPlistData(data), redacted != data else {
            return (data, info.st_mtimespec)
        }
        guard folder.isStill, write(redacted, as: name, in: folder, mtime: info.st_mtimespec)
        else { tally.left += 1; return nil }
        tally.redacted += 1
        return (redacted, info.st_mtimespec)
    }

    /// `data` as `name` in the held folder: staged exclusively beside it (0600, `mtime` kept),
    /// then renamed over it, which replaces a link at the name instead of following it.
    private static func write(
        _ data: Data, as name: String, in folder: HeldFolder, mtime: timespec
    ) -> Bool {
        let staged = AtomicInstall.stagedURL(for: folder.file(name)).lastPathComponent
        let fd = openat(
            folder.fd, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), mtime]
        let written = fchmod(fd, 0o600) == 0 && (try? handle.write(contentsOf: data)) != nil
            && futimens(fd, &times) == 0 && (try? handle.close()) != nil
        guard written, renameat(folder.fd, staged, folder.fd, name) == 0 else {
            unlinkat(folder.fd, staged, 0)
            return false
        }
        return true
    }

    private static func moveOne(
        _ name: String, bytes: Data, mtime: timespec, in folder: HeldFolder, deps: Dependencies,
        tally: inout ArchiveTally
    ) {
        let archive = deps.archiveDir
        let hash = SHA256.hash(data: bytes).hexString
        do { try WorkspacePaths.makeOwnerOnlyFolder(archive) } catch { tally.left += 1; return }
        guard let (dest, wrote) = place(
            bytes, hash: hash, name: name, mtime: mtime, in: archive, deps: deps)
        else { tally.left += 1; return }
        deps.interleave(.beforeRemove, dest)
        // Removed only when its bytes are at `dest` and it did not change since it was read.
        guard BoundedFile.fingerprint(dest, inside: archive)?.sha256 == hash,
              BoundedFile.fingerprint(folder.file(name), inside: folder.root)?.sha256 == hash,
              folder.isStill
        else { tally.left += 1; return }
        if unlinkat(folder.fd, name, 0) != 0, errno != ENOENT { tally.left += 1; return }
        if wrote {
            tally.moved += 1
            if dest.lastPathComponent != name { tally.renamed += 1 }
        } else {
            tally.alreadyThere += 1
        }
    }

    /// The name in `archive` that holds `bytes`: a file already holding them, else the first
    /// free name, written exclusively, so nothing there is ever replaced.
    private static func place(
        _ bytes: Data, hash: String, name: String, mtime: timespec, in archive: URL,
        deps: Dependencies
    ) -> (URL, wrote: Bool)? {
        let stem = (name as NSString).deletingPathExtension
        for n in 1...maxSuffix {
            let dest = archive.appendingPathComponent(n == 1 ? name : "\(stem)-\(n).plist")
            var info = stat()
            if lstat(dest.path, &info) != 0 {
                deps.interleave(.beforeWrite, dest)
                do {
                    try AtomicInstall.write(
                        bytes, to: dest, mode: 0o600, exclusive: true, modificationTime: mtime)
                    return (dest, true)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    // Written in between by a racing sweep: compared below.
                } catch {
                    return nil
                }
            }
            if BoundedFile.fingerprint(dest, inside: archive)?.sha256 == hash {
                return (dest, false)
            }
        }
        return nil
    }
}
