import Foundation

/// One snapshot kind and the policy every reader of it needs, so a reader asks the row instead of
/// carrying its own `nullIsEmpty:` argument. Only the four Jamf Protect kinds have rows so far; a
/// kind joins when its first reader moves onto `SnapshotRead`.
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

    /// The newest file of the kind in its own folder under `dataDir`, by the one picker rule.
    /// Nil when nothing is there, and also for a plain file or an unlistable folder in the
    /// picker's way, which `readNewest` reports as `.notRead`.
    func newestFile(in dataDir: URL) -> URL? {
        FileManager.newestJSONFile(in: dataDir.appendingPathComponent(name, isDirectory: true))
    }

    /// The kind's newest file and what reading it gave. The file comes back with a failed read,
    /// so the freshness chip and the snapshot date still say when a damaged file was collected.
    /// A kind folder that is a link or a plain file, an unlistable folder or a link at the
    /// newest stamp is `.notRead(.folderNotUsed)`, never "not collected" (the picker would drop
    /// it unseen), and an older file does not stand in for it: no file comes back, so the older
    /// one does not date the kind either.
    func readNewest<Row: Decodable & Sendable>(
        _ row: Row.Type, in dataDir: URL
    ) -> (file: URL?, read: SnapshotRead<[Row]>) {
        let file = newestFile(in: dataDir)
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: name) {
            AppLogger.event(
                .collect, .error,
                "\(name): the newest entry is a link, a plain file or an unlistable folder")
            return (nil, .notRead(.folderNotUsed))
        }
        return (file, read(row, file: file))
    }

    /// Reads one picked file, `<data folder>/<kind>/<file>`: bounded, a link refused, `null`
    /// per `nullIsEmpty`. Nil, or a file that is gone (ENOENT), is `.notCollected`; any other
    /// read failure is `.unreadable` (a size refusal repeats, but the interim wording is the
    /// same); a file that does not decode as a list of `Row` is `.damaged`, named by its cleaned
    /// file name. The answer comes from the read's own error, not a second look at the path: a
    /// peer's link swapped in after the pick is `.unreadable`, not a missing file.
    func read<Row: Decodable & Sendable>(_ row: Row.Type, file: URL?) -> SnapshotRead<[Row]> {
        guard let file else { return .notCollected }
        let dataFolder = file.deletingLastPathComponent().deletingLastPathComponent()
        let data: Data
        switch BoundedFile.readLoggedResult(file, inside: dataFolder) {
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
            return .notRead(.damaged(shown))
        }
        return .value(rows)
    }
}
