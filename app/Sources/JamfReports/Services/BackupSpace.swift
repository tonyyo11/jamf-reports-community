import Foundation

/// Whether the backups folder's volume has room for one more backup, asked before anything is
/// written: a volume that fills half way costs the backup and whatever else writes there.
enum BackupSpace {
    struct Shortfall: Equatable, Sendable {
        let free: Int64
        let need: Int64
    }

    /// Kept free on top of the expected size, and the whole requirement when no backup is kept
    /// to size the next one by.
    static let margin: Int64 = 100_000_000

    /// Nil when there is room, or when the free space cannot be read: that refuses nothing.
    /// The next backup is expected to be the size of the newest one kept, whichever Mac made it.
    static func shortfall(in backupsRoot: URL, free: (URL) -> Int64? = Self.free) -> Shortfall? {
        guard let available = free(backupsRoot) else { return nil }
        let need = (newestKeptSize(in: backupsRoot) ?? 0) + margin
        return available < need ? Shortfall(free: available, need: need) : nil
    }

    /// What the system says it can make room for (it purges caches first); a volume that reports
    /// no such figure, a network share for one, answers with its plain free space.
    static func free(_ folder: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]
        guard let values = try? folder.resourceValues(forKeys: keys) else { return nil }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        // Some shares answer 0 when they cannot say; a volume that really is full fails the write.
        return values.volumeAvailableCapacity.flatMap { $0 > 0 ? Int64($0) : nil }
    }

    private static func newestKeptSize(in backupsRoot: URL) -> Int64? {
        let folders = BackupMaintenance.finishedFolders(in: backupsRoot) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
        }
        return folders.sorted { modified($0) > modified($1) }.lazy
            .map { CLIBridge.directoryStats($0) }.first { $0.fileCount > 0 }?.sizeBytes
    }
}
