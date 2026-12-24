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
        /// `~/Library/Logs/JamfReports`, where pre-2.8 plists sent launchd's output.
        var logsDir: URL
        /// Move to this user's Trash.
        var trash: @Sendable (URL) throws -> Void
        /// `launchctl print user/<uid>/<label>`: a job loaded from a Background or ssh session.
        var userLoadedState: LaunchAgentService.LaunchctlCall = {
            LaunchAgentService.launchctl("print", $0, domain: "user")
        }
        /// What `~` in a plist's path stands for.
        var home: URL = FileManager.default.homeDirectoryForCurrentUser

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
                loadedState: { LaunchAgentService.launchctl("print", $0) },
                logsDir: LegacyResidueLog.logsDirectory(),
                trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        }

        private static func noteLogFailure(_ error: Error) {
            AppLogger.schedule.warning(
                "legacy-cleanup.log not written: \(error.englishDescription, privacy: .private)")
        }
    }

    enum Race: Sendable { case beforeRead, beforeWrite, beforeRemove }

    static func sweepPerMac(deps: Dependencies = .live) {
        trashLaunchdLogs(deps: deps)
        moveArchivedPlists(deps: deps)
    }

    // MARK: - R6

    /// R6: `<logsDir>/<label>/`, where launchd appended a pre-2.8 plist's stdout and stderr,
    /// uncapped. Each real `<label>` folder (a valid label, not the ticker's) moves to the Trash,
    /// unread, only when `<label>.plist` is gone (one `lstat`, before any launchctl call),
    /// `launchctl print` answers not loaded, and no plist left in `agentsDir` sends its output
    /// inside it. A plist that cannot be read, or a listing cut short, may name any folder, so
    /// every folder then stays; one read and not a property list names none. Past the file
    /// checks it runs at most once a local day (`claimDay`). Returns the number moved.
    @discardableResult
    static func trashLaunchdLogs(deps: Dependencies) -> Int {
        let fd = open(deps.logsDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        guard let listed = names(in: fd, limit: maxEntries + 1) else { return 0 }
        let names = listed.prefix(maxEntries)
        if listed.count > maxEntries {
            deps.logOncePerDay("r6-cut", "looked at the first \(maxEntries) entries of the "
                + "pre-2.8 launchd log folder only; the rest were not judged")
        }
        // Read once, and only when a folder reaches that gate.
        var outputPaths: [[String]]?, readPaths = false
        var moved = 0, claimed = false, calls = 0
        folders: for label in names {
            guard let info = candidate(label, in: fd, deps: deps) else { continue }
            // Once a local day past the file checks: a folder kept today would cost a launchctl
            // call and a plist read every wake. A day that cannot be stamped skips the step.
            if !claimed {
                guard deps.claimDay("r6-launchd-logs") else { break }
                claimed = true
            }
            guard holdsOnlyLaunchdLogs(label, in: fd) else {
                deps.logOncePerDay("r6-contents-\(label)", "kept the pre-2.8 launchd log folder "
                    + "\(label): it holds something other than launchd's stdout.log and stderr.log")
                continue
            }
            switch verdict(
                label, deps: deps, calls: &calls, paths: &outputPaths, read: &readPaths) {
            case .keep: continue
            case .stop: break folders
            case .trash: if trash(label, judged: info, deps: deps) { moved += 1 }
            }
        }
        if moved > 0 {
            deps.log("moved \(moved) launchd log folder\(moved == 1 ? "" : "s") of pre-2.8 "
                + "schedules to the Trash")
        }
        return moved
    }

    /// Most launchctl calls one sweep makes; the folders past them wait for the next day.
    static let maxLaunchctlCalls = 20

    private enum Verdict { case keep, stop, trash }

    /// Launchd's state in `gui/` and `user/`, then the output paths of the plists left (read
    /// into `paths` once). No launchctl answer, `maxLaunchctlCalls` reached, or a plist that
    /// could not be read stops the step for this sweep.
    private static func verdict(
        _ label: String, deps: Dependencies, calls: inout Int, paths: inout [[String]]?,
        read: inout Bool
    ) -> Verdict {
        // A job a Background or ssh session loaded is in `user/`, and `gui/` answers 113 for it.
        for ask in [deps.loadedState, deps.userLoadedState] {
            guard calls < maxLaunchctlCalls else { return .stop }
            calls += 1
            guard let state = ask(label) else {
                // 30 s a folder under the tick lock: tomorrow's sweep asks again.
                deps.logOncePerDay("r6-launchctl", "kept pre-2.8 launchd log folders: "
                    + "launchctl print did not answer")
                return .stop
            }
            guard state == LaunchAgentService.notLoadedExit else { return .keep }
        }
        if !read {
            (paths, read) = (remainingOutputPaths(in: deps.agentsDir, home: deps.home), true)
        }
        guard let paths else {
            deps.logOncePerDay("r6-held", "kept pre-2.8 launchd log folders: a plist in "
                + "LaunchAgents could not be read, so where it writes is unknown")
            return .stop
        }
        let folder = deps.logsDir.appendingPathComponent(label, isDirectory: true)
        return paths.contains { isInside($0, folder) } ? .keep : .trash
    }

    /// Moves the folder to the Trash while it is still the one judged; true when it moved.
    private static func trash(_ label: String, judged: stat, deps: Dependencies) -> Bool {
        let folder = deps.logsDir.appendingPathComponent(label, isDirectory: true)
        var now = stat()
        guard lstat(folder.path, &now) == 0, now.st_dev == judged.st_dev,
              now.st_ino == judged.st_ino else { return false }
        do {
            try deps.trash(folder)
            return true
        } catch {
            // Gone: the tick and the app swept together and the other one moved it.
            if lstat(folder.path, &now) == 0 {
                deps.logOncePerDay("r6-kept-\(label)", "kept the pre-2.8 launchd log folder "
                    + "\(label): it could not be moved to the Trash; a sweep on a later day "
                    + "tries again")
            }
            return false
        }
    }

    /// The folder's `stat` when `label` is a real folder (not a link) named by a valid label
    /// other than the ticker's, and nothing is at `<label>.plist`: anything there, or a check
    /// that fails, keeps the folder with no launchctl call.
    private static func candidate(_ label: String, in fd: Int32, deps: Dependencies) -> stat? {
        guard LaunchAgentWriter.isValidLabel(label), label != AutomationHealth.tickerLabel
        else { return nil }
        var info = stat(), plist = stat()
        guard fstatat(fd, label, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFDIR,
              lstat(deps.agentsDir.appendingPathComponent("\(label).plist").path, &plist) != 0,
              errno == ENOENT else { return nil }
        return info
    }

    /// Names that launchd's redirect, Finder and the old Python multi-profile runner
    /// (`status.json`) put in a `<label>` folder; nothing in 2.0-2.7 rotated these files
    /// (`LaunchAgentLogRotator` covered `automation/logs` only).
    private static let launchdLogNames: Set<String> = [
        "stdout.log", "stderr.log", ".DS_Store", "status.json",
    ]

    /// The `<label>` folder, opened without following a link, holds only regular files named in
    /// `launchdLogNames`; anything else may be an operator's own.
    private static func holdsOnlyLaunchdLogs(_ label: String, in fd: Int32) -> Bool {
        let folder = openat(fd, label, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { return false }
        defer { close(folder) }
        // One more entry than there are allowed names always holds one that is not allowed.
        guard let entries = names(in: folder, limit: launchdLogNames.count + 1) else {
            return false
        }
        return entries.allSatisfy { name in
            var info = stat()
            return launchdLogNames.contains(name)
                && fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0
                && info.st_mode & S_IFMT == S_IFREG
        }
    }

    /// `path` with a leading `~` or `~/` read as `home`; `~user` as that user's home.
    private static func expandingTilde(_ path: String, home: URL) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") {
            return home.appendingPathComponent(String(path.dropFirst(2))).path
        }
        return (path as NSString).expandingTildeInPath
    }

    /// The `StandardOutPath` and `StandardErrorPath` of every `*.plist` in `agents`, each in
    /// the forms a path can take (as written, links resolved; `~` expanded, relative to
    /// `WorkingDirectory`). Read raw, so a Python-era plist counts. Nil when one could not be
    /// read (a link, a second hard link, too large) or the listing was cut short.
    static func remainingOutputPaths(
        in agents: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [[String]]? {
        let fd = open(agents.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? [] : nil }
        defer { close(fd) }
        guard let names = names(in: fd, limit: maxEntries + 1), names.count <= maxEntries
        else { return nil }
        var paths: [[String]] = []
        for name in names where name.lowercased().hasSuffix(".plist") {
            guard let data = try? BoundedFile.read(
                agents.appendingPathComponent(name), limit: BoundedFile.documentLimit,
                followSymlinks: false, inside: agents)
            else { return nil }
            guard let dict = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any] else { continue }
            let base = URL(
                fileURLWithPath: expandingTilde(
                    dict["WorkingDirectory"] as? String ?? "/", home: home),
                isDirectory: true)
            for key in ["StandardOutPath", "StandardErrorPath"] {
                guard let raw = dict[key] as? String else { continue }
                let url = URL(
                    fileURLWithPath: expandingTilde(raw, home: home), relativeTo: base)
                paths.append(forms(of: url))
            }
        }
        return paths
    }

    /// `url` as written and with links resolved, each with and without `/private`, lowercased:
    /// APFS folds case and `/var` is `/private/var`.
    static func forms(of url: URL) -> [String] {
        Set([url.standardizedFileURL.path, url.resolvingSymlinksInPath().path].flatMap {
            [$0, $0.hasPrefix("/private/") ? String($0.dropFirst(8)) : "/private" + $0]
        }).map { $0.lowercased() }
    }

    /// One of a path's `forms` is `folder` or inside it.
    private static func isInside(_ path: [String], _ folder: URL) -> Bool {
        let folders = forms(of: folder)
        return path.contains { p in folders.contains { p == $0 || p.hasPrefix($0 + "/") } }
    }

    // MARK: - R5

    /// R5: the tick just ran `label`'s schedule to the end (`TickLoop.runDue`), so a pre-2.8
    /// plist launchd still fires for it is a second copy. `<label>.plist` is retired through
    /// `LaunchAgentService.archiveAndRemove` (reserved labels too) only when the schedule is
    /// enabled and the plist runs this app: its `ProgramArguments[0]`, links resolved, is
    /// `ownExecutable`, links resolved, and the schedule's time (`cadence`) is the time the plist
    /// fires at (`runsAt`). A Python-era plist, one at another path, one timed otherwise and a
    /// disabled schedule's are left for the Doctor row. Nothing is stored, so a plist laid down again is
    /// retired at the next success; a kept one is logged once a local day and tried again then.
    static func retireAfterSuccess(
        label: String, enabled: Bool, cadence: String, keptBecause: String? = nil,
        deps: Dependencies
    ) {
        guard enabled, label != AutomationHealth.tickerLabel,
              LaunchAgentWriter.isValidLabel(label), let own = deps.ownExecutable
        else { return }
        let url = deps.agentsDir.appendingPathComponent("\(label).plist")
        var info = stat()
        // The common case on every run: no plist, one file check.
        guard lstat(url.path, &info) == 0 else { return }
        func held() -> Data? {
            try? BoundedFile.read(
                url, limit: BoundedFile.documentLimit, followSymlinks: false,
                inside: deps.agentsDir)
        }
        // Retiring a file whose times the schedule does not give would change when it runs. A
        // managed plist is the policy's to replace, whatever its times.
        func sameTimes(_ bytes: Data) -> Bool {
            ManagedAutomation.owns(label) || runsAt(cadence, bytes)
        }
        if let bytes = held(), runs(own, bytes), !sameTimes(bytes) {
            deps.logOncePerDay("r5-kept-\(label)", "kept the pre-2.8 plist \(label): the app's "
                + "schedule does not run at the times that file does")
            return
        }
        if let keptBecause {
            // Said only for a plist the retire would take; another is left to the Doctor row.
            guard let bytes = held(), runs(own, bytes) else { return }
            deps.logOncePerDay("r5-kept-\(label)", "kept the pre-2.8 plist \(label): "
                + "\(keptBecause); the next run that finishes all its work tries again")
            return
        }
        let result = LaunchAgentService.archiveAndRemove(
            labels: [label], includingManaged: true, in: deps.agentsDir,
            archiveDir: deps.archiveDir, bootout: deps.bootout, loadedState: deps.loadedState,
            accept: { runs(own, $0) && sameTimes($0) })
        if result.removed == [label] {
            let notify = result.notifyLabels.isEmpty ? ""
                : "; its --notify webhook was not carried over (redacted in the archive copy)"
            deps.log("retired the pre-2.8 plist \(label): archived and removed, since the "
                + "background item runs this schedule\(notify)")
        } else if result.rejected == [label] {
            deps.logOncePerDay("r5-kept-\(label)", "kept the pre-2.8 plist \(label): "
                + "\(result.causes[label] ?? "it was not removed"); the next run that finishes "
                + "all its work tries again")
        }
    }

    /// The schedule time `cadence` fires at every time `plist` does and at no other. A plist with
    /// no trigger of its own has none to lose; a time that cannot be read reproduces none.
    /// `RunAtLoad` beside a time is the catch-up releases before 2.8 wrote, which the tick does.
    static func runsAt(_ cadence: String, _ plist: Data) -> Bool {
        guard let dict = try? PropertyListSerialization.propertyList(from: plist, format: nil)
                as? [String: Any],
              ["StartInterval", "WatchPaths", "QueueDirectories", "KeepAlive", "StartOnMount",
               "LaunchEvents", "Sockets", "MachServices"].allSatisfy({ dict[$0] == nil })
        else { return false }
        guard let timed = dict["StartCalendarInterval"] else {
            return dict["RunAtLoad"] as? Bool != true
        }
        guard let entries = (timed as? [[String: Int]]) ?? (timed as? [String: Int]).map({ [$0] }),
              let wanted = try? LaunchAgentWriter.calendarIntervals(for: cadence)
        else { return false }
        return Set(entries) == Set(wanted)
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
        // The two roots are one folder on most Macs (or a link to it): once, so a file left in
        // it counts once.
        var seen = Set<String>()
        for root in deps.roots() where seen.insert(root.resolvingSymlinksInPath().path).inserted {
            sweepOldArchive(under: root, deps: deps, tally: &tally)
        }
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
    /// and older than `AtomicInstall.staleStagingAge` by `stagingAgeStamp`.
    private static func isStaleStaging(_ name: String, in folder: HeldFolder) -> Bool {
        guard name.hasPrefix("."), let marker = name.range(of: ".tmp-", options: .backwards),
              UUID(uuidString: String(name[marker.upperBound...])) != nil else { return false }
        var info = stat()
        guard fstatat(folder.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return false }
        return Date().timeIntervalSince(AtomicInstall.stagingAgeStamp(info))
            > AtomicInstall.staleStagingAge
    }

    /// The names in the folder `fd` holds, at most `maxEntries` read: a peer can fill a shared
    /// folder, so the listing itself is bounded.
    private static func names(in fd: Int32, limit: Int = maxEntries) -> [String]? {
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
            guard names.count < limit else { break }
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
