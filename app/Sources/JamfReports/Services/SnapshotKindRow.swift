import Foundation

/// One snapshot kind and the policy every reader of it needs, so a reader asks the row instead of
/// carrying its own `nullIsEmpty:` argument. The four Jamf Protect kinds and the release dates
/// have rows so far; a kind joins when its first reader moves onto `SnapshotRead`. A refusal of
/// the kind's newest file is recorded under its name (`BoundedFile.refusalSentence`), as every
/// tab loader's is, so a report that reads the same kind says it was not read.
struct SnapshotKindRow: Sendable, Hashable {
    let name: String
    /// jamf-cli prints a saved `null`, not `[]`, for an empty list of this kind: `null` reads as
    /// no rows. False makes `null` a file that is not a list, which reads as damaged. The four
    /// Protect kinds are true because `NullListDecodeReaderTests` pins `null` as no computers
    /// for them (a ruling the table inherits, 2026-12-22).
    let nullIsEmpty: Bool

    static let protectOverview = SnapshotKindRow(name: "protect-overview", nullIsEmpty: true)
    static let protectAlerts = SnapshotKindRow(name: "protect-alerts", nullIsEmpty: true)
    static let protectComputers = SnapshotKindRow(name: "protect-computers", nullIsEmpty: true)
    static let protectPlans = SnapshotKindRow(name: "protect-plans", nullIsEmpty: true)
    static let protect = [protectOverview, protectAlerts, protectComputers, protectPlans]
    /// The merged release dates the app writes itself, so `null` is not an empty answer it knows;
    /// it has always read as no rows, and still does.
    static let patchReleaseDates = SnapshotKindRow(name: "patch-release-dates", nullIsEmpty: true)

    /// The newest file of the kind under `dataDir`, in its own folder or flat beside it, by the
    /// one picker rule. Nil when nothing is there, and also for a kind folder the picker cannot
    /// use (a link, a plain file, one that cannot be listed), which `readNewest` reports as
    /// `.notRead`.
    func newestFile(in dataDir: URL) -> URL? {
        guard let picked = FileManager.newestSnapshotURL(kind: name, in: dataDir) else {
            return nil
        }
        // The listing names a folder by its real path (`/private/var/...` for `/var/...`); the
        // file comes back under the caller's own form of the data folder, as it did before the
        // picker was shared, so it compares equal to the path a caller built. The layout is the
        // parent's whole path against the kind folder's, not its base name: a data folder that is
        // itself named like the kind holds its flat files directly.
        let kindFolder = dataDir.appendingPathComponent(name, isDirectory: true)
        let parent = Self.sameFolder(picked.deletingLastPathComponent(), kindFolder)
            ? kindFolder : dataDir
        return parent.appendingPathComponent(picked.lastPathComponent)
    }

    private static func sameFolder(_ first: URL, _ second: URL) -> Bool {
        first.resolvingSymlinksInPath().standardizedFileURL.path
            == second.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The kind's newest file and what reading it gave. The file comes back with a failed read,
    /// so the freshness chip and the snapshot date still say when a damaged file was collected.
    /// A kind folder that is a link or a plain file, an unlistable folder or a picked file that is
    /// not a regular file is `.notRead(.folderNotUsed)`, never "not collected" (the picker would
    /// drop it unseen), and an older file does not stand in for it: no file comes back, so the
    /// older one does not date the kind either. A non-regular older entry the pick passed over
    /// refuses nothing.
    func readNewest<Row: Decodable & Sendable>(
        _ row: Row.Type, in dataDir: URL
    ) -> (file: URL?, read: SnapshotRead<[Row]>) {
        let file = newestFile(in: dataDir)
        if ServerHealth.pickIsPlanted(dataDir: dataDir, kind: name, picked: file) {
            BoundedFile.noteOtherRefusal(
                kind: name,
                reason: "its folder or its newest file is a link, a plain file or cannot be listed")
            AppLogger.event(
                .collect, .error,
                "\(name): the newest entry is a link, a plain file or an unlistable folder")
            return (nil, .notRead(.folderNotUsed))
        }
        return (file, read(row, file: file, inside: dataDir))
    }

    /// Reads one picked file, `<data folder>/<kind>/<file>` or flat in the data folder (`root`
    /// names it; a kind folder's own parent is the default): bounded, a link refused, `null`
    /// per `nullIsEmpty`. Nil, or a file that is gone (ENOENT), is `.notCollected`; any other
    /// read failure is `.unreadable` (a size refusal repeats, but the interim wording is the
    /// same); a file that does not decode as a list of `Row` is `.damaged`, named by its cleaned
    /// file name. The answer comes from the read's own error, not a second look at the path: a
    /// peer's link swapped in after the pick is `.unreadable`, not a missing file.
    func read<Row: Decodable & Sendable>(
        _ row: Row.Type, file: URL?, inside root: URL? = nil
    ) -> SnapshotRead<[Row]> {
        guard let file else { return .notCollected }
        let dataFolder = root
            ?? file.deletingLastPathComponent().deletingLastPathComponent()
        let data: Data
        switch BoundedFile.readNewestSnapshotResult(file, kind: [name], inside: dataFolder) {
        case .success(let bytes): data = bytes
        case .failure(.unreadable(ENOENT)): return .notCollected
        case .failure: return .notRead(.unreadable)
        }
        let shown = ConfigSchema.displayText(file.lastPathComponent)
        guard let rows = try? JSONDecoder().decode(
            [Row].self, from: nullIsEmpty ? data.nullAsEmptyList : data
        ) else {
            // The banner sends the reader to the log for the file's name.
            AppLogger.event(.collect, .error, "\(shown) not read: not a list of \(Row.self)")
            BoundedFile.noteOtherRefusal(kind: name, reason: BoundedFile.notAListReason)
            return .notRead(.damaged(shown))
        }
        AttentionLog.noteReadable([name])
        return .value(rows)
    }
}
