import Foundation

extension ReportEngine {

    /// `automatic`: the collect's trailing step, on storage `AccountNameReduceGate` calls local.
    /// `operator`: one pass a person started (the shared workspace's Doctor action).
    enum AccountNameReduceMode: Sendable { case automatic, `operator` }

    /// In the data folder's `state`: the files a pass finished with, and its last result.
    static let accountNamesCheckedFile = "account-names.checked"
    static let accountNamesResultFile = "account-names.result.json"
    /// In the data folder's `state`: the files the Lost Mode catch-up finished with, and how
    /// many it has left.
    static let lostModeCheckedFile = "lost-mode-rewrite.checked"

    /// Raise it when what the catch-up removes changes, so every file is read again.
    private static let lostModeCheckedVersion = 1

    /// The checked list's and the record's version: raise it when a reducer in the table changes,
    /// so every file is checked again and an earlier pass does not count as done. A folder outside
    /// the configured ones needs no raise: the record's `seen` names those a pass covered.
    static let accountNameReducerVersion = 2

    /// The result record: counts of the newest pass, written with `complete: false` when it
    /// starts and again when it ends.
    struct AccountNameReduceRecord: Codable, Equatable, Sendable {
        struct Skipped: Codable, Equatable, Sendable {
            var permanent = 0, unreadable = 0, writeFailed = 0, placeholder = 0, folderFailed = 0
        }
        var version = accountNameReducerVersion
        var startedAt: Date
        var completedAt: Date?
        var complete = false
        /// Files finished with: this pass's and those already on the checked list.
        var checked = 0
        var reduced = 0
        var skipped = Skipped()
        /// Files planned but not reached (the budget or a stop).
        var left = 0
        /// The folders outside the configured ones this pass covered: `default-data`,
        /// `default-archive`, `merged/<folder>#<snapshot files listed>` and `kept/<folder>`.
        var seen: [String]?
        /// Merged folders left for later; the pass is not complete while there is one.
        var waiting: Int?

        /// Nothing is left but the merged folders that wait.
        var onlyWaits: Bool {
            version >= accountNameReducerVersion && completedAt != nil && left == 0
                && retries == 0 && (waiting ?? 0) > 0
        }

        /// All the pass could do is done.
        var finished: Bool { complete || onlyWaits }

        /// Retried by the next pass: they keep it incomplete. The sum is capped.
        var retries: Int {
            [skipped.unreadable, skipped.writeFailed, skipped.placeholder, skipped.folderFailed]
                .reduce(0) {
                    let (sum, overflow) = $0.addingReportingOverflow(max(0, $1))
                    return overflow ? .max : sum
                }
        }

        /// Whether an incomplete record says what is left. It does not when the pass was
        /// killed after the record it writes as it starts, which counts the folders that could
        /// not be read and no file, nor when it is a finished pass this Mac cannot vouch for
        /// (`trustedAccountNameRecord`).
        var saysWhatIsLeft: Bool { completedAt != nil && (left > 0 || retries > 0) }
    }

    /// A file's size and whole-second modification date.
    private struct CheckedEntry: Codable, Equatable {
        var size: Int64
        var mtime: Date

        init(size: off_t, seconds: Int) {
            self.size = Int64(size)
            mtime = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
    }

    private struct CheckedList: Codable {
        var version = accountNameReducerVersion
        var files: [String: CheckedEntry] = [:]
        /// The catch-up's alone, shown by Config Doctor: files left because they are stored only
        /// in the cloud, and files left for any other reason.
        var cloud: Int?
        var other: Int?
        /// The catch-up's alone: the files `cloud` and `other` count, under the keys `files`
        /// uses; true for one stored only in the cloud.
        var left: [String: Bool]?
    }

    /// What a pass takes from the folders, and what it does with each file.
    private struct PassKind {
        var reducer: (_ kind: String) -> AccountNameReducer?
        var cacheReducer: (_ mobile: Bool) -> AccountNameReducer?
        /// Also the merged folders whose names are kept.
        var coversKept = false
        /// The data folder's device cache is read on every pass, never put on the list.
        var rereadsCache = true
    }

    private static var accountNameKind: PassKind {
        PassKind(reducer: accountNameReducer(forKind:), cacheReducer: deviceCacheReducer(mobile:))
    }

    /// Lost-mode text alone leaves the mobile snapshots and lookups; account names stay.
    private static var lostModeKind: PassKind {
        let prefilter: @Sendable (Data) -> Bool = { data in
            lostModeTextKeyBytes.contains { data.range(of: $0) != nil }
        }
        let snapshot = AccountNameReducer(
            reduce: { droppingLostModeText($0, sortedKeys: true) }, prefilter: prefilter)
        let cache = AccountNameReducer(
            reduce: { reducingDeviceDetail(
                $0, mobile: true, keepAccountNames: true, sortedKeys: true) },
            prefilter: prefilter)
        return PassKind(
            reducer: { lostModeKinds.contains($0) ? snapshot : nil },
            cacheReducer: { $0 ? cache : nil }, coversKept: true, rereadsCache: false)
    }

    private struct ReduceTarget {
        let label: String
        let folder: URL
        let root: URL
        let reducer: AccountNameReducer
        /// The device-detail cache (the device page's Refresh from server): checked again on
        /// every pass, never put on the list.
        let isCache: Bool
        /// A folder name of an older release, which nothing collects into any more.
        let isOlderName: Bool
        /// The read limit, where the file's kind does not set it (device lookups).
        let limit: Int?

        var isMerged: Bool { label.hasPrefix("merged/") }
    }

    /// A folder outside the configured ones, as `reduceTargets` adds it.
    private struct OutsideRoot {
        let label: String
        let components: [String]
        let root: URL
    }

    /// A pass's checked list and record as they grow, and where the list is saved.
    private struct PassState {
        let listURL: URL
        var checked: CheckedList
        var record: AccountNameReduceRecord

        /// The catch-up's two numbers, from the files its list says are left.
        mutating func countLeft() {
            guard let left = checked.left else { return }
            checked.cloud = left.values.filter { $0 }.count
            checked.other = left.count - (checked.cloud ?? 0)
        }
    }

    /// What a rewrite left at a name, to tell later whether it is still there.
    private struct Installed: Equatable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ file: URL) {
            var info = stat()
            guard lstat(file.path, &info) == 0 else { return nil }
            (inode, size) = (info.st_ino, info.st_size)
            (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }

        var entry: CheckedEntry { CheckedEntry(size: size, seconds: seconds) }
    }

    private struct PlannedFile {
        let target: ReduceTarget
        let listing: SnapshotRewriteWalk.Folder
        let file: URL
        let key: String
        let date: Date
    }

    /// Each kind the pass reduces, with every folder name a reader takes it from.
    static let reduceKinds: [(kind: String, folders: [String])] = [
        ("computers", CoreDashboard.computersKinds),
        (MobileFleetService.deviceKind, [MobileFleetService.deviceKind, "mobile_devices_list"]),
        (MobileFleetService.legacyInventoryKind,
         [MobileFleetService.legacyInventoryKind, "mobile_device_inventory_details"]),
        ("profile-status", ["profile-status", "profile_status"]),
        ("app-status", ["app-status", "app_status"]),
        (enrollmentInstancesKind,
         [enrollmentInstancesKind, "classic-device-enrollments", "device-enrollments"]),
    ]

    /// How often, in files, the checked list is saved while a pass runs.
    private static let checkedListSaveEvery = 50

    private static let stateCoder: (encoder: JSONEncoder, decoder: JSONDecoder) = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (encoder, decoder)
    }()

    /// R1 and R15 (2.13, W9): applies the 2.12 reducers (`accountNameReducer(forKind:)`) to
    /// every saved snapshot of the listed kinds, the workspace's own archive of them, both
    /// Device-detail cache folders and the folders `SavedCopyFolders` finds, newest first, so
    /// account names and purchasing details saved before 2.12 (or by a peer on an older build)
    /// leave this workspace. There is no copy: the values are gone (provider history and backups
    /// are not reached). Nothing is written, and
    /// nil returned, unless this run holds the tick lock (`stillHolds`), config.yaml decodes, and
    /// `jamf_cli.keep_account_names` is absent or false as typed; the automatic mode also needs
    /// `AccountNameReduceGate` to call every folder local. `shouldStop` is asked before each file;
    /// a stop leaves the rest for the next pass (the checked list says what is done). Each file
    /// keeps its modification date and goes through `SnapshotRewriteWalk` (no link followed,
    /// bounded reads, the manifest stamped first). Not a source: no failure record, no `[partial]`,
    /// no stopped-early marker; one line of counts when something was reduced or not checked.
    /// `confirmedMerged` names the merged folders a confirmation listed: with it, any other ready
    /// folder whose names are not kept is left and counted as waiting. Nil takes every one.
    @discardableResult
    static func reduceAccountNames(
        workspace: WorkspaceID, mode: AccountNameReduceMode,
        workspacesRoot: URL = ProfileService.workspacesRoot(),
        appSupport: URL = AppSupport.directory(), now: Date = Date(),
        shouldStop: () -> Bool,
        stillHolds: @escaping @Sendable () -> Bool = { TickLock.bodyHoldsLock },
        gateProbes: AccountNameReduceGate.Probes = .live,
        walkDependencies: SnapshotRewriteWalk.Dependencies = .live,
        savedThisRun: [URL] = [], confirmedMerged: Set<String>? = nil,
        dataDirOfWorkspace: (URL) -> URL? = { try? WorkspacePaths.dataDir(workspace: $0) },
        progress: (AccountNameReduceRecord) -> Void = { _ in },
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> AccountNameReduceRecord? {
        guard stillHolds() else { return nil }
        let allowed = allowedScope(
            workspace, mode: mode, workspacesRoot: workspacesRoot, gateProbes: gateProbes,
            dataDirOfWorkspace: dataDirOfWorkspace, appSupport: appSupport,
            confirmedMerged: confirmedMerged)
        guard case .success(let scope) = allowed else {
            if case .failure(.sharedFolderKeeps(let veto)) = allowed {
                warnOfVeto(
                    veto, workspace, mode: mode, workspacesRoot: workspacesRoot,
                    gateProbes: gateProbes, dataDirOfWorkspace: dataDirOfWorkspace, onLine)
            }
            return nil
        }
        let (stateDir, dataDir, targets) = (scope.stateDir, scope.dataDir, scope.targets)

        var record = AccountNameReduceRecord(startedAt: now)
        record.skipped.folderFailed = scope.folderFailed
        record.waiting = scope.merged.waiting
        // Counted before the files are listed, so one that arrives in between is not counted.
        record.seen = scope.seen()
        var checked = loadCheckedList(stateDir: stateDir, dataDir: dataDir, targets: targets)
        let plan = planReduce(
            targets: targets, savedThisRun: savedThisRun, checked: &checked, now: now,
            record: &record)
        // Only a pass with work can be killed unfinished; an empty one would leave "has not
        // finished" in Doctor over a workspace that is done.
        if !plan.isEmpty, stillHolds() {
            writeReduceState(record, to: stateDir.appendingPathComponent(accountNamesResultFile))
        }
        var deps = walkDependencies
        deps.mayWrite = stillHolds
        var state = PassState(
            listURL: stateDir.appendingPathComponent(accountNamesCheckedFile),
            checked: checked, record: record)
        let done = rewritePlanned(
            plan, state: &state, dependencies: deps, shouldStop: shouldStop, progress: progress)
        (checked, record) = (state.checked, state.record)
        record.left = plan.count - done
        record.complete = record.left == 0 && record.retries == 0 && scope.merged.waiting == 0
        record.completedAt = now
        // A tick may run once the lock is given up: nothing more is written to the workspace.
        if stillHolds() {
            writeReduceState(checked, to: stateDir.appendingPathComponent(accountNamesCheckedFile))
            writeReduceState(record, to: stateDir.appendingPathComponent(accountNamesResultFile))
        }
        reportReduce(record, merged: scope.merged, mode: mode, onLine)
        return record
    }

    /// The Lost Mode catch-up: lost-mode text leaves every mobile snapshot and saved mobile
    /// lookup of this workspace, and of the ready merged folders, that is not on its own list,
    /// whatever its date, newest first. That text is all it removes, so it also runs where names
    /// are kept and on shared storage. Nothing without `stillHolds`; `shouldStop` is asked before
    /// each file. The list holds what is done and how many files are left, so a later run
    /// continues. A file keeps its modification date; an evicted one is counted, never read.
    static func catchUpLostModeText(
        workspace: WorkspaceID, workspacesRoot: URL = ProfileService.workspacesRoot(),
        now: Date = Date(), shouldStop: () -> Bool,
        stillHolds: @escaping @Sendable () -> Bool,
        walkDependencies: SnapshotRewriteWalk.Dependencies = .live,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard stillHolds(),
              let scope = reduceScope(
                workspace, workspacesRoot, pass: lostModeKind,
                isEvicted: walkDependencies.isPlaceholder)
        else { return }
        var record = AccountNameReduceRecord(startedAt: now)
        var checked = loadCheckedList(
            stateDir: scope.stateDir, dataDir: scope.dataDir, targets: scope.targets,
            file: lostModeCheckedFile, version: lostModeCheckedVersion)
        checked.left = checked.left ?? [:]
        let plan = planReduce(
            targets: scope.targets, savedThisRun: [], checked: &checked, now: now, record: &record)
        // Files in a folder this pass left out stay counted; with none left out, they are gone.
        if scope.merged.waiting + scope.folderFailed + record.skipped.folderFailed == 0 {
            checked.left = [:]
        }
        for item in plan { checked.left?[item.key] = false }
        var deps = walkDependencies
        deps.mayWrite = stillHolds
        var state = PassState(
            listURL: scope.stateDir.appendingPathComponent(lostModeCheckedFile),
            checked: checked, record: record)
        // Saved before the first file, so a run killed part-way leaves a true number.
        if !plan.isEmpty, stillHolds() {
            state.countLeft()
            writeReduceState(state.checked, to: state.listURL)
        }
        let done = rewritePlanned(
            plan, state: &state, dependencies: deps, shouldStop: shouldStop, progress: { _ in })
        state.countLeft()
        if stillHolds(), !writeReduceState(state.checked, to: state.listURL) {
            onLine(.init(timestamp: Date(), level: .warn, text: "[warn] lost-mode check: could not "
                + "write the list of checked files; a later collect reads them again"))
        }
        reportCatchUp(state.record, unreached: plan.count - done, scope: scope, onLine)
    }

    /// One line of counts of what is removed and left; never a file or merged folder name.
    private static func reportCatchUp(
        _ record: AccountNameReduceRecord, unreached: Int, scope: ReduceScope,
        _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        let (refused, merged, skipped) = (scope.folderFailed, scope.merged, record.skipped)
        let failed = skipped.unreadable + skipped.writeFailed
        let folders = skipped.folderFailed + refused
        let notFound = merged.ready.reduce(0) { $0 + $1.notPlaced }
        let counts: [(Int, String)] = [
            (record.reduced, "removed lost-mode text from \(record.reduced) mobile device "
                + "snapshots"),
            (skipped.permanent, "\(skipped.permanent) files cannot be used (a link, a hard link, "
                + "over the size limit or not JSON) and may contain lost-mode text"),
            (skipped.placeholder, "\(skipped.placeholder) stored only in the cloud, not checked "
                + "yet"),
            (failed, "\(failed) files could not be read or rewritten"),
            (folders, "\(folders) folders could not be checked"),
            (unreached, "\(unreached) files not reached"),
            (merged.waiting, "\(merged.waiting) merged folders not checked"
                + mergeToRepair(merged.waits)),
            (notFound, "\(notFound) folders named in merged workspaces' settings not found, so "
                + "not checked")
        ]
        var parts = counts.filter { $0.0 > 0 }.map(\.1)
        guard !parts.isEmpty else { return }
        if failed + folders + unreached + skipped.placeholder + merged.waiting > 0 {
            parts.append("checked again on a later collect")
        }
        let problem = merged.waiting + skipped.permanent + record.retries + refused > 0
        onLine(.init(timestamp: Date(), level: problem ? .warn : .info,
            text: "[\(problem ? "warn" : "info")] lost-mode check: "
                + parts.joined(separator: "; ")))
    }

    /// What the catch-up's list says is left: files stored only in the cloud, and files left for
    /// another reason. Nil with no list of this version. Another Mac can write it, so each number
    /// is kept between 0 and 1,000,000.
    static func lostModeUnchecked(dataDir: URL) -> (cloud: Int, other: Int)? {
        guard let stateDir = try? WorkspacePaths.confinedFolder(["state"], under: dataDir),
              let data = BoundedFile.stateData(
                stateDir.appendingPathComponent(lostModeCheckedFile),
                limit: SnapshotManifest.maxManifestBytes, inside: dataDir),
              let list = try? stateCoder.decoder.decode(CheckedList.self, from: data),
              list.version == lostModeCheckedVersion else { return nil }
        func clamped(_ count: Int?) -> Int { min(max(count ?? 0, 0), 1_000_000) }
        return (clamped(list.cloud), clamped(list.other))
    }

    /// Rewrites the planned files until `shouldStop` or the hold is gone, saving the checked
    /// list as it goes, and returns how many were reached. Each file rewritten in a merged folder
    /// is looked at once more at the end: one replaced since counts as not written and leaves
    /// the list.
    private static func rewritePlanned(
        _ plan: [PlannedFile], state: inout PassState,
        dependencies: SnapshotRewriteWalk.Dependencies, shouldStop: () -> Bool,
        progress: (AccountNameReduceRecord) -> Void
    ) -> Int {
        var done = 0
        var rewritten: [(item: PlannedFile, installed: Installed?)] = []
        for item in plan {
            if shouldStop() || !dependencies.mayWrite() { break }
            done += 1
            let (outcome, seen) = rewriteOne(item, dependencies: dependencies)
            if outcome == .rewritten, item.target.isMerged {
                rewritten.append((item, seen?.installed))
            }
            if tally(outcome, into: &state.record) {
                state.checked.left?[item.key] = nil
                if let seen { state.checked.files[item.key] = seen.entry }
            } else {
                state.checked.left?[item.key] = outcome == .placeholder
            }
            if done % checkedListSaveEvery == 0, dependencies.mayWrite() {
                state.countLeft()
                writeReduceState(state.checked, to: state.listURL)
            }
            progress(state.record)
        }
        for (item, installed) in rewritten
        where installed == nil || Installed(item.file) != installed {
            state.checked.files[item.key] = nil
            state.checked.left?[item.key] = false
            state.record.checked -= 1
            state.record.reduced -= 1
            _ = tally(.fileChanged, into: &state.record)
        }
        return done
    }

    /// Rewrites one planned file, then looks at its name once. `seen` holds the checked list's
    /// entry, of the size and date read or written, and that look; a file there with others is
    /// `.fileChanged`. Nil for a cache file or a name with nothing at it.
    private static func rewriteOne(
        _ item: PlannedFile, dependencies: SnapshotRewriteWalk.Dependencies
    ) -> (
        outcome: SnapshotRewriteWalk.Outcome, seen: (entry: CheckedEntry, installed: Installed)?
    ) {
        var handled: CheckedEntry?
        let outcome = SnapshotRewriteWalk.rewrite(
            file: item.file, in: item.listing, root: item.target.root,
            limit: item.target.limit ?? BoundedFile.limit(for: item.file),
            prefilter: item.target.reducer.prefilter, reduce: item.target.reducer.reduce,
            keepModificationDate: true, dependencies: dependencies,
            finished: { handled = CheckedEntry(size: $0, seconds: $1.tv_sec) })
        guard let handled, !item.target.isCache, let look = Installed(item.file) else {
            return (outcome, nil)
        }
        guard look.entry == handled else { return (.fileChanged, nil) }
        return (outcome, (handled, look))
    }

    /// Why a pass refuses, the hold aside.
    enum AccountNameReduceRefusal: Error, Equatable, Sendable {
        /// No data folder the app can use (none yet, or a refused `data_dir` or `state` folder):
        /// nothing to reduce.
        case noDataFolder
        case configUnreadable
        /// `jamf_cli.keep_account_names` is true.
        case kept
        /// The keep value is not true or false, or the reader could not judge it.
        case notBoolean
        /// Another workspace whose folder settings include one of these folders keeps names, or
        /// may, or the other workspaces could not all be checked (`vetoOfAnotherWorkspace`).
        case sharedFolderKeeps(AccountNameReduceVeto)
        /// `.automatic` only: the strict gate does not call the storage local.
        case storageShared
    }

    /// Every refusal of `reduceAccountNames` but the hold: config.yaml decodes, the keep value
    /// allows it, no other workspace holds it back (`vetoOfAnotherWorkspace`), and for
    /// `.automatic` the strict gate calls the storage local.
    private static func allowedScope(
        _ workspace: WorkspaceID, mode: AccountNameReduceMode, workspacesRoot: URL,
        gateProbes: AccountNameReduceGate.Probes, dataDirOfWorkspace: (URL) -> URL?,
        appSupport: URL = AppSupport.directory(), confirmedMerged: Set<String>? = nil
    ) -> Result<ReduceScope, AccountNameReduceRefusal> {
        guard let scope = reduceScope(
            workspace, workspacesRoot, dataDirOf: dataDirOfWorkspace, appSupport: appSupport,
            confirmedMerged: confirmedMerged)
        else {
            return .failure(.noDataFolder)
        }
        guard let configText = scope.configText,
              (try? ConfigLoader.loadFromString(configText)) != nil else {
            return .failure(.configUnreadable)
        }
        switch ConfigLoader.keepAccountNamesSetting(text: configText) {
        case .absent, .notKept: break
        case .keep: return .failure(.kept)
        case .notBoolean: return .failure(.notBoolean)
        }
        if let veto = vetoOfAnotherWorkspace(
            scope, root: workspacesRoot, dataDirOf: dataDirOfWorkspace) {
            return .failure(.sharedFolderKeeps(veto))
        }
        if mode == .automatic, scope.storage(workspace, probes: gateProbes) != .local {
            return .failure(.storageShared)
        }
        return .success(scope)
    }

    /// Why a pass in `mode` would refuse now, the hold aside, or nil when it would run; asked
    /// before the operator's run takes the shared claim, so a refused pass takes none.
    static func accountNameReduceRefusal(
        workspace: WorkspaceID, mode: AccountNameReduceMode,
        workspacesRoot: URL = ProfileService.workspacesRoot(),
        dataDirOfWorkspace: (URL) -> URL? = { try? WorkspacePaths.dataDir(workspace: $0) }
    ) -> AccountNameReduceRefusal? {
        if case .failure(let refusal) = allowedScope(
            workspace, mode: mode, workspacesRoot: workspacesRoot, gateProbes: .live,
            dataDirOfWorkspace: dataDirOfWorkspace) {
            return refusal
        }
        return nil
    }

    /// The folders a pass reads and what the gate judges, worked out once for the pass and for
    /// Config Doctor's row.
    private struct ReduceScope {
        let workspaceURL: URL
        let configText: String?
        let dataDir: URL
        let stateDir: URL
        let archiveRoot: URL?
        let targets: [ReduceTarget]
        let folderFailed: Int
        let workspacesRoot: URL
        /// The workspace's default folders its settings no longer name.
        let left: (data: URL?, archive: URL?)
        let merged: SavedCopyFolders.Found

        /// The record's `seen` for this scope; without `counting`, a merged folder is named
        /// with no file count.
        func seen(counting: Bool = true) -> [String] {
            (left.data == nil ? [] : ["default-data"])
                + (left.archive == nil ? [] : ["default-archive"])
                + merged.ready.map { one in
                    if one.keepsNames { return "kept/\(one.name)" }
                    if !counting { return "merged/\(one.name)" }
                    let count = SavedCopyFolders.fileCount(of: one, root: workspacesRoot)
                    return "merged/\(one.name)#\(count)"
                }
        }

        func storage(
            _ workspace: WorkspaceID, probes: AccountNameReduceGate.Probes
        ) -> AccountNameReduceGate.Storage {
            AccountNameReduceGate.storage(
                workspace: workspace, workspaceURL: workspaceURL, configText: configText,
                folders: [dataDir, stateDir] + targets.map(\.folder)
                    + [archiveRoot].compactMap { $0 },
                probes: probes)
        }
    }

    /// Nil when the workspace has no data folder yet (nothing to reduce) or its `state` folder
    /// is refused.
    private static func reduceScope(
        _ workspace: WorkspaceID, _ root: URL,
        dataDirOf: (URL) -> URL? = { try? WorkspacePaths.dataDir(workspace: $0) },
        appSupport: URL = AppSupport.directory(), pass: PassKind? = nil,
        isEvicted: ((URL) -> Bool)? = nil, confirmedMerged: Set<String>? = nil
    ) -> ReduceScope? {
        let pass = pass ?? accountNameKind
        let workspaceURL = WorkspacePaths.workspaceURL(for: workspace, under: root)
            .resolvingSymlinksInPath().standardizedFileURL
        guard let dataDir = try? WorkspacePaths.dataDir(workspace: workspaceURL),
              (try? dataDir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              let stateDir = try? WorkspacePaths.confinedFolder(["state"], under: dataDir)
        else { return nil }
        // Which folder holds the archive is not known: counted as refused, so the pass is not done.
        var isArchiveUnknown = true
        do {
            isArchiveUnknown =
                try SnapshotRetentionService.mistypedArchive(in: workspaceURL) != nil
        } catch {
            AppLogger.collect.warning("account names: config.yaml was not read")
        }
        let archiveRoot = isArchiveUnknown
            ? nil : reduceArchiveRoot(profile: workspace.name, workspace: workspaceURL)
        let left = SavedCopyFolders.leftDefaults(
            workspace: workspaceURL, dataDir: dataDir, archiveRoot: archiveRoot)
        var merged = SavedCopyFolders.find(
            root: root, appSupport: appSupport, dataDirOf: dataDirOf, isEvicted: isEvicted)
        if let confirmedMerged {
            let found = merged.ready.count
            merged.ready.removeAll { !$0.keepsNames && !confirmedMerged.contains($0.name) }
            merged.waiting += found - merged.ready.count
        }
        let listed = reduceTargets(
            dataDir: dataDir, archiveRoot: archiveRoot, workspace: workspaceURL,
            outside: outsideRoots(left, merged, workspaceURL, root, keptToo: pass.coversKept),
            pass: pass)
        let folderFailed = (isArchiveUnknown ? 1 : 0) + listed.refused
        return ReduceScope(
            workspaceURL: workspaceURL,
            configText: try? ConfigLoader.readText(
                at: workspaceURL.appendingPathComponent("config.yaml")),
            dataDir: dataDir, stateDir: stateDir, archiveRoot: archiveRoot, targets: listed.targets,
            folderFailed: folderFailed, workspacesRoot: root, left: left, merged: merged)
    }

    /// What Config Doctor reads of a pass's folders, from one scope.
    struct AccountNameFolders {
        /// Whether the automatic pass would run on this storage (`AccountNameReduceGate`).
        let storage: AccountNameReduceGate.Storage
        /// Why the pass refuses for another workspace (`vetoOfAnotherWorkspace`), or nil.
        let heldBy: AccountNameReduceVeto?
        let merged: SavedCopyFolders.Found
        /// The `seen` ids on disk now; a merged folder's files are listed only with `counting`.
        let ids: (_ counting: Bool) -> [String]
    }

    /// Nil when the workspace has no data folder yet.
    static func accountNameFolders(
        workspace: WorkspaceID, workspacesRoot: URL = ProfileService.workspacesRoot(),
        probes: AccountNameReduceGate.Probes = .live
    ) -> AccountNameFolders? {
        reduceScope(workspace, workspacesRoot).map { scope in
            AccountNameFolders(
                storage: scope.storage(workspace, probes: probes),
                heldBy: vetoOfAnotherWorkspace(scope, root: workspacesRoot) {
                    try? WorkspacePaths.dataDir(workspace: $0)
                },
                merged: scope.merged, ids: { scope.seen(counting: $0) })
        }
    }

    /// Whether `ids` (`AccountNameFolders.ids`) name a folder the record's `seen` has no entry
    /// for. Without counts a folder is compared by name; a kept one is never new, since a pass
    /// changes nothing in it.
    static func hasNewFolder(_ ids: [String], seen: [String]) -> Bool {
        let names = Set(seen.map { id in
            guard id.hasPrefix("merged/"), let count = id.lastIndex(of: "#") else { return id }
            return String(id[..<count])
        })
        return ids.contains { id in
            !id.hasPrefix("kept/") && !seen.contains(id) && !names.contains(id)
        }
    }

    /// Which other workspace vetoes the pass, and why.
    struct AccountNameReduceVeto: Equatable, Sendable {
        enum Why: Equatable, Sendable {
            /// Its `keep_account_names` is true: a choice, which Config Doctor's row names.
            case keeps
            /// Its `keep_account_names` is no boolean, or a line of its config.yaml was skipped.
            case notBoolean
            /// Its config.yaml cannot be read (a link included) or does not load.
            case unreadable
            /// Its config.yaml reads and gives no data folder the app can use.
            case noDataFolder
            /// The workspaces folder cannot be listed, so no workspace is named.
            case rootUnlistable
            /// It may keep names and its `retention.archive_dir` does not read, so where it
            /// archives is not known.
            case mistypedArchive
        }

        let workspace: String?
        let why: Why
    }

    /// The `[warn]` line for a veto nobody chose, in fixed English: the workspace to repair by
    /// its profile name (the folder name when that encodes none), never a path, and nothing of
    /// the error. Nil for a peer that keeps names on purpose.
    static func vetoLine(_ veto: AccountNameReduceVeto, next: String) -> String? {
        let head = "[warn] account names: not removed from saved snapshots, because "
        let name = veto.workspace.map { "workspace '\(ConfigSchema.displayText($0))'" } ?? ""
        switch veto.why {
        case .keeps: return nil
        case .rootUnlistable:
            return head + "the workspaces folder could not be listed to check the other "
                + "workspaces; tried again on \(next)"
        case .unreadable:
            return head + "\(name) may keep snapshots in this workspace's folders and its "
                + "config.yaml cannot be read or does not load; repair it, keeping any "
                + "keep_account_names: true, and \(next) tries again"
        case .noDataFolder:
            return head + "\(name) may keep snapshots in this workspace's folders and the app "
                + "cannot use its data folder; check that folder and jamf_cli.data_dir in its "
                + "config.yaml, and \(next) tries again"
        case .notBoolean:
            return head + "\(name) shares a snapshot folder with this workspace and the app "
                + "cannot tell from its config.yaml whether keep_account_names is true or false; "
                + "repair it, and \(next) tries again"
        case .mistypedArchive:
            return head + "\(name) may keep account names and its retention.archive_dir is not "
                + "read as typed, so its archive folder is not known; repair it, and \(next) "
                + "tries again"
        }
    }

    /// Nothing is said on storage the strict gate does not call local: the automatic pass
    /// refuses there whatever the other workspace does, so repairing it would change nothing.
    private static func warnOfVeto(
        _ veto: AccountNameReduceVeto, _ workspace: WorkspaceID, mode: AccountNameReduceMode,
        workspacesRoot: URL, gateProbes: AccountNameReduceGate.Probes,
        dataDirOfWorkspace: (URL) -> URL?, _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard let scope = reduceScope(workspace, workspacesRoot, dataDirOf: dataDirOfWorkspace),
              mode != .automatic || scope.storage(workspace, probes: gateProbes) == .local,
              let line = vetoLine(veto, next: mode == .automatic
                  ? "the next collect" : "the next Remove account names in Config Doctor")
        else { return }
        onLine(.init(timestamp: Date(), level: .warn, text: line))
    }

    /// Another workspace under `root` whose folder settings (`SavedCopyFolders.snapshotFolders`)
    /// include this one's data or archive folder, configured or default, and whose
    /// `keep_account_names` does not read as absent or false: the pass would remove names that
    /// workspace keeps. One whose config.yaml cannot be read (a dangling link included), or that
    /// gives no data folder, counts wherever its folders seem to be. So does one that may keep
    /// names and whose config.yaml does not load or whose archive folder is not known, and a
    /// root that cannot be listed. The first such workspace.
    private static func vetoOfAnotherWorkspace(
        _ scope: ReduceScope, root: URL, dataDirOf: (URL) -> URL?
    ) -> AccountNameReduceVeto? {
        func resolved(_ url: URL) -> String {
            url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let archives = [scope.archiveRoot, scope.left.archive].compactMap {
            $0?.appendingPathComponent("jamf-cli-data", isDirectory: true)
        }
        let mine = ([scope.dataDir] + [scope.left.data].compactMap { $0 } + archives).map(resolved)
        guard let entries = FileManager.snapshotFolderEntries(
            in: root.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)
        else { return .init(workspace: nil, why: .rootUnlistable) }
        for entry in entries {
            let folder = URL(fileURLWithPath: resolved(entry), isDirectory: true)
            let config = folder.appendingPathComponent("config.yaml")
            guard folder.path != scope.workspaceURL.path,
                  ConfigLoader.isPresent(config) else { continue }
            let name = ProfileName.name(fromPathComponent: entry.lastPathComponent)
                ?? entry.lastPathComponent
            // Read first: for a folder name no profile can have, the data folder lookup throws on
            // an unreadable file. And whatever it says, a held setting reads as its default.
            guard let text = try? ConfigLoader.readText(at: config) else {
                return .init(workspace: name, why: .unreadable)
            }
            // A peer config that is there but gives no data folder cannot be told apart from one
            // that shares it, so it keeps names.
            guard let theirs = dataDirOf(folder) else {
                return .init(workspace: name, why: .noDataFolder)
            }
            let why: AccountNameReduceVeto.Why
            switch ConfigLoader.keepAccountNamesSetting(text: text) {
            case .absent, .notKept: continue
            case .keep: why = .keeps
            case .notBoolean: why = .notBoolean
            }
            // A file that does not load gives no folders, and no mistyped one to name.
            do { _ = try ConfigLoader.loadFromString(text) } catch {
                AppLogger.collect.warning("account names: a peer's config.yaml does not load")
                return .init(workspace: name, why: .unreadable)
            }
            guard let folders = SavedCopyFolders.snapshotFolders(of: folder, dataDir: theirs) else {
                return .init(workspace: name, why: .mistypedArchive)
            }
            if folders.contains(where: { mine.contains(resolved($0)) }) {
                return .init(workspace: name, why: why)
            }
        }
        return nil
    }

    /// The retention archive root when it resolves inside the workspace (as the lost-mode pass
    /// takes it, without its warning); nil otherwise, since a folder outside is not ours.
    private static func reduceArchiveRoot(profile: String, workspace: URL) -> URL? {
        let config = SharedConfigPin.effectiveRetention(
            SnapshotRetentionService.loadRetentionConfig(workspace: workspace),
            check: SharedConfigPin.check(profile: profile, persist: false))
        let resolved = SnapshotRetentionService.resolvedArchiveRoot(
            config: config, workspace: workspace).resolvingSymlinksInPath().standardizedFileURL
        let inside = resolved.path == workspace.path
            || resolved.path.hasPrefix(workspace.path + "/")
        return inside ? resolved : nil
    }

    /// The folders outside the configured ones that the pass reduces, each with its label.
    private static func outsideRoots(
        _ left: (data: URL?, archive: URL?), _ merged: SavedCopyFolders.Found,
        _ workspace: URL, _ workspacesRoot: URL, keptToo: Bool
    ) -> [OutsideRoot] {
        var roots: [OutsideRoot] = []
        if left.data != nil {
            roots.append(OutsideRoot(
                label: "default-data", components: ["jamf-cli-data"], root: workspace))
        }
        if left.archive != nil {
            roots.append(OutsideRoot(
                label: "default-archive", components: ["_archive", "jamf-cli-data"],
                root: workspace))
        }
        for one in merged.ready where keptToo || !one.keepsNames {
            // A linked workspace's folder is left to its own account-name pass.
            roots += one.snapshotRoots.filter { keptToo || !one.isLive($0) }.map {
                OutsideRoot(
                    label: "merged/" + $0.dropFirst().joined(separator: "/"), components: $0,
                    root: workspacesRoot)
            }
        }
        return roots
    }

    /// Every folder the pass reads, confined below its root; a refused one is counted.
    private static func reduceTargets(
        dataDir: URL, archiveRoot: URL?, workspace: URL, outside: [OutsideRoot], pass: PassKind
    ) -> (targets: [ReduceTarget], refused: Int) {
        var refused = 0
        var targets: [ReduceTarget] = []
        var seen: Set<String> = []
        func add(_ label: String, _ components: [String], _ root: URL,
                 _ reducer: AccountNameReducer?, cache: Bool = false, older: Bool = false,
                 limit: Int? = nil) {
            guard let reducer else { return }
            guard let folder = try? WorkspacePaths.confinedFolder(components, under: root) else {
                refused += 1
                return
            }
            // The fixed pre-2.10 cache folder is the current one under the default data folder.
            guard seen.insert(folder.resolvingSymlinksInPath().standardizedFileURL.path)
                .inserted else { return }
            targets.append(ReduceTarget(
                label: label, folder: folder, root: root, reducer: reducer, isCache: cache,
                isOlderName: older, limit: limit))
        }
        for (kind, folders) in reduceKinds {
            let reducer = pass.reducer(kind)
            for folder in folders {
                add(folder, [folder], dataDir, reducer, older: folder != kind)
                if let archiveRoot {
                    add("archive/\(folder)", ["jamf-cli-data", folder], archiveRoot, reducer,
                        older: folder != kind)
                }
            }
        }
        for (index, cache) in deviceCacheFolders.enumerated() {
            let reducer = pass.cacheReducer(index == 1)
            let limit = BoundedFile.deviceDetailLimit
            add(cache, [cache], dataDir, reducer, cache: pass.rereadsCache, limit: limit)
            add("legacy/\(cache)", ["jamf-cli-data", cache], workspace, reducer,
                cache: pass.rereadsCache, limit: limit)
        }
        for other in outside {
            for (kind, folders) in reduceKinds {
                let reducer = pass.reducer(kind)
                for folder in folders {
                    add("\(other.label)/\(folder)", other.components + [folder], other.root,
                        reducer, older: folder != kind)
                }
            }
            // Saved lookups outside the data folder change no more, so they are listed.
            for (index, cache) in deviceCacheFolders.enumerated() {
                add("\(other.label)/\(cache)", other.components + [cache], other.root,
                    pass.cacheReducer(index == 1), limit: BoundedFile.deviceDetailLimit)
            }
        }
        return (targets, refused)
    }

    /// The listed files not on the checked list with their size and date, newest first (the
    /// filename stamp, else the modification date).
    private static func planReduce(
        targets: [ReduceTarget], savedThisRun: [URL], checked: inout CheckedList, now: Date,
        record: inout AccountNameReduceRecord
    ) -> [PlannedFile] {
        // Saved this run through the collect's own reducers: already reduced, not read again.
        let fresh = Set(savedThisRun.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        var plan: [PlannedFile] = []
        // The labels whose files are all accounted for here.
        var listedLabels: Set<String> = []
        for target in targets {
            // Readers pass a plain file here over: it hides no snapshot, so the pass can finish.
            if target.isOlderName, FileManager.isRegularFile(target.folder) {
                record.skipped.permanent += 1
                listedLabels.insert(target.label)
                continue
            }
            // An interrupted swap leaves the original at a hidden staging name.
            AtomicInstall.removeStaleStaging(in: target.folder, now: now, scope: .workspace)
            let listing: SnapshotRewriteWalk.Folder
            // A copy a failed swap-back set aside is reduced like the file it was.
            switch SnapshotRewriteWalk.list(
                dir: target.folder, limit: .max, including: SavedCopyFolders.isSnapshotCopy) {
            case .files(let listed): listing = listed
            case .missing:
                listedLabels.insert(target.label)
                continue
            case .folderFailed, .tooManyEntries:
                record.skipped.folderFailed += 1
                continue
            }
            listedLabels.insert(target.label)
            for file in listing.files {
                let key = "\(target.label)/\(file.lastPathComponent)"
                let entry = checkedEntry(file)
                if let entry, checked.files[key] == entry {
                    record.checked += 1
                    continue
                }
                if !target.isCache, let entry, fresh.contains(
                    file.resolvingSymlinksInPath().standardizedFileURL.path) {
                    checked.files[key] = entry
                    record.checked += 1
                    continue
                }
                plan.append(PlannedFile(
                    target: target, listing: listing, file: file, key: key,
                    date: CloudStorage.snapshotTimestamp(of: file) ?? entry?.mtime ?? .distantPast))
            }
        }
        checked.left = dropping(listedLabels, from: checked.left)
        return plan.sorted { $0.date > $1.date }
    }

    /// `left` without the entries of `labels`. A key's label runs up to its last "/", since
    /// one label can start another.
    private static func dropping(
        _ labels: Set<String>, from left: [String: Bool]?
    ) -> [String: Bool]? {
        left?.filter { entry in
            guard let slash = entry.key.lastIndex(of: "/") else { return false }
            return !labels.contains(String(entry.key[..<slash]))
        }
    }

    /// Counts `outcome`; true when the file is finished with and goes on the checked list (a
    /// file the pass cannot use is counted but never listed).
    private static func tally(
        _ outcome: SnapshotRewriteWalk.Outcome, into record: inout AccountNameReduceRecord
    ) -> Bool {
        switch outcome {
        case .unchanged: record.checked += 1; return true
        case .rewritten: record.checked += 1; record.reduced += 1; return true
        case .skippedPermanent:
            // Off the list so every pass reports it: a link or hard link is refused by lstat,
            // an oversize file by size, and a non-JSON file is one bounded read.
            record.checked += 1
            record.skipped.permanent += 1
        case .unreadable: record.skipped.unreadable += 1
        case .writeFailed, .fileChanged: record.skipped.writeFailed += 1
        case .placeholder: record.skipped.placeholder += 1
        case .folderFailed: record.skipped.folderFailed += 1
        }
        return false
    }

    /// Size and whole-second modification date, the link itself never followed.
    private static func checkedEntry(_ file: URL) -> CheckedEntry? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        return CheckedEntry(size: info.st_size, seconds: info.st_mtimespec.tv_sec)
    }

    /// The checked list, bounded; one that cannot be read or is of another version is empty
    /// (every file is checked again). Entries for files gone, or folders the pass no longer
    /// reads, are dropped.
    private static func loadCheckedList(
        stateDir: URL, dataDir: URL, targets: [ReduceTarget],
        file: String = accountNamesCheckedFile, version: Int = accountNameReducerVersion
    ) -> CheckedList {
        // The manifest's cap: the list grows with the same folders (about 140,000 entries).
        guard let data = BoundedFile.stateData(
            stateDir.appendingPathComponent(file),
            limit: SnapshotManifest.maxManifestBytes, inside: dataDir),
              let list = try? stateCoder.decoder.decode(CheckedList.self, from: data),
              list.version == version else { return CheckedList(version: version) }
        let folders = Dictionary(
            targets.filter { !$0.isCache }.map { ($0.label, $0.folder) },
            uniquingKeysWith: { first, _ in first })
        var kept = CheckedList(version: version)
        // Whole: the folders of a waiting merged folder are not among `targets`.
        kept.left = list.left
        for (key, entry) in list.files {
            guard let slash = key.lastIndex(of: "/"),
                  let folder = folders[String(key[..<slash])] else { continue }
            let name = String(key[key.index(after: slash)...])
            guard !name.contains("/"), checkedEntry(folder.appendingPathComponent(name)) != nil
            else { continue }
            kept.files[key] = entry
        }
        return kept
    }

    @discardableResult
    private static func writeReduceState<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try AtomicInstall.write(stateCoder.encoder.encode(value), to: url, mode: 0o600)
            return true
        } catch {
            AppLogger.collect.warning(
                "snapshot pass: state not written: \(error.englishDescription, privacy: .private)")
            return false
        }
    }

    /// The newest result record, bounded; a date in the future reads as `now`, and a pass of an
    /// earlier version as not complete.
    static func accountNameReduceRecord(
        dataDir: URL, now: Date = Date()
    ) -> AccountNameReduceRecord? {
        guard let stateDir = try? WorkspacePaths.confinedFolder(["state"], under: dataDir),
              let data = BoundedFile.stateData(
                stateDir.appendingPathComponent(accountNamesResultFile), inside: dataDir),
              var record = try? stateCoder.decoder.decode(
                AccountNameReduceRecord.self, from: data) else { return nil }
        record.complete = record.complete && record.version >= accountNameReducerVersion
        record.startedAt = min(record.startedAt, now)
        record.completedAt = record.completedAt.map { min($0, now) }
        return record
    }

    private static func reportReduce(
        _ record: AccountNameReduceRecord, merged: SavedCopyFolders.Found,
        mode: AccountNameReduceMode, _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        // The operator's run continues only when someone starts it again.
        let next = mode == .automatic
            ? "the next collect" : "the next Remove account names in Config Doctor"
        var parts: [String] = []
        if record.reduced > 0 {
            parts.append("removed account names and purchasing details from \(record.reduced) "
                + "saved snapshots (earlier values are not in Jamf; copies in a sync provider's "
                + "history or a backup are not reached)")
        }
        if record.skipped.permanent > 0 {
            parts.append("\(record.skipped.permanent) files cannot be used (a link, a hard link, "
                + "over the size limit or not JSON) and may still hold names")
        }
        if record.retries > 0 {
            parts.append("\(record.retries) files or folders could not be checked; tried again "
                + "on \(next)")
        }
        if record.left > 0 {
            parts.append("\(record.left) files left for \(next)")
        }
        var waits = false
        if let waiting = record.waiting, waiting > 0 {
            waits = true
            parts.append("\(waiting) merged folders not checked\(mergeToRepair(merged.waits)); "
                + "tried again on \(next)")
        }
        let notFound = merged.ready.filter { !$0.keepsNames }.reduce(0) { $0 + $1.notPlaced }
        if notFound > 0 {
            parts.append("\(notFound) folders named in merged workspaces' settings not found, "
                + "so not checked")
        }
        guard !parts.isEmpty else { return }
        let problem = waits || record.skipped.permanent + record.retries > 0
        onLine(.init(timestamp: Date(), level: problem ? .warn : .info,
            text: "[\(problem ? "warn" : "info")] account names: "
                + parts.joined(separator: "; ")))
    }

    /// Names the workspaces whose merge to repair; never a merged folder, whose name holds the
    /// merged workspace's.
    private static func mergeToRepair(_ waits: [SavedCopyFolders.Wait]) -> String {
        let names = waits.compactMap { wait -> String? in
            switch wait {
            case .merge(let workspace, _), .record(let workspace):
                return "'\(ConfigSchema.displayText(workspace))'"
            case .peer, .folder: return nil
            }
        }
        guard !names.isEmpty else { return "" }
        return ", waiting on a merge into workspace " + Set(names).sorted().joined(separator: ", ")
    }
}
