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
                })
        }

        private static func noteLogFailure(_ error: Error) {
            AppLogger.schedule.warning(
                "legacy-cleanup.log not written: \(error.englishDescription, privacy: .private)")
        }
    }

    enum Race: Sendable { case beforeWrite, beforeRemove }

    static func sweepPerMac(deps: Dependencies = .live) {
        moveArchivedPlists(deps: deps)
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

    private static func sweepOldArchive(
        under root: URL, deps: Dependencies, tally: inout ArchiveTally
    ) {
        let folder = root.appendingPathComponent(oldArchiveFolderName, isDirectory: true)
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return }
        // A link at the folder's name is never followed.
        guard info.st_mode & S_IFMT == S_IFDIR else { tally.left += 1; return }
        let move = !deps.isShared(root)
        // Bounded while listing: a peer can fill a shared folder.
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants])
        else { tally.left += 1; return }
        var read = 0
        for case let source as URL in entries {
            read += 1
            if read > maxEntries { break }
            guard source.pathExtension == "plist",
                  let (bytes, mtime) = redactInPlace(source, in: folder, tally: &tally), move
            else { continue }
            moveOne(source, bytes: bytes, mtime: mtime, in: folder, deps: deps, tally: &tally)
        }
        // rmdir removes only an empty folder.
        if move, rmdir(folder.path) == 0 { tally.foldersRemoved += 1 }
    }

    /// The bytes at `source` after redaction and its modification date, or nil (counted as left)
    /// when it is not a regular file with one link, cannot be read or cannot be rewritten.
    private static func redactInPlace(
        _ source: URL, in folder: URL, tally: inout ArchiveTally
    ) -> (Data, timespec)? {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { return nil }  // gone: a racing sweep took it
        guard let data = try? BoundedFile.read(
            source, limit: BoundedFile.documentLimit, followSymlinks: false, inside: folder)
        else { tally.left += 1; return nil }
        guard let redacted = LaunchAgentService.redactedPlistData(data), redacted != data else {
            return (data, info.st_mtimespec)
        }
        do {
            try AtomicInstall.write(
                redacted, to: source, mode: 0o600, modificationTime: info.st_mtimespec)
            tally.redacted += 1
            return (redacted, info.st_mtimespec)
        } catch {
            tally.left += 1
            return nil
        }
    }

    private static func moveOne(
        _ source: URL, bytes: Data, mtime: timespec, in folder: URL, deps: Dependencies,
        tally: inout ArchiveTally
    ) {
        let archive = deps.archiveDir
        let hash = SHA256.hash(data: bytes).hexString
        do { try WorkspacePaths.makeOwnerOnlyFolder(archive) } catch { tally.left += 1; return }
        guard let (dest, wrote) = place(
            bytes, hash: hash, name: source.lastPathComponent, mtime: mtime, in: archive,
            deps: deps)
        else { tally.left += 1; return }
        deps.interleave(.beforeRemove, dest)
        // Removed only when its bytes are at `dest` and it did not change since it was read.
        guard BoundedFile.fingerprint(dest, inside: archive)?.sha256 == hash,
              BoundedFile.fingerprint(source, inside: folder)?.sha256 == hash
        else { tally.left += 1; return }
        if unlink(source.path) != 0, errno != ENOENT { tally.left += 1; return }
        if wrote {
            tally.moved += 1
            if dest.lastPathComponent != source.lastPathComponent { tally.renamed += 1 }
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
