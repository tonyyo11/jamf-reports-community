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
            + legacyPlistRows(
                agentsDir: LaunchAgentService.agentsDir, records: ScheduleStore().readLogged(),
                itemOn: LoginItemsCall.run { SMAppServiceRegistrar().status }?.isRunning == true)
    }

    /// R2: backups that hold a Jamf Pro part, in a workspace on shared storage, while the
    /// operator has not allowed that. Counts and the newest date only; the app never moves a
    /// backup it cannot prove it wrote. None while config.yaml cannot be read: the workspace is
    /// only treated as shared then, and the unreadable-file row already says what to repair.
    static func proBackupResidueRows(
        backupsDir: URL?, choice: ProBackup.SyncedStorageChoice?
    ) -> [DoctorRow] {
        guard let backupsDir, let choice, choice.setting != .allowed,
              choice.setting != .configUnreadable,
              let entries = FileManager.snapshotFolderEntries(
                in: backupsDir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        var count = 0
        var unreadable = 0
        var newest: Date?
        for url in entries.prefix(legacyListingCap) where isRealFolder(url) {
            guard let data = try? BoundedFile.read(
                    url.appendingPathComponent("manifest.json"),
                    limit: BoundedFile.documentLimit, followSymlinks: false),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                unreadable += 1
                continue
            }
            // No Jamf Pro result means a backup from before 2.11, which holds Jamf Pro files.
            if BackupProductResult.pro(inManifest: manifest)?.leavesNoJamfProBackup == true {
                continue
            }
            count += 1
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let date, date > (newest ?? .distantPast), !BackupMaintenance.isDatedAhead(date) {
                newest = date
            }
        }
        guard count > 0 || unreadable > 0 else { return [] }
        let place = ConfigSchema.displayText(choice.screenPlace)
        return [DoctorRow(
            id: "backup.pro_on_shared_storage", severity: .warn,
            title: L("Jamf Pro backups on shared storage"),
            detail: L("Backups with Jamf Pro configuration: \(listed(count, entries.count)), newest \(newest.map(dayText) ?? "unknown"). This workspace is \(place).")
                + (unreadable > 0 ? " " + L("Backups that could not be read: \(unreadable).") : ""),
            hint: L("A Jamf Pro backup can hold LDAP, SMTP and API-client secrets. From jamf-cli 1.40 it also holds the action log, with names. If your organization's storage policy does not allow that here, move the backups off the shared folder yourself; the app never moves or deletes them."))]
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
    static func legacyPlistRows(
        agentsDir: URL, records: [ScheduleRecord]? = [], itemOn: Bool = true
    ) -> [DoctorRow] {
        // One listing, one parse per file from its own URL. A link or non-regular file is listed
        // but never parsed and gets no command.
        let prefix = "\(LaunchAgentWriter.labelPrefix)."
        let listed = (FileManager.snapshotFolderEntries(
            in: agentsDir, includingPropertiesForKeys: nil) ?? [])
            .filter { $0.pathExtension == "plist" && $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let truncated = listed.count > legacyListingCap
        let tick = "\(AutomationHealth.tickerLabel).plist"
        var entries: [(file: String, reason: String, refused: Bool, plain: Bool)] = []
        // Files the app does not run at the same times: removing one loses those times.
        var timedOtherwise: Set<String> = []
        // Files that may be all that runs while the background item is off: no command then.
        var heldByItem: Set<String> = []
        let itemOff = L("""
            the app's background item is off, so this file may be the only thing that runs it
            """)
        for url in listed.prefix(legacyListingCap) where url.lastPathComponent != tick {
            let file = url.lastPathComponent
            guard isRealFile(url) else {
                entries.append((file, L("it is not a plain file"), false, false))
                continue
            }
            guard let schedule = LaunchAgentService.parse(url), let label = schedule.launchAgentLabel
            else {
                if !itemOn { heldByItem.insert(file) }
                entries.append((file, L("it could not be read, so the app cannot import it"), true, true))
                continue
            }
            if label == AutomationHealth.tickerLabel { continue }
            let plan = ScheduleImport.plan(installed: [schedule], unparseable: [])
            if let why = plan.refused.first?.reason {
                if !itemOn { heldByItem.insert(file) }
                entries.append((file, L("it was not imported because \(why)"), true, true))
            } else if !plan.managedLabels.isEmpty {
                if !itemOn { heldByItem.insert(file) }
                entries.append((
                    file, itemOn
                        ? L("it is a reserved automation label that the app now runs itself")
                        : itemOff,
                    false, true))
            } else {
                let bytes = try? BoundedFile.read(
                    url, limit: BoundedFile.documentLimit, followSymlinks: false, inside: agentsDir)
                // The record says when the app runs it now; the file only what it was.
                let record = records?.first { $0.label == label }
                let time = record?.schedule ?? schedule.schedule
                if bytes.map({ LegacyResidueCleanup.runsAt(time, $0) }) != true {
                    timedOtherwise.insert(file)
                }
                let unread = (try? LaunchAgentWriter.calendarIntervals(for: time)) == nil
                let reason: String
                var rebuild = false
                if records == nil {
                    if !itemOn { heldByItem.insert(file) }
                    // Nothing is known about what the app runs, so the file's times may be all.
                    timedOtherwise.insert(file)
                    reason = L("the app cannot read its schedule list, so this file may be the only thing that runs it")
                } else if record == nil {
                    // Deleted in the app, or a file that arrived after the import.
                    rebuild = true
                    if !itemOn { heldByItem.insert(file) }
                    reason = L("""
                        the app has no schedule for this file, so it may be the only thing that runs it
                        """)
                } else if record?.enabled == false {
                    reason = L("this schedule is off in the app, but launchd may still load this file and run it")
                } else if !itemOn {
                    heldByItem.insert(file)
                    reason = itemOff
                } else if unread {
                    reason = L("the app cannot read this schedule's time, so this file may be the only thing that runs it on schedule")
                } else {
                    reason = L("its schedule was imported, and launchd may still load this file, so the schedule could run twice")
                }
                entries.append((file, reason, rebuild, true))
            }
        }
        var rows = entries.prefix(legacyPlistRowCap).enumerated().map { index, entry in
            // A name with control characters could hide text in a copied line: no command then.
            let copyable = entry.plain && !ConfigSchema.hasHiddenCharacters(entry.file)
            let hint: String?
            if heldByItem.contains(entry.file) {
                hint = ScheduleConsolidation.retireBlockedReason(.notRegistered)
            } else if copyable {
                let path = ProfileName.shellWord(agentsDir.appendingPathComponent(entry.file).path)
                let command = "launchctl bootout gui/$UID \(path); mv \(path) ~/.Trash/"
                if entry.refused {
                    hint = L("Rebuild the schedule in the app first if you still need it. Then run: \(command)")
                } else if timedOtherwise.contains(entry.file) {
                    hint = L("Note the times in it before you remove it, and check that the schedule in the app has them. Then run: \(command)")
                } else {
                    hint = L("To stop it for good, run: \(command)")
                }
            } else {
                hint = L("Check this file in ~/Library/LaunchAgents and remove it yourself; its name is not safe to copy into a command.")
            }
            return DoctorRow(
                id: "automation.legacy_plist.\(index + 1)", severity: .warn,
                title: L("Old LaunchAgent plist"),
                detail: L("\(ConfigSchema.displayText(entry.file)) is still in ~/Library/LaunchAgents: \(entry.reason)."),
                hint: hint)
        }
        if entries.count > legacyPlistRowCap || truncated {
            let rest = "\(entries.count - legacyPlistRowCap)" + (truncated ? "+" : "")
            rows.append(DoctorRow(
                id: "automation.legacy_plist.more", severity: .warn,
                title: L("Old LaunchAgent plist"),
                detail: L("More old plists are in ~/Library/LaunchAgents than are listed here: \(rest)."),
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
        guard path.hasPrefix("/") else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        return WorkspacePaths.isSensitiveAbsolutePath(root, workspaceRoot: true) ? nil : root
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
