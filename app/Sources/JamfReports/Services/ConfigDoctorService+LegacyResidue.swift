import Foundation

/// Doctor rows for what earlier installs left behind (W9 PR 2). Listing only: nothing here
/// writes, moves or deletes, and every row runs only in the probes-on Doctor run.
extension ConfigDoctorService {

    /// Entries read from any one folder. A bigger folder is reported as "N+".
    static let legacyListingCap = 500
    /// Plist rows shown; the rest are counted in one more row.
    static let legacyPlistRowCap = 20

    /// All four families for one profile. Storage is judged per folder, the way the sibling
    /// cloud rows do, except the backups, which use the choice `ProBackup` already computed.
    static func legacyResidueRows(
        profile: String, config: ReportConfig?, parseError: String?, workspace: URL?
    ) -> [DoctorRow] {
        let shared = workspace.map { CloudStorage.isSharedStorage($0) } ?? false
        let historical = try? WorkspacePaths.historicalDir(for: profile)
        let choice = ProBackup.syncedStorageChoice(
            profile: profile, config: config, decodeFailure: parseError)
        return proBackupResidueRows(
            backupsDir: workspace?.appendingPathComponent("backups", isDirectory: true),
            choice: choice)
            + csvExportRows(
                historicalDir: historical,
                shared: historical.map { CloudStorage.isSharedStorage($0) } ?? false)
            + oldDiagnosticsRows(workspace: workspace, shared: shared)
            + legacyPlistRows(agentsDir: LaunchAgentService.agentsDir)
    }

    /// R2: backups that hold a Jamf Pro part, in a workspace on shared storage, while the
    /// operator has not allowed that. Counts and the newest date only; the app never moves a
    /// backup it cannot prove it wrote.
    static func proBackupResidueRows(
        backupsDir: URL?, choice: ProBackup.SyncedStorageChoice?
    ) -> [DoctorRow] {
        guard let backupsDir, let choice, choice.setting != .allowed,
              let entries = FileManager.snapshotFolderEntries(
                in: backupsDir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        var count = 0
        var newest: Date?
        for url in entries.prefix(legacyListingCap) where isRealFolder(url) {
            guard let data = try? BoundedFile.read(
                    url.appendingPathComponent("manifest.json"),
                    limit: BoundedFile.documentLimit, followSymlinks: false),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            // No Jamf Pro result means a backup from before 2.11, which holds Jamf Pro files.
            if BackupProductResult.pro(inManifest: manifest)?.leavesNoJamfProBackup == true {
                continue
            }
            count += 1
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let date, date > (newest ?? .distantPast) { newest = date }
        }
        guard count > 0 else { return [] }
        let place = ConfigSchema.displayText(choice.place)
        return [DoctorRow(
            id: "backup.pro_on_shared_storage", severity: .warn,
            title: L("Jamf Pro backups on shared storage"),
            detail: L("Backups with Jamf Pro configuration: \(listed(count, entries.count)), newest \(newest.map(dayText) ?? "unknown"). This workspace is \(place)."),
            hint: L("A Jamf Pro backup can hold LDAP, SMTP and API-client secrets. If your organization's storage policy does not allow that here, move them off the shared folder yourself; the app never moves or deletes them."))]
    }

    /// R3: `computers_*.csv` copies `charts.archive_current_csv` wrote before 2.11.
    static func csvExportRows(historicalDir: URL?, shared: Bool) -> [DoctorRow] {
        guard let historicalDir,
              let entries = FileManager.snapshotFolderEntries(
                in: historicalDir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        let files = entries.prefix(legacyListingCap).filter {
            $0.lastPathComponent.hasPrefix("computers_") && $0.pathExtension == "csv"
                && isRealFile($0)
        }
        guard !files.isEmpty else { return [] }
        let dates = files.compactMap {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
        }
        let range = dates.min().flatMap { low in
            dates.max().map { "\(dayText(low)) to \(dayText($0))" }
        } ?? "unknown"
        return [DoctorRow(
            id: "snapshots.csv_exports", severity: shared ? .warn : .suggest,
            title: L("Inventory exports from earlier versions"),
            detail: L("Files named computers_*.csv in this folder: \(listed(files.count, entries.count)), dated \(range). Each is a full computer export and nothing reads them."),
            hint: L("They can list serial numbers, user names and email addresses. Delete or move them yourself; the app never does."))]
    }

    /// R7: diagnostic bundles 2.2 to 2.9 wrote inside the workspace, with the redaction of
    /// their day.
    static func oldDiagnosticsRows(workspace: URL?, shared: Bool) -> [DoctorRow] {
        guard let workspace,
              let entries = FileManager.snapshotFolderEntries(
                in: workspace.appendingPathComponent("diagnostics", isDirectory: true),
                includingPropertiesForKeys: nil),
              !entries.isEmpty else { return [] }
        return [DoctorRow(
            id: "workspace.old_diagnostics", severity: shared ? .warn : .suggest,
            title: L("Old diagnostic bundles"),
            detail: L("Items in diagnostics/ in this workspace: \(listed(entries.count, entries.count)). Earlier versions wrote bundles here with less redaction than today's."),
            hint: L("Review them, then delete or move them. Current bundles are written under ~/Library/Logs/JamfReports instead."))]
    }

    /// R5 leftovers: one row per prefix plist still in `~/Library/LaunchAgents`, except the
    /// tick's own label. The retire in a later release handles the ones it can prove safe;
    /// this lists the rest, with a command sequence that still holds after the next login.
    static func legacyPlistRows(agentsDir: URL) -> [DoctorRow] {
        let found = LaunchAgentService.installedLegacy(in: agentsDir)
        let plan = ScheduleImport.plan(installed: found.schedules, unparseable: found.unparseable)
        let refused = Dictionary(
            plan.refused.map { ($0.label, $0.reason) }, uniquingKeysWith: { first, _ in first })
        let managed = Set(plan.managedLabels)
        // The command names the file the listing found; its Label is display only.
        let prefix = "\(LaunchAgentWriter.labelPrefix)."
        var fileOfLabel: [String: String] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(
            at: agentsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        where url.pathExtension == "plist" && url.lastPathComponent.hasPrefix(prefix) {
            if let label = LaunchAgentService.parse(url)?.launchAgentLabel {
                fileOfLabel[label] = fileOfLabel[label] ?? url.lastPathComponent
            }
        }
        var entries: [(file: String, reason: String, refused: Bool)] = []
        for schedule in found.schedules {
            guard let label = schedule.launchAgentLabel,
                  label != AutomationHealth.tickerLabel else { continue }
            let reason: String
            if let why = refused[label] {
                reason = L("it was not imported because \(why)")
            } else if managed.contains(label) {
                reason = L("it is a reserved automation label that the app now runs itself")
            } else {
                reason = L("its schedule was imported, and launchd still loads this file, so the schedule can run twice")
            }
            entries.append((fileOfLabel[label] ?? "\(label).plist", reason, refused[label] != nil))
        }
        for name in found.unparseable where name != "\(AutomationHealth.tickerLabel).plist" {
            entries.append((name, L("it could not be read, so the app cannot import it"), false))
        }
        entries.sort { $0.file < $1.file }
        var rows = entries.prefix(legacyPlistRowCap).enumerated().map { index, entry in
            let path = ProfileName.shellWord(agentsDir.appendingPathComponent(entry.file).path)
            let command = "launchctl bootout gui/$UID \(path); mv \(path) ~/.Trash/"
            return DoctorRow(
                id: "automation.legacy_plist.\(index + 1)", severity: .warn,
                title: L("Old LaunchAgent plist"),
                detail: L("\(ConfigSchema.displayText(entry.file)) is still in ~/Library/LaunchAgents: \(entry.reason)."),
                hint: entry.refused
                    ? L("Rebuild the schedule in the app first if you still need it. Then run: \(command)")
                    : L("To stop it for good, run: \(command)"))
        }
        if entries.count > legacyPlistRowCap {
            rows.append(DoctorRow(
                id: "automation.legacy_plist.more", severity: .warn,
                title: L("Old LaunchAgent plist"),
                detail: L("More old plists are in ~/Library/LaunchAgents than are listed here: \(entries.count - legacyPlistRowCap)."),
                hint: nil))
        }
        return rows
    }

    /// The unbundled preferences domain the CLI read before 2.11 (`jamf-reports`, not the app's
    /// bundle ID), so a custom root set in the app was never seen by it (R13).
    static let legacyCLIPreferencesURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/jamf-reports.plist")

    /// The `workspacesRootPath` that domain holds: one bounded read, an absolute path or nil.
    static func legacyCLIRoot(preferences: URL) -> URL? {
        guard let data = try? BoundedFile.read(
                preferences, limit: BoundedFile.documentLimit, followSymlinks: false),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let raw = plist[WorkspaceRootStore.defaultsKey] as? String else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    /// Count text for a listing cut at `legacyListingCap`: "500+" says it can only under-count.
    private static func listed(_ count: Int, _ read: Int) -> String {
        read > legacyListingCap ? "\(legacyListingCap)+" : "\(count)"
    }

    private static func dayText(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }

    private static func isRealFolder(_ url: URL) -> Bool {
        guard !FileManager.isLink(url) else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func isRealFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            && !FileManager.isLink(url)
    }
}
