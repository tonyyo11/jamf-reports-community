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
        /// A merge into this workspace is unfinished.
        case merge(workspace: String)
        /// The merge record in this workspace is incomplete or cannot be read.
        case record(workspace: String)
        /// `_merged`, or a folder in it, is a link or cannot be listed.
        case folder(String)
    }

    /// A merged folder that may be changed.
    struct Merged: Equatable, Sendable {
        /// Its name under `_merged`.
        let name: String
        var keepsNames = false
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

    static func find(root: URL, appSupport: URL, dataDirOf: (URL) -> URL?) -> Found {
        guard let merged = try? WorkspacePaths.confinedFolder(["_merged"], under: root),
              let names = names(in: merged) else {
            return Found(waiting: 1, waits: [.folder("_merged")])
        }
        guard !names.isEmpty else { return Found() }
        // Unlisted, no merge or claim can be ruled out.
        guard let live = liveWorkspaces(under: root) else {
            return Found(waiting: names.count, waits: [.folder(root.lastPathComponent)])
        }
        let holds = holds(live, names: Set(names), appSupport: appSupport)
        var found = Found()
        for name in names {
            let folder = merged.appendingPathComponent(name, isDirectory: true)
            let unlisted = unlisted(folder, name: name)
            // Neither: a record alone, or another of the app's folders.
            guard !unlisted.isEmpty || ["workspace", "archive"].contains(where: {
                ConfigLoader.isPresent(folder.appendingPathComponent($0))
            }) else { continue }
            let why = holds.all + (holds.named[name] ?? []) + unlisted
            guard why.isEmpty else {
                found.waiting += 1
                found.waits += why.filter { !found.waits.contains($0) }
                continue
            }
            var one = Merged(name: name)
            one.keepsNames = keepsNames(name, among: names, root: root)
                || isKeptByAWorkspace(folder, live: live, dataDirOf: dataDirOf)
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
        return listed ? [] : [.folder("_merged/\(name)")]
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
        var held: [(name: String?, why: Wait)] = []
        if let note = WorkspaceMergeJournal.started(target: workspace, appSupport: appSupport) {
            let name = URL(fileURLWithPath: note.mergedFolder).lastPathComponent
            held.append((name, .merge(workspace: workspace)))
        }
        guard present == 2,
              let record = try? WorkspaceMergeJournal.readProgress(progress) else {
            return held + unreadable
        }
        let name = URL(fileURLWithPath: record.mergedFolder).lastPathComponent
        return held + [(names.contains(name) ? name : nil, .merge(workspace: workspace))]
    }

    // MARK: - Keeping names

    /// `name` without its `-yyyyMMdd-HHmmss` ending, nil when it has none.
    private static func stem(of name: String) -> String? {
        guard let stamp = name.range(of: #"-[0-9]{8}-[0-9]{6}$"#, options: .regularExpression)
        else { return nil }
        return String(name[..<stamp.lowerBound])
    }

    /// The merged workspace's own settings decide: its config.yaml and the copy in the merge's
    /// archive. Without either, the workspace of that name and the newest other merged folder of
    /// it. Any that keeps them, or none found, keeps them.
    private static func keepsNames(_ name: String, among names: [String], root: URL) -> Bool {
        func own(_ folder: String) -> [Bool] {
            [["workspace"], ["archive", "config"]].compactMap {
                keeps(["_merged", folder] + $0, root: root)
            }
        }
        var settings = own(name)
        if settings.isEmpty, let stem = stem(of: name) {
            if ProfileName.name(fromPathComponent: stem) != nil,
               let live = keeps([stem], root: root) {
                settings.append(live)
            }
            if let newest = names.filter({ $0 != name && self.stem(of: $0) == stem }).max() {
                settings += own(newest)
            }
        }
        return settings.isEmpty || settings.contains(true)
    }

    /// What the config.yaml in the folder at `components` says, nil when there is none. One that
    /// cannot be read or does not load keeps names.
    private static func keeps(_ components: [String], root: URL) -> Bool? {
        guard let folder = try? WorkspacePaths.confinedFolder(components, under: root) else {
            return true
        }
        let config = folder.appendingPathComponent("config.yaml")
        return ConfigLoader.isPresent(config) ? keeps(config: config) : nil
    }

    private static func keeps(config: URL) -> Bool {
        guard let text = try? ConfigLoader.readText(at: config),
              (try? ConfigLoader.loadFromString(text)) != nil else { return true }
        switch ConfigLoader.keepAccountNamesSetting(text: text) {
        case .absent, .notKept: return false
        case .keep, .notBoolean: return true
        }
    }

    /// A workspace whose data folder is inside `folder` and which keeps names.
    private static func isKeptByAWorkspace(
        _ folder: URL, live: [(name: String, folder: URL)], dataDirOf: (URL) -> URL?
    ) -> Bool {
        let inside = resolved(folder) + "/"
        return live.contains { workspace in
            guard let data = dataDirOf(workspace.folder),
                  (resolved(data) + "/").hasPrefix(inside) else { return false }
            return keeps(config: workspace.folder.appendingPathComponent("config.yaml"))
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
