import Foundation

extension SavedCopyFolders {

    // MARK: - Waiting

    /// Every workspace folder under `root`, with its name.
    static func liveWorkspaces(under root: URL) -> [(name: String, folder: URL)]? {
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
    static func holds(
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
