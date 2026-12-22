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
    /// Nil when nothing is there, and also for a link, a plain file or an unlistable folder in
    /// the picker's way, which `readNewest` reports as `.notRead`.
    func newestFile(in dataDir: URL) -> URL? {
        FileManager.newestJSONFile(in: dataDir.appendingPathComponent(name, isDirectory: true))
    }

    /// The kind's newest file and what reading it gave. The file comes back with a failed read,
    /// so the freshness chip and the snapshot date still say when a damaged file was collected.
    /// A kind folder that is a link or a plain file, an unlistable folder or a link at the
    /// newest stamp is `.notRead`, never "not collected" (the picker would drop it unseen).
    func readNewest<Row: Decodable & Sendable>(
        _ row: Row.Type, in dataDir: URL
    ) -> (file: URL?, read: SnapshotRead<[Row]>) {
        let file = newestFile(in: dataDir)
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: name) {
            return (file, .notRead(.folderNotUsed))
        }
        return (file, read(row, file: file))
    }

    /// Reads one picked file, `<data folder>/<kind>/<file>`: bounded, a link refused, `null`
    /// per `nullIsEmpty`. Nil, or a file that is gone, is `.notCollected`; a file that does not
    /// read is `.unreadable` (a size refusal repeats, but the interim wording is the same);
    /// one that does not decode as a list of `Row` is `.damaged`, named by its cleaned file name.
    func read<Row: Decodable & Sendable>(_ row: Row.Type, file: URL?) -> SnapshotRead<[Row]> {
        guard let file, FileManager.default.fileExists(atPath: file.path) else {
            return .notCollected
        }
        let dataFolder = file.deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? BoundedFile.readLoggedResult(file, inside: dataFolder).get() else {
            // Gone between the pick and the read: nothing there, not a file that failed.
            return FileManager.default.fileExists(atPath: file.path)
                ? .notRead(.unreadable) : .notCollected
        }
        guard let rows = try? JSONDecoder().decode(
            [Row].self, from: nullIsEmpty ? data.nullAsEmptyList : data
        ) else {
            return .notRead(.damaged(ConfigSchema.displayText(file.lastPathComponent)))
        }
        return .value(rows)
    }
}
