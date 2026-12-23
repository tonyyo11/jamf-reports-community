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
    /// The next backup is expected to be the size of the newest one kept with a Jamf Pro part,
    /// whichever Mac made it.
    static func shortfall(
        in backupsRoot: URL, now: Date = Date(), free: (URL) -> Int64? = Self.free
    ) -> Shortfall? {
        guard let available = free(backupsRoot) else { return nil }
        let need = sum(newestKeptSize(in: backupsRoot, now: now) ?? 0, margin)
        return available < need ? Shortfall(free: available, need: need) : nil
    }

    /// What the system says it can make room for (it purges caches first); a volume that reports
    /// no such figure, a network share for one, answers with its plain free space.
    static func free(_ folder: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]
        guard let values = try? folder.resourceValues(forKeys: keys) else { return nil }
        return figure(
            important: values.volumeAvailableCapacityForImportantUsage,
            plain: values.volumeAvailableCapacity)
    }

    /// Some shares answer 0 when they cannot say; a volume that really is full fails the write.
    static func figure(important: Int64?, plain: Int?) -> Int64? {
        if let important, important > 0 { return important }
        return plain.flatMap { $0 > 0 ? Int64($0) : nil }
    }

    /// A sparse file can claim any size, so a sum stops at the most a size can be.
    static func sum(_ size: Int64, _ more: Int64) -> Int64 {
        let (sum, overflows) = size.addingReportingOverflow(more)
        return overflows ? .max : sum
    }

    /// By the date the backup was made, then its name, so two of the same moment always give the
    /// same answer.
    private static func newestKeptSize(in backupsRoot: URL, now: Date) -> Int64? {
        (BackupMaintenance.keptJamfProBackups(in: backupsRoot, now: now) ?? [])
            .max { ($0.made, $0.url.lastPathComponent) < ($1.made, $1.url.lastPathComponent) }
            .map { allocatedSize(of: $0.url) }
    }

    /// The most entries a size is read from: a folder with more is no backup jamf-cli wrote, and
    /// must not hold a run.
    private static let maxEntriesSized = 200_000

    /// The room the files in `folder` take on the disk, which is what a backup needs; the length
    /// a file reports can be more than it ever wrote (`room`).
    static func allocatedSize(of folder: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return 0 }
        var size: Int64 = 0
        var seen = 0
        for case let file as URL in files {
            seen += 1
            if seen > maxEntriesSized { break }
            var info = stat()
            guard lstat(file.path, &info) == 0 else { continue }
            size = sum(size, room(for: info))
        }
        return size
    }

    /// The room one file of a backup takes. A cloud file that is not on this Mac takes none here,
    /// so its length counts; one with several names is not a backup's, and neither is a link.
    static func room(for file: stat) -> Int64 {
        guard file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1 else { return 0 }
        if SnapshotRewriteWalk.isDataless(flags: file.st_flags) { return max(0, file.st_size) }
        return min(max(0, file.st_blocks), .max / 512) * 512
    }

    /// `bytes` as "1.2 GB" whatever language this Mac is set to: the sentence it goes into is
    /// also a log line and a webhook card, which are English.
    static func text(_ bytes: Int64) -> String {
        bytes.formatted(
            .byteCount(style: .file).locale(Locale(identifier: "en_US_POSIX")))
    }
}
