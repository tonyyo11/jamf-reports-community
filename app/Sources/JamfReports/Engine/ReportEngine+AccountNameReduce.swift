import Foundation

extension ReportEngine {

    /// `automatic`: the collect's trailing step, on storage `AccountNameReduceGate` calls local.
    /// `operator`: one pass a person started (the shared workspace's Doctor action).
    enum AccountNameReduceMode: Sendable { case automatic, `operator` }

    /// In the data folder's `state`: the files a pass finished with, and its last result.
    static let accountNamesCheckedFile = "account-names.checked"
    static let accountNamesResultFile = "account-names.result.json"

    /// The checked list's and the record's version: raise it when a reducer in the table or a
    /// folder the pass reads changes, so every file is checked again and an earlier pass does not
    /// count as done.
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

    private struct CheckedEntry: Codable, Equatable {
        var size: Int64
        var mtime: Date
    }

    private struct CheckedList: Codable {
        var version = accountNameReducerVersion
        var files: [String: CheckedEntry] = [:]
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
    /// every saved snapshot of the listed kinds, the workspace's own archive of them and both
    /// Device-detail cache folders, newest first, so account names and purchasing details saved
    /// before 2.12 (or by a peer on an older build) leave this workspace. There is no copy: the
    /// values are gone (provider history and backups are not reached). Nothing is written, and
    /// nil returned, unless this run holds the tick lock (`stillHolds`), config.yaml decodes, and
    /// `jamf_cli.keep_account_names` is absent or false as typed; the automatic mode also needs
    /// `AccountNameReduceGate` to call every folder local. `shouldStop` is asked before each file;
    /// a stop leaves the rest for the next pass (the checked list says what is done). Each file
    /// keeps its modification date and goes through `SnapshotRewriteWalk` (no link followed,
    /// bounded reads, the manifest stamped first). Not a source: no failure record, no `[partial]`,
    /// no stopped-early marker; one line of counts when something was reduced or not checked.
    @discardableResult
    static func reduceAccountNames(
        workspace: WorkspaceID, mode: AccountNameReduceMode,
        workspacesRoot: URL = ProfileService.workspacesRoot(), now: Date = Date(),
        shouldStop: () -> Bool,
        stillHolds: @escaping @Sendable () -> Bool = { TickLock.bodyHoldsLock },
        gateProbes: AccountNameReduceGate.Probes = .live,
        walkDependencies: SnapshotRewriteWalk.Dependencies = .live,
        savedThisRun: [URL] = [],
        dataDirOfWorkspace: (URL) -> URL? = { try? WorkspacePaths.dataDir(workspace: $0) },
        progress: (AccountNameReduceRecord) -> Void = { _ in },
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> AccountNameReduceRecord? {
        guard stillHolds() else { return nil }
        let allowed = allowedScope(
            workspace, mode: mode, workspacesRoot: workspacesRoot, gateProbes: gateProbes,
            dataDirOfWorkspace: dataDirOfWorkspace)
        guard case .success(let scope) = allowed else {
            if case .failure(.sharedFolderKeeps) = allowed {
                warnOfVeto(
                    workspace, mode: mode, workspacesRoot: workspacesRoot,
                    gateProbes: gateProbes, dataDirOfWorkspace: dataDirOfWorkspace, onLine)
            }
            return nil
        }
        let (stateDir, dataDir, targets) = (scope.stateDir, scope.dataDir, scope.targets)

        var record = AccountNameReduceRecord(startedAt: now)
        record.skipped.folderFailed = scope.folderFailed
        var checked = loadCheckedList(stateDir: stateDir, dataDir: dataDir, targets: targets)
        let plan = planReduce(
            targets: targets, savedThisRun: savedThisRun, checked: &checked, now: now,
            record: &record)
        // Only a pass with work can be killed unfinished; an empty one would leave "has not
        // finished" in Doctor over a workspace that is done.
        if !plan.isEmpty {
            writeReduceState(record, to: stateDir.appendingPathComponent(accountNamesResultFile))
        }
        var deps = walkDependencies
        deps.mayWrite = stillHolds
        var done = 0
        for item in plan {
            if shouldStop() || !stillHolds() { break }
            done += 1
            let outcome = SnapshotRewriteWalk.rewrite(
                file: item.file, in: item.listing, root: item.target.root,
                limit: item.target.isCache
                    ? BoundedFile.deviceDetailLimit : BoundedFile.limit(for: item.file),
                prefilter: item.target.reducer.prefilter, reduce: item.target.reducer.reduce,
                keepModificationDate: true, dependencies: deps)
            if tally(outcome, into: &record), !item.target.isCache,
               let entry = checkedEntry(item.file) {
                checked.files[item.key] = entry
            }
            if done % checkedListSaveEvery == 0, stillHolds() {
                writeReduceState(checked, to: stateDir.appendingPathComponent(
                    accountNamesCheckedFile))
            }
            progress(record)
        }
        record.left = plan.count - done
        record.complete = record.left == 0 && record.retries == 0
        record.completedAt = now
        // A tick may run once the lock is given up: nothing more is written to the workspace.
        if stillHolds() {
            writeReduceState(checked, to: stateDir.appendingPathComponent(accountNamesCheckedFile))
            writeReduceState(record, to: stateDir.appendingPathComponent(accountNamesResultFile))
        }
        reportReduce(record, mode: mode, onLine)
        return record
    }

    /// Why a pass refuses, the hold aside.
    enum AccountNameReduceRefusal: Error, Equatable, Sendable {
        /// No data folder yet, or its `state` folder is refused: nothing to reduce.
        case noDataFolder
        case configUnreadable
        /// `jamf_cli.keep_account_names` is true.
        case kept
        /// The keep value is not true or false, or the reader could not judge it.
        case notBoolean
        /// Another workspace using the same data folder keeps names.
        case sharedFolderKeeps
        /// `.automatic` only: the strict gate does not call the storage local.
        case storageShared
    }

    /// Every refusal of `reduceAccountNames` but the hold: config.yaml decodes, the keep value
    /// allows it, no other workspace on the same data folder keeps names, and for `.automatic`
    /// the strict gate calls the storage local.
    private static func allowedScope(
        _ workspace: WorkspaceID, mode: AccountNameReduceMode, workspacesRoot: URL,
        gateProbes: AccountNameReduceGate.Probes, dataDirOfWorkspace: (URL) -> URL?
    ) -> Result<ReduceScope, AccountNameReduceRefusal> {
        guard let scope = reduceScope(workspace, workspacesRoot) else {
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
        guard vetoOfAnotherWorkspace(
            scope, root: workspacesRoot, dataDirOf: dataDirOfWorkspace) == nil else {
            return .failure(.sharedFolderKeeps)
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
    private static func reduceScope(_ workspace: WorkspaceID, _ root: URL) -> ReduceScope? {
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
        var folderFailed = isArchiveUnknown ? 1 : 0
        let targets = reduceTargets(
            dataDir: dataDir, archiveRoot: archiveRoot, workspace: workspaceURL,
            refused: { folderFailed += 1 })
        return ReduceScope(
            workspaceURL: workspaceURL,
            configText: try? ConfigLoader.readText(
                at: workspaceURL.appendingPathComponent("config.yaml")),
            dataDir: dataDir, stateDir: stateDir, archiveRoot: archiveRoot, targets: targets,
            folderFailed: folderFailed)
    }

    /// Whether the automatic pass would run on this storage (`AccountNameReduceGate`), for
    /// Config Doctor; nil when the workspace has no data folder yet.
    static func accountNameReduceStorage(
        workspace: WorkspaceID, workspacesRoot: URL = ProfileService.workspacesRoot(),
        probes: AccountNameReduceGate.Probes = .live
    ) -> AccountNameReduceGate.Storage? {
        reduceScope(workspace, workspacesRoot)?.storage(workspace, probes: probes)
    }

    /// Whether the pass refuses because another workspace using this data folder keeps names,
    /// for Config Doctor.
    static func accountNameSharedFolderKeeps(
        workspace: WorkspaceID, workspacesRoot: URL = ProfileService.workspacesRoot()
    ) -> Bool {
        reduceScope(workspace, workspacesRoot).map {
            vetoOfAnotherWorkspace($0, root: workspacesRoot) {
                try? WorkspacePaths.dataDir(workspace: $0)
            } != nil
        } ?? false
    }

    /// Which other workspace vetoes the pass, and why.
    struct AccountNameReduceVeto: Equatable, Sendable {
        enum Why: Equatable, Sendable {
            /// Its `keep_account_names` is true: a choice, which Config Doctor's row names.
            case keeps
            /// Its `keep_account_names` is no boolean.
            case notBoolean
            /// Its config.yaml cannot be read (a link included).
            case unreadable
            /// Its config.yaml cannot be read, or names no data folder the app can use: the
            /// data folder lookup reads the same file, so the two are not told apart.
            case noDataFolder
            /// The workspaces folder cannot be listed, so no workspace is named.
            case rootUnlistable
        }

        let workspace: String?
        let why: Why
    }

    /// The `[warn]` line for a veto nobody chose, in fixed English: the workspace to repair by
    /// its folder name, never a path, and nothing of the error. Nil for a peer that keeps names
    /// on purpose.
    static func vetoLine(_ veto: AccountNameReduceVeto, next: String) -> String? {
        let head = "[warn] account names: not removed from saved snapshots, because "
        let name = veto.workspace.map { "workspace '\(ConfigSchema.displayText($0))'" } ?? ""
        switch veto.why {
        case .keeps: return nil
        case .rootUnlistable:
            return head + "the workspaces folder could not be listed to check the other "
                + "workspaces; tried again on \(next)"
        case .unreadable, .noDataFolder:
            return head + "\(name) may use the same data folder and its config.yaml cannot be "
                + "read or names no data folder the app can use; repair it, and \(next) tries "
                + "again"
        case .notBoolean:
            return head + "\(name) uses the same data folder and its keep_account_names is "
                + "neither true nor false; repair it, and \(next) tries again"
        }
    }

    /// Nothing is said on storage the strict gate does not call local: the automatic pass
    /// refuses there whatever the other workspace does, so repairing it would change nothing.
    private static func warnOfVeto(
        _ workspace: WorkspaceID, mode: AccountNameReduceMode, workspacesRoot: URL,
        gateProbes: AccountNameReduceGate.Probes, dataDirOfWorkspace: (URL) -> URL?,
        _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard let scope = reduceScope(workspace, workspacesRoot),
              mode != .automatic || scope.storage(workspace, probes: gateProbes) == .local,
              let veto = vetoOfAnotherWorkspace(
                scope, root: workspacesRoot, dataDirOf: dataDirOfWorkspace),
              let line = vetoLine(veto, next: mode == .automatic
                  ? "the next collect" : "the next Remove account names in Config Doctor")
        else { return }
        onLine(.init(timestamp: Date(), level: .warn, text: line))
    }

    /// Another workspace under `root` whose data folder resolves to this one and whose
    /// `keep_account_names` does not read as absent or false (or whose config.yaml cannot be
    /// read, a dangling link included, or that gives no data folder): the pass would remove names
    /// that workspace keeps. A root that cannot be listed counts too. The first such workspace.
    private static func vetoOfAnotherWorkspace(
        _ scope: ReduceScope, root: URL, dataDirOf: (URL) -> URL?
    ) -> AccountNameReduceVeto? {
        func resolved(_ url: URL) -> String {
            url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let mine = resolved(scope.dataDir)
        guard let entries = FileManager.snapshotFolderEntries(
            in: root.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)
        else { return .init(workspace: nil, why: .rootUnlistable) }
        for entry in entries {
            let folder = URL(fileURLWithPath: resolved(entry), isDirectory: true)
            let config = folder.appendingPathComponent("config.yaml")
            guard folder.path != scope.workspaceURL.path,
                  ConfigLoader.isPresent(config) else { continue }
            // A peer config that is there but gives no data folder cannot be told apart from one
            // that shares it, so it keeps names.
            let name = entry.lastPathComponent
            guard let theirs = dataDirOf(folder) else {
                return .init(workspace: name, why: .noDataFolder)
            }
            guard resolved(theirs) == mine else { continue }
            guard let text = try? ConfigLoader.readText(at: config) else {
                return .init(workspace: name, why: .unreadable)
            }
            switch ConfigLoader.keepAccountNamesSetting(text: text) {
            case .absent, .notKept: continue
            case .keep: return .init(workspace: name, why: .keeps)
            case .notBoolean: return .init(workspace: name, why: .notBoolean)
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

    /// Every folder the pass reads, confined below its root; a refused one is counted.
    private static func reduceTargets(
        dataDir: URL, archiveRoot: URL?, workspace: URL, refused: () -> Void
    ) -> [ReduceTarget] {
        var targets: [ReduceTarget] = []
        var seen: Set<String> = []
        func add(_ label: String, _ components: [String], _ root: URL,
                 _ reducer: AccountNameReducer?, cache: Bool = false, older: Bool = false) {
            guard let reducer else { return }
            guard let folder = try? WorkspacePaths.confinedFolder(components, under: root) else {
                refused()
                return
            }
            // The fixed pre-2.10 cache folder is the current one under the default data folder.
            guard seen.insert(folder.resolvingSymlinksInPath().standardizedFileURL.path)
                .inserted else { return }
            targets.append(ReduceTarget(
                label: label, folder: folder, root: root, reducer: reducer, isCache: cache,
                isOlderName: older))
        }
        for (kind, folders) in reduceKinds {
            let reducer = accountNameReducer(forKind: kind)
            for folder in folders {
                add(folder, [folder], dataDir, reducer, older: folder != kind)
                if let archiveRoot {
                    add("archive/\(folder)", ["jamf-cli-data", folder], archiveRoot, reducer,
                        older: folder != kind)
                }
            }
        }
        for (index, cache) in deviceCacheFolders.enumerated() {
            let reducer = deviceCacheReducer(mobile: index == 1)
            add(cache, [cache], dataDir, reducer, cache: true)
            add("legacy/\(cache)", ["jamf-cli-data", cache], workspace, reducer, cache: true)
        }
        return targets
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
        for target in targets {
            // Readers pass a plain file here over: it hides no snapshot, so the pass can finish.
            if target.isOlderName, FileManager.isRegularFile(target.folder) {
                record.skipped.permanent += 1
                continue
            }
            // An interrupted swap leaves the original at a hidden staging name.
            AtomicInstall.removeStaleStaging(in: target.folder, now: now, scope: .workspace)
            let listing: SnapshotRewriteWalk.Folder
            switch SnapshotRewriteWalk.list(dir: target.folder, limit: .max, including: {
                // A copy a failed swap-back set aside is reduced like the file it was.
                SnapshotRewriteWalk.isSnapshotFile(URL(fileURLWithPath:
                    unrecoveredName($0.lastPathComponent)))
            }) {
            case .files(let listed): listing = listed
            case .missing: continue
            case .folderFailed, .tooManyEntries:
                record.skipped.folderFailed += 1
                continue
            }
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
        return plan.sorted { $0.date > $1.date }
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
        return CheckedEntry(
            size: Int64(info.st_size),
            mtime: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
    }

    /// The checked list, bounded; one that cannot be read or is of another version is empty
    /// (every file is checked again). Entries for files gone, or folders the pass no longer
    /// reads, are dropped.
    private static func loadCheckedList(
        stateDir: URL, dataDir: URL, targets: [ReduceTarget]
    ) -> CheckedList {
        // The manifest's cap: the list grows with the same folders (about 140,000 entries).
        guard let data = BoundedFile.stateData(
            stateDir.appendingPathComponent(accountNamesCheckedFile),
            limit: SnapshotManifest.maxManifestBytes, inside: dataDir),
              let list = try? stateCoder.decoder.decode(CheckedList.self, from: data),
              list.version == accountNameReducerVersion else { return CheckedList() }
        let folders = Dictionary(
            targets.filter { !$0.isCache }.map { ($0.label, $0.folder) },
            uniquingKeysWith: { first, _ in first })
        var kept = CheckedList()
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

    private static func writeReduceState<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try AtomicInstall.write(stateCoder.encoder.encode(value), to: url, mode: 0o600)
        } catch {
            AppLogger.collect.warning(
                "account names: state not written: \(error.englishDescription, privacy: .private)")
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
        _ record: AccountNameReduceRecord, mode: AccountNameReduceMode,
        _ onLine: @Sendable (CLIBridge.LogLine) -> Void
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
        guard !parts.isEmpty else { return }
        let problem = record.skipped.permanent + record.retries > 0
        onLine(.init(timestamp: Date(), level: problem ? .warn : .info,
            text: "[\(problem ? "warn" : "info")] account names: "
                + parts.joined(separator: "; ")))
    }
}
