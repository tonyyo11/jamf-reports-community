import Foundation

/// The folders outside a workspace's configured ones that hold its saved snapshots, or those of a
/// workspace merged into another: each folder under `_merged`, ready or waiting, and a live
/// workspace's default folders its settings no longer name.
///
/// A folder is only reached through `WorkspacePaths.confinedFolder` below the workspaces root.
enum SavedCopyFolders {

    /// Why merged folders are left alone for now.
    enum Wait: Equatable, Sendable {
        /// Another Mac holds a claim on a workspace (`Host.display`).
        case peer(host: String)
        /// A merge into this workspace is unfinished; `beganHere` when this Mac can resume it.
        case merge(workspace: String, beganHere: Bool)
        /// The merge record in this workspace is incomplete or cannot be read.
        case record(workspace: String)
        /// This folder (its last name) is a link or cannot be listed.
        case folder(String, isLink: Bool)
    }

    /// Why a merged folder's names are kept.
    enum Kept: Equatable, Sendable {
        /// The merged workspace's own settings say so.
        case setting
        /// Its settings are missing, cannot be read or do not agree.
        case unknown
        /// A workspace that keeps snapshots inside it keeps names, or may.
        case workspace
    }

    /// A merged folder that may be changed.
    struct Merged: Equatable, Sendable {
        /// Its name under `_merged`.
        let name: String
        var kept: Kept?
        var keepsNames: Bool { kept != nil }
        /// Folders that can hold its config.yaml or a backup copy of it, below the workspaces root.
        var configFolders: [[String]] {
            [["_merged", name, "workspace"], ["_merged", name, "archive", "config"]]
        }
        /// Folders holding its run logs, below the workspaces root.
        var logFolders: [[String]] {
            [["_merged", name, "workspace", "automation", "logs"],
             ["_merged", name, "archive", "runHistory", "logs"]]
        }
        /// Folders holding kind folders, as components below the workspaces root.
        var snapshotRoots: [[String]] = []
        /// Folders the merged workspace's settings name that were not found below it.
        var notPlaced = 0
    }

    struct Found: Equatable, Sendable {
        var ready: [Merged] = []
        /// How many merged folders are left for later, and why.
        var waiting = 0
        var waits: [Wait] = []
    }

    /// With `isEvicted`, for a pass that downloads nothing, merged folders wait while a record or
    /// settings file they depend on is stored only in the cloud, and `kept` is not worked out.
    static func find(
        root: URL, appSupport: URL, dataDirOf: (URL) -> URL?, isEvicted: ((URL) -> Bool)? = nil
    ) -> Found {
        guard let merged = try? WorkspacePaths.confinedFolder(["_merged"], under: root),
              let names = names(in: merged) else {
            let isLink = FileManager.isLink(root.appendingPathComponent("_merged"))
            return Found(waiting: 1, waits: [.folder("_merged", isLink: isLink)])
        }
        guard !names.isEmpty else { return Found() }
        // Unlisted, no merge or claim can be ruled out.
        guard let live = liveWorkspaces(under: root) else {
            return Found(
                waiting: names.count, waits: [.folder(root.lastPathComponent, isLink: false)])
        }
        func evicted(_ files: [String], in folder: URL) -> Bool {
            guard let isEvicted else { return false }
            return files.contains { isEvicted(folder.appendingPathComponent($0)) }
        }
        let records = [SharedWorkspace.claimFilename, ".merge-journal.json", ".merge-plan.json"]
        let unknown = live.contains {
            evicted(records.map { "automation/" + $0 }, in: $0.folder)
        }
        let holds = unknown ? (all: [.folder(root.lastPathComponent, isLink: false)], named: [:])
            : holds(live, names: Set(names), appSupport: appSupport)
        var found = Found()
        for name in names {
            let folder = merged.appendingPathComponent(name, isDirectory: true)
            let unlisted = unlisted(folder, name: name)
            // Neither: a record alone, or another of the app's folders.
            guard !unlisted.isEmpty || ["workspace", "archive"].contains(where: {
                ConfigLoader.isPresent(folder.appendingPathComponent($0))
            }) else { continue }
            let settings = evicted(["workspace/config.yaml"], in: folder)
                ? [Wait.folder(name, isLink: false)] : []
            let why = holds.all + (holds.named[name] ?? []) + unlisted + settings
            guard why.isEmpty else {
                found.waiting += 1
                found.waits += why.filter { !found.waits.contains($0) }
                continue
            }
            var one = Merged(name: name)
            if isEvicted == nil {
                one.kept = kept(name, among: names, root: root)
                    ?? (isKeptByAWorkspace(folder, live: live, dataDirOf: dataDirOf)
                        ? .workspace : nil)
            }
            (one.snapshotRoots, one.notPlaced) = snapshotRoots(name, root: root)
            found.ready.append(one)
        }
        return found
    }

    /// The folders and links in `merged`, sorted; nil when it cannot be listed.
    private static func names(in merged: URL) -> [String]? {
        guard ConfigLoader.isPresent(merged) else { return [] }
        return FileManager.snapshotFolderEntries(in: merged, includingPropertiesForKeys: nil)?
            .filter {
                FileManager.isLink($0)
                    || (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            .map(\.lastPathComponent).sorted()
    }

    /// The wait for a folder that is a link or cannot be listed.
    private static func unlisted(_ folder: URL, name: String) -> [Wait] {
        let listed = !FileManager.isLink(folder) && FileManager.snapshotFolderEntries(
            in: folder, includingPropertiesForKeys: nil) != nil
        return listed ? [] : [.folder(name, isLink: FileManager.isLink(folder))]
    }

    /// The snapshot files listed in `merged`; a listing only, no file is read.
    static func fileCount(of merged: Merged, root: URL) -> Int {
        let kinds = ReportEngine.reduceKinds.flatMap(\.folders) + ReportEngine.deviceCacheFolders
        var count = 0
        for components in merged.snapshotRoots {
            for kind in kinds {
                guard let folder = try? WorkspacePaths.confinedFolder(
                    components + [kind], under: root),
                    case .files(let listed) = SnapshotRewriteWalk.list(
                        dir: folder, limit: .max, including: isSnapshotCopy)
                else { continue }
                count += listed.files.count
            }
        }
        return count
    }

    /// A snapshot file, or a copy of one that a failed swap-back set aside.
    static func isSnapshotCopy(_ url: URL) -> Bool {
        SnapshotRewriteWalk.isSnapshotFile(
            URL(fileURLWithPath: ReportEngine.unrecoveredName(url.lastPathComponent)))
    }

    /// The workspace's own default folders that are there and are not the configured ones.
    static func leftDefaults(
        workspace: URL, dataDir: URL, archiveRoot: URL?
    ) -> (data: URL?, archive: URL?) {
        func left(_ name: String, configured: URL?) -> URL? {
            let folder = workspace.appendingPathComponent(name, isDirectory: true)
            guard ConfigLoader.isPresent(folder), !FileManager.isLink(folder),
                  configured.map(resolved) != resolved(folder) else { return nil }
            return folder
        }
        return (left("jamf-cli-data", configured: dataDir),
                left("_archive", configured: archiveRoot))
    }

    /// `value`, a folder typed in a merged workspace's settings, as components below that
    /// workspace; nil when it cannot be placed there. An absolute path has to lie under
    /// `<root>/<source>/`, the root as written or resolved.
    static func placed(_ value: String, source: String?, root: URL) -> [String]? {
        let expanded = WorkspacePaths.expandTilde(value)
        let parts = expanded.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        guard expanded.hasPrefix("/") else { return parts }
        guard let source else { return nil }
        let path = URL(fileURLWithPath: expanded).standardizedFileURL.path
        for base in [root.standardizedFileURL, root.resolvingSymlinksInPath()] {
            let prefix = base.appendingPathComponent(source).path + "/"
            if path.hasPrefix(prefix) {
                return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
            }
        }
        return nil
    }

    private static func resolved(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - Waiting

    /// Every workspace folder under `root`, with its name.
    private static func liveWorkspaces(under root: URL) -> [(name: String, folder: URL)]? {
        FileManager.snapshotFolderEntries(
            in: root.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)?
            .compactMap { entry in
                guard let name = ProfileName.name(fromPathComponent: entry.lastPathComponent),
                      ProfileService.isValid(name) else { return nil }
                return (name, entry.resolvingSymlinksInPath())
            }
    }

    /// What keeps merged folders waiting: `all` holds every one, `named` the one a merge record
    /// or this Mac's note of a merge names.
    private static func holds(
        _ live: [(name: String, folder: URL)], names: Set<String>, appSupport: URL
    ) -> (all: [Wait], named: [String: [Wait]]) {
        var all: [Wait] = []
        var named: [String: [Wait]] = [:]
        for (workspace, folder) in live {
            if case .blocked(let claim) = SharedWorkspace.decide(
                existing: SharedWorkspace.readClaim(profile: workspace),
                me: SharedWorkspace.currentHost, now: Date()) {
                all.append(.peer(host: claim.host.display))
            }
            for held in mergeHolds(workspace, folder, names: names, appSupport: appSupport) {
                if let name = held.name {
                    named[name, default: []].append(held.why)
                } else {
                    all.append(held.why)
                }
            }
        }
        return (all, named)
    }

    /// What one workspace's merge record holds: the folder it names, or every folder (nil) when
    /// it cannot be read or names nothing on disk. A record is matched by the folder's name
    /// alone. The files are only read.
    private static func mergeHolds(
        _ workspace: String, _ folder: URL, names: Set<String>, appSupport: URL
    ) -> [(name: String?, why: Wait)] {
        let unreadable: [(name: String?, why: Wait)] = [(nil, .record(workspace: workspace))]
        guard let automation = try? WorkspacePaths.confinedFolder(
            ["automation"], under: folder) else { return unreadable }
        let progress = automation.appendingPathComponent(".merge-journal.json")
        let plan = automation.appendingPathComponent(".merge-plan.json")
        let present = [progress, plan].filter { ConfigLoader.isPresent($0) }.count
        guard present > 0 else { return [] }
        guard present == 2,
              let record = try? WorkspaceMergeJournal.readProgress(progress) else {
            return unreadable
        }
        let note = WorkspaceMergeJournal.started(target: workspace, appSupport: appSupport)
        // The two tests the Environment card makes before it offers Resume.
        let planData = try? BoundedFile.read(
            plan, limit: WorkspaceMergeJournal.planLimit, followSymlinks: false)
        let beganHere = note?.planSHA256 == record.planSHA256
            && planData.map(WorkspaceMergeJournal.sha256Hex) == record.planSHA256
        let why = Wait.merge(workspace: workspace, beganHere: beganHere)
        let name = URL(fileURLWithPath: record.mergedFolder).lastPathComponent
        var held = [(names.contains(name) ? name : nil, why)]
        if let note {
            held.append((URL(fileURLWithPath: note.mergedFolder).lastPathComponent, why))
        }
        return held
    }
}

// MARK: - Keeping names

extension SavedCopyFolders {
    /// `name` without its `-yyyyMMdd-HHmmss` ending, nil when it has none.
    private static func stem(of name: String) -> String? {
        guard let stamp = name.range(of: #"-[0-9]{8}-[0-9]{6}$"#, options: .regularExpression)
        else { return nil }
        return String(name[..<stamp.lowerBound])
    }

    /// What a config.yaml says about account names; `unreadable` covers a value that is no
    /// boolean, and keeps names as `keeps` does.
    private enum Setting { case removes, keeps, unreadable }

    /// The merged workspace's own settings decide: its config.yaml and the copy in the merge's
    /// archive. Without either, the workspace of that name and the newest other merged folder of
    /// it. Any that keeps them, or none found, keeps them.
    private static func kept(_ name: String, among names: [String], root: URL) -> Kept? {
        func own(_ folder: String) -> [Setting] {
            Merged(name: folder).configFolders.compactMap { setting($0, root: root) }
        }
        var settings = own(name)
        if !settings.isEmpty {
            if settings.allSatisfy({ $0 == .removes }) { return nil }
            return settings.allSatisfy({ $0 == .keeps }) ? .setting : .unknown
        }
        if let stem = stem(of: name) {
            if ProfileName.name(fromPathComponent: stem) != nil,
               let live = setting([stem], root: root) {
                settings.append(live)
            }
            if let newest = names.filter({ $0 != name && self.stem(of: $0) == stem }).max() {
                settings += own(newest)
            }
        }
        // Its own settings are not there, whatever another folder of the name says.
        return settings.isEmpty || settings.contains { $0 != .removes } ? .unknown : nil
    }

    /// Whether the workspace `name` under `root` has settings that keep account names.
    static func keepsNames(workspace name: String, root: URL) -> Bool {
        (setting([ProfileName.pathComponent(name)], root: root) ?? .removes) != .removes
    }

    /// What the config.yaml in the folder at `components` says, nil when there is none. One that
    /// cannot be read or does not load keeps names.
    private static func setting(_ components: [String], root: URL) -> Setting? {
        guard let folder = try? WorkspacePaths.confinedFolder(components, under: root) else {
            return .unreadable
        }
        let config = folder.appendingPathComponent("config.yaml")
        return ConfigLoader.isPresent(config) ? setting(config: config) : nil
    }

    private static func setting(config: URL) -> Setting {
        guard let text = try? ConfigLoader.readText(at: config),
              (try? ConfigLoader.loadFromString(text)) != nil else { return .unreadable }
        switch ConfigLoader.keepAccountNamesSetting(text: text) {
        case .absent, .notKept: return .removes
        case .keep: return .keeps
        case .notBoolean: return .unreadable
        }
    }

    /// A workspace which keeps names and keeps snapshots inside `folder`, or whose snapshot
    /// folders are not all known.
    private static func isKeptByAWorkspace(
        _ folder: URL, live: [(name: String, folder: URL)], dataDirOf: (URL) -> URL?
    ) -> Bool {
        let inside = resolved(folder) + "/"
        return live.contains { workspace in
            guard let data = dataDirOf(workspace.folder),
                  setting(config: workspace.folder.appendingPathComponent("config.yaml"))
                      != .removes else { return false }
            guard let folders = snapshotFolders(of: workspace.folder, dataDir: data) else {
                return true
            }
            return folders.contains { (resolved($0) + "/").hasPrefix(inside) }
        }
    }

    // MARK: - Folders

    /// The merge's archive, the merged workspace's default folders and those its settings name
    /// inside it, with the number of named folders that were not found there.
    private static func snapshotRoots(_ name: String, root: URL) -> ([[String]], Int) {
        let workspace = ["_merged", name, "workspace"]
        var roots = [
            ["_merged", name, "archive", "snapshots"],
            workspace + ["jamf-cli-data"],
            workspace + ["_archive", "jamf-cli-data"]
        ]
        // A link there is not used and never will be, so it does not hold the pass open.
        let named = roots.count
        roots = roots.filter { (try? WorkspacePaths.confinedFolder($0, under: root)) != nil }
        var notPlaced = named - roots.count
        guard let folder = try? WorkspacePaths.confinedFolder(workspace, under: root),
              let text = try? ConfigLoader.readText(
                at: folder.appendingPathComponent("config.yaml")),
              let mapping = try? ConfigLoader.rawMapping(fromYAML: text)
        else { return (roots, notPlaced) }
        let typed: [(path: [String], below: [String])] = [
            (["jamf_cli", "data_dir"], []),
            (["retention", "archive_dir"], ["jamf-cli-data"])
        ]
        for (path, below) in typed {
            if MistypedPath.find(path, in: text) != nil {
                notPlaced += 1
                continue
            }
            let typed = ConfigLoader.rawValue(at: path, in: mapping) as? String
            guard let value = typed?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { continue }
            guard let parts = placed(value, source: stem(of: name), root: root),
                  (try? WorkspacePaths.confinedFolder(workspace + parts, under: root)) != nil
            else {
                notPlaced += 1
                continue
            }
            let components = workspace + parts + below
            if !roots.contains(components) { roots.append(components) }
        }
        return (roots, notPlaced)
    }
}
