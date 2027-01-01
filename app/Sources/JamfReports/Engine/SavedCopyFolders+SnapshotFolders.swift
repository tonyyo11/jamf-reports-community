import Foundation

extension SavedCopyFolders {

    /// Where `workspace` keeps snapshots: its data folder, the folder retention archives to, and
    /// the default of each. Nil when config.yaml does not load, or `retention.archive_dir` is
    /// typed and does not read.
    static func snapshotFolders(of workspace: URL, dataDir: URL) -> [URL]? {
        // Not a best-effort read: "nothing set" and "did not load" must not read the same.
        let config: RetentionConfig?
        do {
            guard try SnapshotRetentionService.mistypedArchive(in: workspace) == nil else {
                return nil
            }
            config = try ConfigLoader.loadIfPresent(
                from: workspace.appendingPathComponent("config.yaml"))?.retention
        } catch {
            AppLogger.collect.warning("snapshot folders: config.yaml was not read")
            return nil
        }
        // Asked whether or not retention is on: files moved earlier are still there. A refused
        // folder takes no files, so the default stands for it.
        let typed = try? SnapshotRetentionService.typedArchiveRoot(
            config: config, workspace: workspace)
        let archives = [workspace.appendingPathComponent("_archive", isDirectory: true), typed]
        return [dataDir, workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)]
            + archives.compactMap { $0?.appendingPathComponent("jamf-cli-data", isDirectory: true) }
    }
}
