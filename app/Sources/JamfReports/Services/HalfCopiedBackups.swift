import Foundation

/// The hidden `.<name>.tmp-<uuid>` folders a 2.12.0 workspace merge staged in a workspace's
/// backups folder and left when it stopped partway through a backup copy. This build copies no
/// backups, so nothing writes them, and nothing reads or removes them either: the Backups view
/// and the prune skip hidden folders and the temp sweep matches `.tmp-` only. The Config Doctor
/// lists them and, when a person clicks, `move` carries them into the merged folder. Nothing is
/// deleted: a rename within the workspaces folder, never a copy.
enum HalfCopiedBackups {

    struct Folder: Equatable, Sendable {
        /// The hidden name on disk.
        let name: String
        /// Bytes of the regular files in it; nil when it holds more entries than `maxEntriesSized`.
        let bytes: Int64?
        /// When it last changed (status-change time, as the staging sweep judges age).
        let changed: Date
    }

    /// What a Doctor row lists and a click acts on: `move` compares the whole list, so a folder
    /// that grew, appeared or went between the two is refused.
    struct Found: Equatable, Sendable {
        let folders: [Folder]
        /// The sum of every folder's size; nil when any is unknown.
        var totalBytes: Int64? {
            folders.reduce(Int64?.some(0)) { sum, folder in
                guard let sum, let bytes = folder.bytes else { return nil }
                return BackupSpace.sum(sum, bytes)
            }
        }
    }

    struct Moved: Equatable, Sendable {
        /// The hidden names that are now in the merged folder.
        let moved: [String]
        /// Names that stayed where they were, each with why.
        let stayed: [Stayed]
        /// The folder the moved ones are in.
        let destination: URL
    }

    struct Stayed: Equatable, Sendable {
        let name: String
        let reason: String
    }

    enum MoveError: Error, Equatable {
        /// The list differs from the one shown.
        case changedSinceShown
        /// No workspace folder, no backups folder or no merged folder to move into.
        case unavailable(String)
        /// The folder this move would create is already there.
        case destinationExists
    }

    /// A folder changed within this long may still be written by a merge another Mac's older
    /// build is running on shared storage, so it is not listed.
    static let minimumAge: TimeInterval = 3600

    /// Most entries of one folder the size count reads.
    static let maxEntriesSized = 20_000

    /// Most entries the size counts read in one `find`, across every folder: past it a folder's
    /// size is unknown, so a peer cannot make one Doctor load walk millions of entries.
    static let totalEntryBudget = 100_000

    /// The listed folders, or nil when there are none or the folder cannot be judged (it cannot
    /// be listed, or holds more hidden names than a sweep reads: that one is logged, as a folder
    /// with none is not).
    static func find(
        profile: String, now: Date = Date(), entryBudget: Int = totalEntryBudget
    ) -> Found? {
        guard let backups = BackupMaintenance.backupsRoot(for: profile) else { return nil }
        guard let staged = AtomicInstall.stagedFolders(in: backups) else {
            AppLogger.event(.collect, .notice,
                            "half-copied backups not checked: the backups folder could not be judged")
            return nil
        }
        var budget = entryBudget
        let folders = staged.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url -> Folder? in
                var info = stat()
                // shortcut: a folder that cannot be examined is left out and not counted, as the
                // staging sweep does; upgrade when the row should say how many were not judged.
                guard lstat(url.path, &info) == 0 else { return nil }
                // A folder's own change time does not move when a file deep inside is written,
                // so the newest one the size walk meets counts too.
                let walk = size(of: url, budget: &budget)
                let changed = max(AtomicInstall.stagingAgeStamp(info), walk.newest ?? .distantPast)
                // A walk that did not finish saw only part of the folder, so a file written in
                // the rest may be newer than `changed`: wait as long as the sweep does.
                let quiet = walk.bytes == nil ? AtomicInstall.staleStagingAge : minimumAge
                guard now.timeIntervalSince(changed) >= quiet else { return nil }
                return Folder(name: url.lastPathComponent, bytes: walk.bytes, changed: changed)
            }
        return folders.isEmpty ? nil : Found(folders: folders)
    }

    /// Moves each folder of `shown` to `<workspaces>/_merged/<workspace>-half-copies-<stamp>/`,
    /// its name without the leading dot so Finder lists it. A folder that cannot move (a link on
    /// the way, a name already taken, another volume) stays where it is and is named in the
    /// result; the rest still move. Throws before moving anything when the list changed since it
    /// was shown or the destination cannot be made. `beforeEachMove` runs with a folder's
    /// source just before the checks that guard its rename, for a test that swaps it then.
    static func move(
        profile: String, shown: Found, now: Date = Date(),
        beforeEachMove: (URL) -> Void = { _ in }
    ) throws -> Moved {
        guard let id = WorkspaceID(profile),
              let workspace = ProfileService.workspaceURL(for: profile),
              let backups = BackupMaintenance.backupsRoot(for: profile) else {
            throw MoveError.unavailable(L("this workspace has no backups folder"))
        }
        // Not "changed since shown": a folder that cannot be listed has not changed.
        guard AtomicInstall.stagedFolders(in: backups) != nil else {
            throw MoveError.unavailable(L("the backups folder could not be listed"))
        }
        guard find(profile: profile, now: now) == shown else { throw MoveError.changedSinceShown }
        // After the walk `find` makes, which a peer's folder can lengthen, and right before
        // `mergedFolder`, which makes and re-modes a folder through the workspaces folder: a peer
        // can point that folder, or the workspace's own, into shared storage.
        do {
            try WorkspacePaths.rejectLinkedWorkspace(
                workspace, root: ProfileService.workspacesRoot(),
                operation: "moving half-copied backups")
        } catch { throw MoveError.unavailable(reason(of: error)) }
        let destination = try mergedFolder(for: id, now: now)
        var moved: [String] = []
        var stayed: [Stayed] = []
        for folder in shown.folders {
            let source = backups.appendingPathComponent(folder.name, isDirectory: true)
            let target = destination.appendingPathComponent(String(folder.name.dropFirst()),
                                                            isDirectory: true)
            do {
                beforeEachMove(source)
                try WorkspaceMergeExecutor.requireNoLinkedAncestor(source)
                // The merged folder is peer-writable too: a link swapped in for it after it
                // was made must not take the folder somewhere else.
                try WorkspaceMergeExecutor.requireNoLinkedAncestor(target)
                var info = stat()
                guard lstat(source.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                    throw POSIXError(.ENOTDIR)
                }
                try AtomicInstall.installExclusive(source, at: target)
                moved.append(folder.name)
            } catch {
                stayed.append(Stayed(name: folder.name, reason: reason(of: error)))
            }
        }
        // An empty folder this call made is not a record of anything.
        if moved.isEmpty { rmdir(destination.path) }
        AppLogger.event(.collect, .notice,
                        "half-copied backups moved: \(moved.count), stayed: \(stayed.count)")
        return Moved(moved: moved, stayed: stayed, destination: destination)
    }

    private static func mergedFolder(for id: WorkspaceID, now: Date) throws -> URL {
        let mergedRoot: URL
        do {
            mergedRoot = try WorkspacePaths.confinedFolder(
                ["_merged"], under: ProfileService.workspacesRoot())
            try WorkspacePaths.makeOwnerOnlyFolder(mergedRoot)
        } catch {
            throw MoveError.unavailable(reason(of: error))
        }
        let stamp = WorkspaceMergePlan.stampFormatter.string(from: now)
        let folder = mergedRoot.appendingPathComponent(
            "\(id.pathComponent)-half-copies-\(stamp)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw MoveError.destinationExists
        } catch {
            throw MoveError.unavailable(reason(of: error))
        }
        return folder
    }

    /// Regular-file bytes under `folder` and the newest change time of anything in it, links
    /// counted as nothing and never followed. The bytes are nil ("unknown", never a smaller
    /// number) when an entry cannot be read or `budget` or `maxEntriesSized` runs out.
    private static func size(
        of folder: URL, budget: inout Int
    ) -> (bytes: Int64?, newest: Date?) {
        var failed = false
        var exhausted = false
        var newest: Date?
        var total: Int64 = 0
        var read = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .attributeModificationDateKey]
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [],
            errorHandler: { _, _ in failed = true; return false }) else { return (nil, nil) }
        for case let url as URL in entries {
            read += 1
            budget -= 1
            if read > maxEntriesSized || budget < 0 { exhausted = true; break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                failed = true
                continue
            }
            if let changed = values.attributeModificationDate, changed > newest ?? .distantPast {
                newest = changed
            }
            guard values.isRegularFile == true else { continue }
            guard let bytes = values.fileSize else { failed = true; continue }
            total = BackupSpace.sum(total, Int64(bytes))
        }
        return (failed || exhausted ? nil : total, newest)
    }

    private static func reason(of error: Error) -> String {
        if let config = error as? ConfigService.ConfigError {
            switch config {
            case .linkedWorkspacesFolder:
                return L("the workspaces folder is a link into shared storage, so nothing was moved; choose a real folder in Settings, under Workspace location")
            case .symlinkDestination:
                return L("this workspace's folder is a link inside a shared folder, so nothing was moved; replace the link with a real folder")
            default: break
            }
        }
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EEXIST: return L("a folder with that name is already in the merged folder")
            case .EXDEV: return L("it is on another volume than the merged folder")
            case .ENOTDIR: return L("it is no longer a folder")
            case .EACCES, .EPERM: return L("permission was denied")
            default: return String(cString: strerror(posix.code.rawValue))
            }
        }
        return error.englishDescription
    }
}
