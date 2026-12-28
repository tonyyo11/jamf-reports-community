import AppKit
import Foundation

/// The app's part of the upgrade from `JamfReports.app`. The package renames that folder and
/// leaves a link at the old name; a drag install leaves a whole second copy beside the new one.
enum RenameUpgrade {
    static let oldApp = URL(fileURLWithPath: "/Applications/JamfReports.app", isDirectory: true)
    /// Where the package installs: every account's copy, so no other copy offers to remove it.
    static let packagedApp = URL(fileURLWithPath: "/Applications/Junco.app", isDirectory: true)
    static let identifier = "com.tonyyo.jamfreports"
    static let recordPathKey = "tickerRecordPath"
    /// The date of the link the record was moved under: a package run again leaves a new one.
    static let recordLinkKey = "tickerRecordLinkDate"
    /// Set from `unregister()` until `register()` succeeds. The item reads as not registered in
    /// between, which must not count as moved.
    static let pendingKey = "tickerRecordPending"

    /// Where an installed copy lives. One run from a disk image or Downloads offers to remove
    /// nothing, so it can never offer the installed app.
    static let installFolders = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true),
    ]

    /// The other copies found, and the Team ID they were checked against.
    typealias Found = (copies: [URL], teamID: String)

    /// A process started by the old app name would record that name, which goes with the link.
    static func startedFromOldName(executable: URL?) -> Bool {
        executable?.path.hasPrefix(oldApp.path + "/") == true
    }

    /// The `.app` an executable sits in, nil for a bare binary (`swift run`, tests).
    static func bundle(holding executable: URL?) -> URL? {
        guard let executable else { return nil }
        let bundle = executable.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" ? bundle : nil
    }

    // MARK: - The background item and the link

    /// Run at a launch a person made; the tick and a scheduled run never move the item.
    static func finishAtLaunch() {
        // A harness run registers nothing (as `JamfReportsCLI.bootstrapTicker`).
        guard !WorkspaceRootStore.isIsolatedTestRun() else { return }
        let executable = Bundle.main.executableURL
        guard let running = bundle(holding: executable) else { return }
        let launchedFrom = executable?.path ?? ""
        let answered: Void? = LoginItemsCall.run {
            moveTickerRecord(running: running, launchedFrom: launchedFrom)
        }
        if answered == nil {
            AppLogger.schedule.notice("stopped waiting for the background item to move")
        }
    }

    /// The one writer of the record an administrator reads before removing the old-name link
    /// (wiki page 15). `nil` forgets it, which every reader takes as "not moved". A path says
    /// the item is this app's now, which answers an old window before it.
    static func keepRecord(_ path: String?, in defaults: UserDefaults) {
        if let path {
            defaults.set(path, forKey: recordPathKey)
            if anOldWindowRan(defaults) {
                defaults.removeObject(forKey: WorkspaceMigration.sentinelKey)
            }
        } else {
            defaults.removeObject(forKey: recordPathKey)
        }
    }

    /// A 2.x window writes its version under `WorkspaceMigration.sentinelKey`. Since the record
    /// was made it may have taken the background item and been removed, which leaves the item
    /// failing to start until a restart while its status still reads enabled.
    static func anOldWindowRan(_ defaults: UserDefaults) -> Bool {
        defaults.string(forKey: WorkspaceMigration.sentinelKey)?.hasPrefix("2.") == true
    }

    /// Moves this account's background item record to where the app now is, then removes the
    /// link. It unregisters first because after a rename in place `register()` alone left the
    /// item failing to start. With a second copy installed, `register()` does move the record to
    /// the copy that calls it (`applyAutomationPolicy`, `bootstrapTickerHeadless`).
    /// The stored path is per account, so a second person on the Mac is handled when they open
    /// the app. Until then the link stays for them where `otherAccountsMayUseTheApp` sees them.
    static func moveTickerRecord(
        running: URL, launchedFrom: String, oldApp: URL = oldApp, homes: URL = homesFolder,
        agents: URL = LaunchAgentService.agentsDir,
        commandLink: URL = CLIInstaller.defaultTargetDir
            .appendingPathComponent(CLIInstaller.linkName),
        registrar: any TickerRegistrar = SMAppServiceRegistrar(),
        defaults: UserDefaults = AppSupport.defaults,
        lock: TickLock = TickLock(url: TickLock.defaultURL),
        wanted: () -> Bool? = { WorkspaceStore.currentWantsTicker() }
    ) {
        // The version first: a sweep in another process forgets the record and then writes over
        // the old version, so reading in the other order can miss both.
        let oldWindow = anOldWindowRan(defaults)
        // Forgotten before anything else: no way out of here, a hang included, leaves an old
        // answer. It is written back once this launch knows it holds.
        let recorded = defaults.string(forKey: recordPathKey)
        keepRecord(nil, in: defaults)
        let old = oldApp.path
        let folder = { (url: URL) in url.deletingLastPathComponent().resolvingSymlinksInPath().path }
        // Registering from a process started by the old path would record the old path again.
        guard folder(running) == folder(oldApp), running.lastPathComponent != oldApp.lastPathComponent,
              !launchedFrom.hasPrefix(old + "/")
        else { return }

        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: old)
        let isLink = link != nil
        let linkIsOurs = isLink
            && oldApp.resolvingSymlinksInPath().path == running.resolvingSymlinksInPath().path
        let attributes = try? FileManager.default.attributesOfItem(atPath: old)
        // The link's own date; nil with no link of ours.
        let linkDate = linkIsOurs
            ? (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 : nil
        // A copy at the old name takes the record back when it runs: the move is due again.
        let taken = !isLink && attributes != nil
        let moved = !taken && !oldWindow && recorded == running.path
            && (linkDate == nil || linkDate == defaults.double(forKey: recordLinkKey))
        if moved { keepRecord(running.path, in: defaults) }
        // A copy still at the old name owns the record until it is removed.
        guard linkIsOurs || (attributes == nil && !moved) else { return }

        if !moved {
            guard registerAgain(registrar, defaults: defaults, lock: lock, wanted: wanted)
            else { return }
            keepRecord(running.path, in: defaults)
            if let linkDate { defaults.set(linkDate, forKey: recordLinkKey) }
        }
        if linkIsOurs {
            removeLink(at: old, reading: link, homes: homes, agents: agents, command: commandLink)
        }
    }

    /// Removes the link at the old name, unless something may still run through it.
    private static func removeLink(
        at old: String, reading link: String?, homes: URL, agents: URL, command: URL
    ) {
        // shortcut: the link's text only; follow a chain if the app ever writes one
        let through = try? FileManager.default.destinationOfSymbolicLink(atPath: command.path)
        if otherAccountsMayUseTheApp(homes: homes) {
            AppLogger.schedule.notice("old-name link kept: another account may use the app")
        } else if through?.hasPrefix(old + "/") == true {
            AppLogger.schedule.notice("old-name link kept: the command link reads through it")
        } else if let job = jobThatMayStartTheApp(by: old, in: agents) {
            let name = job.lastPathComponent
            AppLogger.schedule.notice(
                "old-name link kept: \(name, privacy: .private) may start it, or cannot be read")
        } else if (try? FileManager.default.destinationOfSymbolicLink(atPath: old)) == link,
                  // Read again: the registration and the reads above take time.
                  unlink(old) != 0 {
            // A standard account: the link stays and scheduled runs go on through it.
            let code = errno
            AppLogger.schedule.notice("the link at the old app name stays: errno \(code)")
        }
    }

    /// A schedule file from before 2.8 can start the app by the old name at times the app does
    /// not run. Returns the first such file, or the folder itself when it cannot be listed.
    private static func jobThatMayStartTheApp(by old: String, in agents: URL) -> URL? {
        guard let files = FileManager.snapshotFolderEntries(
            in: agents, includingPropertiesForKeys: nil, options: []
        ) else {
            var entry = stat()
            return lstat(agents.path, &entry) == 0 || errno != ENOENT ? agents : nil
        }
        return files.filter { $0.pathExtension == "plist" }.first { file in
            let data: Data
            do {
                data = try BoundedFile.read(file, limit: BoundedFile.documentLimit)
            } catch BoundedFile.Failure.unreadable(ENOENT), BoundedFile.Failure.notRegular {
                return false  // gone, or nothing launchd would load
            } catch {
                return true  // what cannot be read may start it
            }
            guard let job = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any]
            else { return false }
            let words = (job["ProgramArguments"] as? [Any] ?? []).compactMap { $0 as? String }
            return (words + [job["Program"] as? String ?? ""]).contains { $0.contains(old) }
        }
    }

    /// Where the accounts' home folders are.
    static let homesFolder = URL(fileURLWithPath: "/Users", isDirectory: true)

    /// Whether another account on this Mac may still start its runs by the old name: removing
    /// the link stops them until that account opens the app, and after a restart the link does
    /// not bring them back. Its home holds the app's folder, or cannot be looked into, or a
    /// configuration profile puts every account's folder elsewhere.
    static func otherAccountsMayUseTheApp(
        homes: URL = homesFolder, ownHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        rootIsManaged: Bool = ManagedPreference.isForced(WorkspaceRootStore.defaultsKey)
    ) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: homes.path)
        else { return true }
        let own = identity(ownHome)
        let folder = WorkspaceRootStore.defaultRoot.lastPathComponent
        return names.contains { name in
            guard name != "Shared", name != "Guest" else { return false }
            let home = homes.appendingPathComponent(name)
            var entry = stat()
            // Followed: a home may be a link to another volume, which may not be mounted.
            guard stat(home.path, &entry) == 0 else { return true }
            guard entry.st_mode & S_IFMT == S_IFDIR, identity(home) != own else { return false }
            if rootIsManaged || lstat(home.appendingPathComponent(folder).path, &entry) == 0 {
                return true
            }
            return errno != ENOENT
        }
    }

    /// The tick lock for one registration: unregistering kills a tick that is running. Given
    /// back after the Login Items limit even when the call never answers, which would
    /// otherwise turn every tick away for as long as the app stays open.
    static func claimForRegistration(
        _ lock: TickLock, limit: TimeInterval = LoginItemsCall.limit
    ) -> TickLock.Claim {
        let claim = lock.claim()
        if case .acquired(let hold) = claim {
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { hold.release() }
        }
        return claim
    }

    /// Makes the record from where the app now is. False when that could not be done, so the
    /// next launch tries again. `lock` is nil when the caller already holds it.
    private static func registerAgain(
        _ registrar: any TickerRegistrar, defaults: UserDefaults, lock: TickLock?,
        wanted: () -> Bool? = { nil }
    ) -> Bool {
        let status = registrar.status
        switch status {
        case .requiresApproval, .unavailable:
            return false
        case .notRegistered where !defaults.bool(forKey: pendingKey):
            return true
        case .notRegistered, .enabled:
            let claim = lock.map { claimForRegistration($0) }
            if case .heldElsewhere? = claim {
                AppLogger.schedule.notice("a run is under way: the background item moves later")
                return false
            }
            defer { if case .acquired(let hold)? = claim { hold.release() } }
            // Read again under the lock: what is wanted (nil, unknown, counts as wanted) and
            // what Login Items says may have changed since the first read.
            guard wanted() != false, registrar.status == status else {
                AppLogger.schedule.notice("the background item changed: left for the next launch")
                return false
            }
            defaults.set(true, forKey: pendingKey)
            do {
                if status == .enabled { try registrar.unregister() }
                try registrar.registerNoting(in: defaults)
            } catch {
                let reason = error.englishDescription
                fputs("[warn] could not register the background item again: \(reason)\n", stderr)
                AppLogger.schedule.error(
                    "could not register the background item again: \(reason, privacy: .private)")
                return false
            }
            defaults.removeObject(forKey: pendingKey)
            return true
        }
    }

    // MARK: - A second copy

    enum Removal: Equatable {
        case removed
        /// Removed, but the background item could not be made again from this app.
        case removedNotRegistered
        /// It is no longer the copy that was checked.
        case changed
        /// The signature check did not answer in time.
        case unverified
        /// A run holds the tick lock, so the background item could not be made again.
        case busy
    }

    /// Moves a second copy to the Trash, or notes that it is already gone, and then makes the
    /// background item again. The lock is held across both: a copy trashed while the item
    /// cannot be made again leaves scheduled runs on the copy in the Trash.
    @MainActor
    static func remove(
        _ copy: URL, teamID: String, lock: TickLock = TickLock(url: TickLock.defaultURL),
        account: uid_t = getuid(), checkLimit: TimeInterval = LoginItemsCall.limit,
        verify: @escaping @Sendable (URL, String) -> Bool
            = CodeSignVerifier.verify(url:expectedTeamID:),
        recycle: @MainActor (URL) async throws -> Void = {
            _ = try await NSWorkspace.shared.recycle([$0])
        },
        afterRemoval: @MainActor () async -> Bool = { await registerFromRunningBundle() }
    ) async throws -> Removal {
        // Held until this returns. The signature check and the Login Items call each have a
        // limit of their own; the Trash move has none.
        let claim = lock.claim()
        if case .heldElsewhere = claim { return .busy }
        defer { if case .acquired(let hold) = claim { hold.release() } }
        if !isGone(copy) {
            // The check takes time and the Trash goes by path: what is moved has to be what was
            // there when the check started.
            var checked = stat(), now = stat()
            let seen = lstat(copy.path, &checked) == 0
            // Off the main actor: the signature check reads the whole bundle. A check that
            // never answers would otherwise turn every tick away while the app stays open.
            let answer = await Task.detached {
                LoginItemsCall.run(within: checkLimit) {
                    isOurCopy(copy, teamID: teamID, verify: verify)
                }
            }.value
            guard let ours = answer else {
                AppLogger.schedule.notice("the other copy's signature check timed out: copy left")
                return .unverified
            }
            guard seen, ours, isReachedThroughOurFolders(copy, account: account),
                  lstat(copy.path, &now) == 0, now.st_dev == checked.st_dev,
                  now.st_ino == checked.st_ino
            else { return .changed }
            try await recycle(copy)
        }
        return await afterRemoval() ? .removed : .removedNotRegistered
    }

    /// False when the background item could not be made again from this app.
    @MainActor
    static func registerFromRunningBundle(
        executable: URL? = Bundle.main.executableURL, defaults: UserDefaults = AppSupport.defaults
    ) async -> Bool {
        guard let running = bundle(holding: executable) else { return true }
        guard !startedFromOldName(executable: executable) else {
            // The next launch of this app by its own name moves it.
            keepRecord(nil, in: defaults)
            return false
        }
        guard !WorkspaceRootStore.isIsolatedTestRun() else { return true }
        return await Task.detached {
            // No answer within the limit counts as not made.
            LoginItemsCall.run { registerAfterRemoval(running: running) } ?? false
        }.value
    }

    /// The removed copy may hold the item's record, and nothing else moves it until the next
    /// launch, or at all for a copy outside /Applications. Called with the tick lock held.
    static func registerAfterRemoval(
        running: URL, registrar: any TickerRegistrar = SMAppServiceRegistrar(),
        defaults: UserDefaults = AppSupport.defaults
    ) -> Bool {
        // Forgotten before the call, which may never return.
        keepRecord(nil, in: defaults)
        guard registerAgain(registrar, defaults: defaults, lock: nil) else { return false }
        keepRecord(running.path, in: defaults)
        return true
    }

    /// Makes the background item again for a copy already in the Trash. What is at its path now
    /// is not looked at: a copy put there since is offered on its own.
    @MainActor
    static func moveAfterTrash(
        lock: TickLock = TickLock(url: TickLock.defaultURL),
        afterRemoval: @MainActor () async -> Bool = { await registerFromRunningBundle() }
    ) async -> Removal {
        let claim = lock.claim()
        if case .heldElsewhere = claim { return .busy }
        defer { if case .acquired(let hold) = claim { hold.release() } }
        return await afterRemoval() ? .removed : .removedNotRegistered
    }

    /// Nothing is at the path. A copy that cannot be looked at is not gone.
    static func isGone(_ copy: URL) -> Bool {
        var entry = stat()
        return lstat(copy.path, &entry) != 0 && errno == ENOENT
    }

    /// Whether this account can move `copy` to the Trash: the move writes the folder the copy is
    /// in and the bundle's own `..` entry, and a copy a package installed is root's.
    static func canTrash(_ copy: URL, account: uid_t = getuid()) -> Bool {
        // One already gone keeps its button: `remove` then only makes the background item.
        guard !isGone(copy) else { return true }
        return isReachedThroughOurFolders(copy, account: account)
            && FileManager.default.isWritableFile(atPath: copy.path)
            && FileManager.default.isWritableFile(atPath: copy.deletingLastPathComponent().path)
    }

    /// The move goes by path, so whoever can change a step of it chooses what is moved. Every
    /// step is a real folder, root's or this account's, that no one else can write. A link is
    /// refused, root's included: what it leads through is not on the path.
    static func isReachedThroughOurFolders(_ copy: URL, account: uid_t = getuid()) -> Bool {
        var step = ""
        for name in copy.pathComponents.dropFirst().dropLast() {
            step += "/" + name
            var entry = stat()
            // `..` is a folder to `lstat`, and then the path named is not the one walked.
            guard name != "..", lstat(step, &entry) == 0, entry.st_mode & S_IFMT == S_IFDIR,
                  entry.st_uid == 0 || entry.st_uid == account, !isOpenToOthers(step, entry)
            else { return false }
        }
        return true
    }

    /// Another account can add or remove entries, by the mode or by an allow entry of an ACL.
    /// In a sticky folder each entry stays its owner's. Groups 0 and 80 are administrators,
    /// as of `/Applications`.
    private static func isOpenToOthers(_ path: String, _ entry: stat) -> Bool {
        guard entry.st_mode & S_ISVTX == 0 else { return false }
        if entry.st_mode & S_IWOTH != 0 { return true }
        if entry.st_mode & S_IWGRP != 0, entry.st_gid != 0, entry.st_gid != 80 { return true }
        return allowsWritingByACL(path)
    }

    /// An ACL that cannot be read counts as one that allows.
    private static func allowsWritingByACL(_ path: String) -> Bool {
        errno = 0
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return errno != ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let writes = [ACL_ADD_FILE, ACL_ADD_SUBDIRECTORY, ACL_DELETE_CHILD]
        var next = ACL_FIRST_ENTRY
        var item: acl_entry_t?
        while acl_get_entry(acl, Int32(next.rawValue), &item) == 0, let entry = item {
            next = ACL_NEXT_ENTRY
            var tag = ACL_UNDEFINED_TAG
            var set: acl_permset_t?
            guard acl_get_tag_type(entry, &tag) == 0, acl_get_permset(entry, &set) == 0
            else { return true }
            if tag == ACL_EXTENDED_ALLOW, writes.contains(where: { acl_get_perm_np(set, $0) == 1 }) {
                return true
            }
        }
        return false
    }

    /// What LaunchServices lists for this app, and the fixed old path.
    static func candidates() -> [URL] {
        [oldApp] + NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
    }

    /// The candidates that are other copies of this app, signed as it is. A build with no Team ID
    /// (ad-hoc or `swift run`) reports nothing, and nothing that fails a check is named or offered
    /// for removal.
    static func otherCopies(
        running: URL, teamID: String?, among candidates: [URL], packaged: URL = packagedApp,
        installFolders: [URL] = installFolders, account: uid_t = getuid(),
        verify: (URL, String) -> Bool = CodeSignVerifier.verify(url:expectedTeamID:)
    ) -> [URL] {
        func isInstalled(_ app: URL) -> Bool {
            let path = app.resolvingSymlinksInPath().path
            return installFolders.contains {
                path.hasPrefix($0.resolvingSymlinksInPath().path + "/")
            }
        }
        guard let teamID, isInstalled(running) else { return [] }
        // By file, not by path: another spelling of the running app must not be offered.
        var seen: Set<String> = [identity(running), identity(packaged)]
        return candidates.filter { copy in
            // Before the signature check, which reads the whole bundle.
            !isPassing(copy) && (isInstalled(copy) || isOwned(copy, by: account))
                && seen.insert(identity(copy)).inserted
                && isOurCopy(copy, teamID: teamID, verify: verify)
        }
    }

    /// Root or `account` put it there. Any account can leave a copy in a shared folder, and
    /// that one is not this account's to hear about; into an Applications folder it takes an
    /// administrator.
    private static func isOwned(_ copy: URL, by account: uid_t) -> Bool {
        var entry = stat()
        return lstat(copy.path, &entry) == 0 && (entry.st_uid == 0 || entry.st_uid == account)
    }

    /// The volume and file number, or the resolved path when the file cannot be read.
    private static func identity(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().path
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let volume = attributes?[.systemNumber], let file = attributes?[.systemFileNumber]
        else { return path }
        return "\(volume):\(file)"
    }

    /// A mounted image and a trashed copy are listed too, and neither is installed.
    static func isPassing(_ copy: URL) -> Bool {
        copy.path.hasPrefix("/Volumes/") || copy.pathComponents.contains(".Trash")
    }

    /// A real bundle with this app's identifier and signature. Asked again at the click.
    static func isOurCopy(
        _ copy: URL, teamID: String,
        verify: (URL, String) -> Bool = CodeSignVerifier.verify(url:expectedTeamID:)
    ) -> Bool {
        let plist = copy.appendingPathComponent("Contents/Info.plist")
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: copy.path)) == nil,
              let data = try? BoundedFile.read(plist, limit: 1 << 20),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
                  as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier
        else { return false }
        return verify(copy, teamID)
    }

    /// Whether `copy` can still be the one that starts the scheduled runs: one at the old name
    /// keeps the background item's record until it is removed (`moveTickerRecord`). The app
    /// cannot read that record, so this is the rule it moves it by, and `recordPathKey` once
    /// it has. Only a status known to be off says no run starts.
    static func mayStartScheduledRuns(
        _ copy: URL, running: URL?, status: TickerStatus,
        defaults: UserDefaults = AppSupport.defaults
    ) -> Bool {
        guard status != .notRegistered, status != .requiresApproval,
              copy.lastPathComponent == oldApp.lastPathComponent
        else { return false }
        let recorded = defaults.string(forKey: recordPathKey)
        return recorded == nil || recorded != running?.path
    }

    /// Whether other copies are on the Mac, and whether one can still start the scheduled runs.
    enum OtherCopyState: Equatable {
        case present, startsRuns
    }

    /// The running app's other copies and the Team ID they were checked against, off the main
    /// actor: the signature check reads the whole bundle.
    static func findOtherCopies() async -> Found {
        await Task.detached(priority: .utility) {
            guard let running = bundle(holding: Bundle.main.executableURL),
                  let teamID = CodeSignVerifier.teamID(of: running)
            else { return ([], "") }
            return (otherCopies(running: running, teamID: teamID, among: candidates()), teamID)
        }.value
    }
}
