import Foundation

extension ConfigDoctorService {

    /// Most folders the row names; the rest are counted.
    static let halfCopyNamesShown = 12

    /// A row only when the workspace's backups folder holds hidden folders a 2.12.0 merge
    /// staged and left (`HalfCopiedBackups`); never a pass row, so a workspace without any adds
    /// nothing to `check --json` or the warning count.
    static func halfCopiedBackupRows(profile: String, now: Date = Date()) -> [DoctorRow] {
        HalfCopiedBackups.find(profile: profile, now: now)
            .map { [halfCopiedBackupRow($0, profile: profile)] } ?? []
    }

    static func halfCopiedBackupRow(_ found: HalfCopiedBackups.Found, profile: String) -> DoctorRow {
        let count = found.folders.count
        let total = found.totalBytes.map { FileDisplay.size($0) }
        let summary: String
        switch (count == 1, total) {
        case (true, let size?): summary = L("1 hidden folder, \(size)")
        case (true, nil): summary = L("1 hidden folder")
        case (false, let size?): summary = L("\(count) hidden folders, \(size)")
        case (false, nil): summary = L("\(count) hidden folders")
        }
        var lines = [summary]
        for folder in found.folders.prefix(halfCopyNamesShown) {
            let name = ConfigSchema.displayText(folder.name)
            lines.append(folder.bytes.map { "  \(name)  \(FileDisplay.size($0))" } ?? "  \(name)")
        }
        let more = count - halfCopyNamesShown
        if more > 0 { lines.append(more == 1 ? L("  and 1 more") : L("  and \(more) more")) }
        return DoctorRow(
            id: "workspace.half_copied_backups",
            severity: .suggest,
            title: L("Half-copied backups from an older merge"),
            detail: lines.joined(separator: "\n"),
            hint: L("An older build's workspace merge copied backups into this workspace and stopped partway. These hidden folders are what it had staged: nothing reads or removes them, and only folders untouched for an hour are listed. Move keeps every file: the folders go into a new folder inside the merged folder beside your workspaces, where you can check them and delete them yourself."),
            action: .moveHalfCopiedBackups(profile: profile, found))
    }
}
