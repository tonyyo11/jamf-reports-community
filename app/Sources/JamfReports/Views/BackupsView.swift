import SwiftUI
import AppKit

struct BackupsView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var bridge = CLIBridge()
    /// What demo mode lists.
    var demoBackups = DemoData.backups
    /// For a preview; demo mode has no folder that cannot be used.
    var demoFolderProblem: BackupLibrary.FolderProblem?
    @State private var backups: [BackupRecord] = []
    /// The folder is there and cannot be used, so an empty list does not mean "no backups".
    @State private var folderProblem: BackupLibrary.FolderProblem?
    /// The `dataSource` `backups` was listed for; the list and its Delete and Diff wait for it.
    @State private var loadedSource: String?
    @State private var selectedBackups = Set<BackupRecord.ID>()
    /// The table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is its default.
    @AppStorage("tableSort.backups") private var sortRaw = ""
    @State private var backupLabel = ""
    @State private var backupOutput: [CLIBridge.LogLine] = []
    /// The workspace the run behind `backupOutput` and `backupReading` was started for; the log
    /// card describes that run only while it is the live workspace.
    @State private var runProfile: String?
    @State private var diffOutput: [CLIBridge.LogLine] = []
    @State private var diffGroups: [BackupDiffModel.Group] = []
    @State private var diffHeadline = ""
    @State private var diffRawText = ""
    @State private var diffParseFailed = false
    @State private var diffMode: DiffMode = .summary
    @State private var backupReading: BackupRunReading?
    @State private var diffExitCode: Int32?
    @State private var diffIncludesProtect = false
    @State private var isRunningBackup = false
    /// A finished run whose list and error are still coming: the banners are said after.
    @State private var isSettlingBackup = false
    @State private var isRunningDiff = false
    @State private var showingDiff = false
    /// The latest failure, shown while the profile it was made for is live.
    @State private var errorNote: ProfileSaveNote?
    @State private var pendingDelete: BackupRecord?
    @State private var showDeleteConfirm = false
    /// Set when Protect is connected and the backups folder is on storage other Macs reach.
    @State private var syncedChoice: ProtectBackup.SyncedStorageChoice?
    @State private var proChoice: ProBackup.SyncedStorageChoice?

    private var backupsDirectory: URL? {
        ProfileService.workspaceURL(for: workspace.profile)?
            .appendingPathComponent("backups", isDirectory: true)
    }

    /// The header's folder. Demo mode names the demo workspace, not this Mac's
    /// configured root, which may be a synced team folder.
    private var backupsFolderDisplayPath: String {
        workspace.demoMode
            ? DemoData.workspaceDisplayPath(profile: DemoData.org.profile, subpath: "backups")
                + "/"
            : WorkspaceRootStore.displayPath(profile: workspace.profile, subpath: "backups") + "/"
    }

    private static var demoRevealHelp: String {
        L("Demo backups are not on disk. Revealing them needs a live profile.")
    }

    // Demo backups are not on disk, and the demo profile's folder could be a
    // real workspace's: nothing below opens, runs or deletes in demo mode.

    private func revealBackupsFolder() {
        guard !workspace.demoMode, let backupsDirectory else { return }
        SystemActions.openFolder(backupsDirectory)
    }

    private func reveal(_ backup: BackupRecord) {
        guard !workspace.demoMode else { return }
        SystemActions.reveal(backup.url)
    }

    private var latestBackup: BackupRecord? { BackupRecord.latest(of: backups) }

    private var diffTarget: BackupRecord? { BackupRecord.diffTarget(of: backups) }

    private var selectionIncludesEmptyBackup: Bool {
        backups.contains { selectedBackups.contains($0.id) && $0.isEmpty }
    }

    /// `pro diff` cannot read a backup without a Jamf Pro part (failed, skipped or Jamf School).
    private var selectionLacksJamfPro: Bool {
        backups.contains { selectedBackups.contains($0.id) && $0.lacksJamfPro }
    }

    private var diffSelectionHint: String {
        switch selectedBackups.count {
        case 0: L("Command-click to select multiple")
        case 1: L("Select 1 more to diff")
        case 2:
            selectionIncludesEmptyBackup ? L("An empty backup cannot be diffed")
                : selectionLacksJamfPro ? L("A backup without Jamf Pro cannot be diffed")
                : L("Ready to diff")
        default: L("Select exactly 2 to diff")
        }
    }

    private func diffLatestHelp(for backup: BackupRecord) -> String {
        if workspace.demoMode { return DemoData.liveOnlyHelp }
        if backup.isEmpty { return L("This backup has no files, so there is nothing to compare.") }
        if backup.noJamfPro {
            return L("Diff compares Jamf Pro backups; this backup holds Jamf Protect only.")
        }
        if diffTarget?.id == backup.id { return L("This is the latest backup with files.") }
        return L("Compare this backup with the latest one that has files.")
    }

    private var runIsHere: Bool { runProfile == workspace.profile }

    private var shouldShowBackupLogBody: Bool {
        runIsHere && (isRunningBackup || !backupOutput.isEmpty || backupReading != nil)
    }

    var body: some View {
        PageScaffold(spacing: 16) {
            header
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("backups"))
            } else {
                summary
            }
            errorBanner
            protectBanner
            if loadedSource == dataSource { backupsTable }
            logCard
        }
        .onChange(of: banners, initial: true) { old, new in
            guard let line = Self.bannerAnnouncement(old: old, new: new) else { return }
            AccessibilityNotification.Announcement(line).post()
        }
        .sheet(isPresented: $showingDiff) {
            diffSheet
        }
        .confirmationDialog(
            "Delete \"\(pendingDelete?.name ?? "")\"?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Backup", role: .destructive) {
                if let b = pendingDelete { Task { await deleteBackup(b) } }
            }
        } message: {
            Text("This cannot be undone.")
        }
        .task(id: dataSource) {
            // The previous workspace's switches and backups must not show (or write) for this one.
            syncedChoice = nil
            proChoice = nil
            if loadedSource != dataSource {
                loadedSource = nil
                backups = []
                folderProblem = nil
                selectedBackups = []
            }
            // Sweep abandoned .tmp-* staging dirs (interrupted backups) before
            // listing — production accumulated one that was months old.
            if !workspace.demoMode {
                // Probes the volume and decodes config.yaml, which can block on a network mount.
                let profile = workspace.profile
                let removed = await Task.detached(priority: .utility) {
                    BackupMaintenance.cleanStaleTempDirs(profile: profile)
                }.value
                if !removed.isEmpty {
                    workspace.toast = Toast(
                        message: (removed.count == 1 ? L("Removed \(removed.count) abandoned backup staging folder") : L("Removed \(removed.count) abandoned backup staging folders")),
                        style: .success
                    )
                }
            }
            await reload()
            await refreshSyncedChoice()
        }
    }

    private var header: some View {
        PageHeader(
            kicker: L("Configuration Backups"),
            title: loadedSource == dataSource && folderProblem == nil
                ? (backups.count == 1 ? L("\(backups.count) backup") : L("\(backups.count) backups")) : L("Backups"),
            subtitle: backupsFolderDisplayPath,
            wrapsTrailing: true
        ) {
            WrappingRow {
                backupLabelField
                PNPButton(title: L("Reveal in Finder"), icon: "folder") {
                    revealBackupsFolder()
                }
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? Self.demoRevealHelp
                      : L("Open the backups directory for this workspace in Finder."))
                Mono(
                    text: diffSelectionHint,
                    size: 10.5,
                    color: selectedBackups.count == 2 && !selectionIncludesEmptyBackup
                        && !selectionLacksJamfPro
                        ? Theme.Colors.ok : Theme.Text.tertiary(contrast)
                )
                PNPButton(
                    title: isRunningDiff ? L("Diffing...") : L("Diff Selected"),
                    icon: "arrow.left.arrow.right",
                    style: .neutral
                ) {
                    diffSelected()
                }
                .disabled(
                    workspace.demoMode || isRunningBackup || isRunningDiff
                        || loadedSource != dataSource
                        || selectedBackups.count != 2 || selectionIncludesEmptyBackup
                        || selectionLacksJamfPro)
                .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
                PNPButton(
                    title: isRunningBackup ? L("Backing Up...") : L("New Backup"),
                    icon: "externaldrive.badge.plus",
                    style: .gold
                ) {
                    runBackup()
                }
                // With the workspaces folder away, a backup would make a new one in its place.
                .disabled(
                    workspace.demoMode || isRunningBackup || isRunningDiff
                        || folderProblem == .away)
                .help(workspace.demoMode ? DemoData.liveOnlyHelp
                    : folderProblem == .away ? L("The backups folder is not available") : "")
            }
        }
    }

    private var backupLabelField: some View {
        HStack(spacing: 8) {
            Image(systemName: "tag")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .accessibilityHidden(true)
            TextField("Label", text: $backupLabel)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(Theme.Text.primary)
        }
        .padding(.horizontal, 10)
        .frame(width: 160, height: 30)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius)
                .strokeBorder(Theme.Colors.fieldBorder, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let line = errorNote?.line(for: workspace.profile) {
            // No "Open Run History": it has no record of what is done on this screen, a backup, a
            // diff, a delete or a choice.
            InlineBanner(icon: "exclamationmark.triangle.fill", tone: .warn) {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
            }
        }
    }

    /// What the latest backup did about Jamf Protect; absent for a workspace without it. On
    /// synced storage the storage banner says why Protect was skipped, so the summary does not.
    @ViewBuilder
    private var protectBanner: some View {
        if syncedChoice != nil || proChoice != nil { syncedStorageBanner }
        if let latest = latestBackup, let note = proNoteShown {
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                action: latest.isInRunHistory ? runHistoryAction : nil
            ) {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
            }
        }
        if let protect = latestBackup?.protect, !isSyncedStorageSkip(protect) {
            InlineBanner(
                icon: protect.isIncomplete ? "exclamationmark.triangle.fill" : "shield",
                tone: protect.isIncomplete ? .warn : .info,
                action: latestBackup?.hasProtectErrorInRunHistory == true ? runHistoryAction : nil
            ) {
                Text(protect.protectSummary)
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
            }
        }
    }

    /// What the Pro part of the latest backup did not do, when its banner shows.
    private var proNoteShown: String? {
        guard let latest = latestBackup, latest.proFailed || proChoice == nil else { return nil }
        return latest.missingProNote
    }

    /// What the backup banners show, and whether a run is still changing it.
    struct Banners: Equatable {
        var errorID: UUID?
        var error: String?
        var notes: String
        var running = false
    }

    /// The one line to post for a change in the banners, or nil for none: separate posts cut
    /// each other off. A cleared error is not news, and a run is said when it has finished.
    nonisolated static func bannerAnnouncement(old: Banners, new: Banners) -> String? {
        guard !new.running else { return nil }
        let first = old == new
        let newError = new.error != nil
            && (first || old.running || old.errorID != new.errorID || old.error != new.error)
        let newNotes = !new.notes.isEmpty && (first || old.running || old.notes != new.notes)
        guard newError || newNotes else { return nil }
        return [new.error, new.notes.isEmpty ? nil : new.notes]
            .compactMap { $0 }.joined(separator: " ")
    }

    nonisolated static func problemNotes(
        proNote: String?, protect: BackupProductResult?
    ) -> String {
        let problem = protect?.isIncomplete == true ? protect?.protectSummary : nil
        return [proNote, problem].compactMap { $0 }.joined(separator: " ")
    }

    private var banners: Banners {
        let protect = latestBackup?.protect.flatMap { isSyncedStorageSkip($0) ? nil : $0 }
        return Banners(
            errorID: errorNote?.id, error: errorNote?.line(for: workspace.profile),
            notes: Self.problemNotes(proNote: proNoteShown, protect: protect),
            running: isRunningBackup || isSettlingBackup)
    }

    /// The banners that say Run History has the reason or the error.
    private var runHistoryAction: InlineBannerAction {
        InlineBannerAction(label: L("Open Run History"), icon: "clock.arrow.circlepath") {
            NotificationCenter.default.post(
                name: .navigateToTab, object: nil, userInfo: ["tab": Tab.runs.rawValue])
        }
    }

    private func isSyncedStorageSkip(_ protect: BackupProductResult) -> Bool {
        guard let syncedChoice, let reason = protect.reason else { return false }
        return reason == ProtectBackup.syncedStorageReason(place: syncedChoice.place)
    }

    private var syncedStorageBanner: some View {
        let allAllowed = (proChoice.map { $0.setting == .allowed } ?? true)
            && (syncedChoice?.allowed ?? true)
        return InlineBanner(icon: "lock.shield", tone: allAllowed ? .info : .warn) {
            VStack(alignment: .leading, spacing: 8) {
                if let proChoice { proChoiceSection(proChoice) }
                if let syncedChoice { protectChoiceSection(syncedChoice) }
                Text("Your organization's storage and access policy decides whether this folder may hold them.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private func proChoiceSection(_ choice: ProBackup.SyncedStorageChoice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(proChoiceText(choice))
                .font(.footnote)
                .foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // An unreadable config.yaml leaves nothing to write the switch into.
            if choice.setting != .configUnreadable {
                choiceToggle(
                    L("Back up Jamf Pro in this folder"), isOn: choice.setting == .allowed,
                    key: .proBackupOnSyncedStorage, choice: .pro)
            }
        }
    }

    private func proChoiceText(_ choice: ProBackup.SyncedStorageChoice) -> String {
        let secrets = L("A Jamf Pro backup contains LDAP, SMTP and API-client configuration and scripts that can hold secrets. From jamf-cli 1.40 it also holds the action log, with names.")
        switch choice.setting {
        case .allowed:
            return L("Jamf Pro is backed up in this folder, which is \(choice.screenPlace). \(secrets)")
        case .declined:
            return L("Jamf Pro is not backed up: this workspace is \(choice.screenPlace). \(secrets)")
        case .awaitingConfirmation:
            return L("Jamf Pro backups are turned on in config.yaml but wait for confirmation on this Mac, so they are skipped for now. Turn the switch on here to confirm. \(secrets)")
        case .configUnreadable:
            return L("config.yaml could not be read; Jamf Pro is not backed up here (\(choice.screenPlace)). Fix the file in Config Doctor, then choose.")
        case .notChosen:
            return L("Choose whether Jamf Pro is backed up in this folder, which is \(choice.screenPlace). \(secrets) Where a backup schedule already ran here, up to \(BackupMaintenance.graceRunsBeforeAsking) scheduled or command-line backups still include Jamf Pro while you decide. After that, backups skip Jamf Pro and read as Partial. A new workspace asks before its first backup.")
        }
    }

    private func protectChoiceSection(_ choice: ProtectBackup.SyncedStorageChoice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(choice.allowed
                 ? "Jamf Protect is backed up in this folder, which is \(choice.screenPlace). Its backups contain action configurations with request headers and data-forwarding settings."
                 : "Jamf Protect is not backed up: this workspace is \(choice.screenPlace), and a Protect backup contains action configurations with request headers and data-forwarding settings.")
                .font(.footnote)
                .foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            choiceToggle(
                L("Back up Jamf Protect in this folder"), isOn: choice.allowed,
                key: .protectBackupOnSyncedStorage, choice: .protect)
        }
    }

    private func choiceToggle(
        _ title: String, isOn: Bool, key: SharedConfigPin.Key,
        choice: BackupChoiceConfigWriter.Choice
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { isOn }, set: { setBackupChoice(choice, on: $0) }))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.footnote)
            .disabled(workspace.demoMode)
            .help(workspace.demoMode ? DemoData.liveOnlyHelp : key.rawValue)
    }

    private func setBackupChoice(_ choice: BackupChoiceConfigWriter.Choice, on: Bool) {
        guard !workspace.demoMode else { return }
        if let failure = Self.saveBackupChoice(choice, on: on, profile: workspace.profile) {
            errorNote = failure
        }
        Task {
            await refreshSyncedChoice()
            // The save cleared the attention item its choice settles; redraw the banner now.
            await workspace.refreshDataFreshness()
        }
    }

    /// Off the main actor: it decodes config.yaml and probes the volume.
    private func refreshSyncedChoice() async {
        guard !workspace.demoMode else { syncedChoice = nil; proChoice = nil; return }
        let profile = workspace.profile
        let choices = await Task.detached(priority: .utility) {
            let read = ProBackup.readConfig(profile: profile)
            return (ProtectBackup.syncedStorageChoice(profile: profile, config: read.config),
                    ProBackup.syncedStorageChoice(
                        profile: profile, config: read.config, decodeFailure: read.failure))
        }.value
        guard profile == workspace.profile else { return }
        syncedChoice = choices.0
        proChoice = choices.1
    }

    private var sort: Binding<[TableSort<BackupRecord>]> {
        TableSort.binding(raw: $sortRaw, default: Self.defaultSort, columns: Self.sortColumns)
    }

    /// The table reads this copy. `backups` keeps the library's order, newest first, which
    /// "latest", Diff and the totals read.
    private var sortedBackups: [BackupRecord] {
        AppLogger.signpost("table-sort") {
            TableSort.sorted(backups, by: sort.wrappedValue.first, value: Self.sortValue)
        }
    }

    /// The first click sorts in `order`: dates, counts and sizes open largest first.
    private func token(
        _ column: Column, order: SortOrder = .forward
    ) -> TableSort<BackupRecord> {
        TableSort(column: column.rawValue, order: order)
    }

    private var backupsTable: some View {
        Card(padding: 0) {
            if backups.isEmpty {
                emptyState
            } else {
                // Headers keep room for the sort chevron beside their title.
                let files = PageTableMetrics.headerFit(
                    L("Files"), min: 36, ideal: 44, max: 70, sortable: true)
                let size = PageTableMetrics.headerFit(
                    L("Size"), min: 56, ideal: 64, max: 90, sortable: true)
                Table(sortedBackups, selection: $selectedBackups, sortOrder: sort) {
                    TableColumn("Backup", sortUsing: token(.backup)) { backup in
                        BackupNameCell(backup: backup, notes: backup.rowNotes)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(backup.accessibilityLabel)
                    }
                    .width(min: 100, ideal: 138)
                    TableColumn("Created", sortUsing: token(.created, order: .reverse)) { backup in
                        Mono(text: backup.createdLabel)
                    }
                    .width(
                        min: FileDisplay.shortDateColumnWidth,
                        ideal: FileDisplay.shortDateColumnWidth, max: 170)
                    TableColumn("Files", sortUsing: token(.files, order: .reverse)) { backup in
                        Mono(text: "\(backup.fileCount)")
                    }
                    .width(min: files.min, ideal: files.ideal, max: files.max)
                    TableColumn("Size", sortUsing: token(.size, order: .reverse)) { backup in
                        Mono(text: backup.sizeLabel)
                    }
                    .width(min: size.min, ideal: size.ideal, max: size.max)
                    // Full buttons while the column has room, icons alone below that, so no
                    // action is cut off at a narrow window.
                    TableColumn("") { backup in
                        ViewThatFits(in: .horizontal) {
                            backupActions(backup, iconOnly: false)
                            backupActions(backup, iconOnly: true)
                        }
                        .contextMenu {
                            Button("Reveal in Finder") { reveal(backup) }
                                .disabled(workspace.demoMode)
                            Divider()
                            // Disabled like the row's Delete button: a demo
                            // backup's delete must never reach a real folder.
                            Button("Delete…", role: .destructive) {
                                pendingDelete = backup
                                showDeleteConfirm = true
                            }
                            .disabled(workspace.demoMode || isRunningBackup)
                        }
                    }
                    .width(min: 112, ideal: 120, max: 320)
                }
                .pageTableHeight(
                    rows: backups.count, rowHeight: PageTableMetrics.backupRowHeight,
                    columns: [160, 120, files.ideal, size.ideal, 120])
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func backupActions(_ backup: BackupRecord, iconOnly: Bool) -> some View {
        HStack(spacing: 6) {
            PNPButton(title: L("Reveal"), icon: "folder", size: .sm, iconOnly: iconOnly) {
                reveal(backup)
            }
            .disabled(workspace.demoMode)
            .help(workspace.demoMode ? Self.demoRevealHelp : (iconOnly ? L("Reveal") : ""))
            PNPButton(
                title: L("Diff Latest"), icon: "arrow.left.arrow.right", size: .sm,
                iconOnly: iconOnly
            ) {
                diff(backup, against: diffTarget)
            }
            .disabled(
                workspace.demoMode || isRunningDiff
                    || !BackupRecord.canDiff(backup, against: diffTarget))
            .help(diffLatestHelp(for: backup))
            PNPButton(
                title: L("Delete"), icon: "trash", style: .danger, size: .sm, iconOnly: iconOnly
            ) {
                pendingDelete = backup
                showDeleteConfirm = true
            }
            .disabled(workspace.demoMode || isRunningBackup)
            .help(workspace.demoMode ? DemoData.liveOnlyHelp : L("Delete this backup"))
            .accessibilityHint("Shows a confirmation dialog to delete this backup")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch folderProblem {
        case .unusable:
            noList(L("The backups folder cannot be read"), BackupLibrary.folderUnusableText)
        case .away:
            noList(
                L("The backups folder is not available"),
                L("Its backups are listed here again when this Mac can reach it."))
        case nil:
            noBackupsYet
        }
    }

    private func noList(_ title: String, _ message: String) -> some View {
        EmptyStateView(
            systemImage: "externaldrive.badge.exclamationmark", title: title, message: message,
            // Nothing tells the screen that the folder is back.
            primaryAction: EmptyStateAction(label: L("Refresh"), icon: "arrow.clockwise") {
                Task { await reload() }
            })
            .frame(maxWidth: .infinity, minHeight: 360)
            .padding(20)
    }

    private var noBackupsYet: some View {
        EmptyStateView(
            systemImage: "externaldrive",
            title: L("No backups yet"),
            message: L("Backups are created by scheduled or manual backup runs. Create a restore point before making config changes."),
            primaryAction: EmptyStateAction(
                label: L("New Backup"),
                icon: "externaldrive.badge.plus"
            ) { runBackup() }
        )
        .disabled(workspace.demoMode || isRunningBackup)
        .frame(maxWidth: .infinity, minHeight: 360)
        .padding(20)
    }

    private var summary: some View {
        EqualHeightTileGrid(minTileWidth: 200) {
            // A folder that cannot be read holds an unknown number, not none.
            StatTile(label: L("Backups"), value: folderProblem == nil ? "\(backups.count)" : "—",
                     sub: L("Configuration snapshots"), fillsHeight: true)
            StatTile(label: L("Disk used"),
                     value: folderProblem == nil ? FileDisplay.size(totalBytes) : "—",
                     sub: L("JSON backup files"), fillsHeight: true)
            StatTile(
                label: L("Latest"),
                value: latestBackup.map { FileDisplay.day($0.created) }
                    ?? (folderProblem == nil ? L("None") : "—"),
                sub: latestBackup?.name
                    ?? (folderProblem != nil ? L("Folder cannot be read")
                        : backups.isEmpty ? L("No backup") : L("No finished, current backup")),
                fillsHeight: true,
                action: latestBackup.map { latest in { selectedBackups = [latest.id] } },
                actionHint: L("Selects the latest backup in the list"))
            StatTile(label: L("Selected"), value: "\(selectedBackups.count)",
                     sub: L("Choose two to diff"), fillsHeight: true)
        }
    }

    private var totalBytes: Int64 {
        backups.reduce(Int64(0)) { BackupSpace.sum($0, $1.sizeBytes) }
    }

    private var logCard: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .foregroundStyle(Theme.Colors.gold)
                        .accessibilityHidden(true)
                    Mono(
                        text: isRunningBackup && runIsHere
                            ? L("Backup running") : L("Backup output"),
                        color: Theme.Text.secondary)
                    if !shouldShowBackupLogBody {
                        Mono(text: L("No output yet."), size: 10.5)
                    }
                    Spacer()
                    if runIsHere, let backupReading {
                        BackupRunPill(reading: backupReading)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                if shouldShowBackupLogBody {
                    Divider().background(Theme.Hairline.strong)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(backupOutput) { line in
                            Text(line.text)
                                .font(Theme.Fonts.mono(11.5))
                                .foregroundStyle(color(for: line.level))
                        }
                    }
                    .padding(14)
                }
            }
            .background(Theme.Colors.codeBG)
        }
    }

    private var diffSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SectionHeader(title: L("Backup Diff"))
                Spacer()
                if let diffExitCode {
                    Pill(text: L("EXIT \(diffExitCode)"), tone: diffExitCode == 0 ? .teal : .danger)
                }
                PNPButton(title: L("Copy"), icon: "doc.on.doc", size: .sm) {
                    copyDiffToPasteboard()
                }
                .disabled(diffOutput.isEmpty)
                .accessibilityLabel("Copy the whole diff to the clipboard")
                PNPButton(title: L("Done"), size: .sm) {
                    showingDiff = false
                }
                .keyboardShortcut(.cancelAction)
            }
            if diffIncludesProtect {
                Text("Jamf Protect is not compared: this diff covers Jamf Pro objects only.")
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            if !diffParseFailed && !diffGroups.isEmpty {
                HStack(spacing: 10) {
                    Text(diffHeadline)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.Text.secondary)
                    Spacer()
                    SegmentedControl(
                        selection: $diffMode,
                        options: [(DiffMode.summary, L("Summary"), nil), (DiffMode.raw, L("Raw"), nil)]
                    )
                }
            }
            if !diffRawText.isEmpty {
                Self.sharingCaution(
                    Text("The Summary and the Copy button hide the common forms of passwords and keys; Raw shows them. Read a copy before you share it."))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    if isRunningDiff && diffGroups.isEmpty && diffRawText.isEmpty {
                        Text("Running diff\u{2026}")
                            .font(Theme.Fonts.mono(11.5))
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else if diffMode == .summary && !diffParseFailed {
                        diffSummaryBody
                    } else {
                        diffRawBody
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Selection belongs on the container: a per-Text modifier scopes
                // each drag to one line, which is why select-all never worked.
                .textSelection(.enabled)
            }
            .background(Theme.Colors.codeBG, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(22)
        .frame(width: 760, height: 520)
        .background(Theme.Surface.base)
    }

    private enum DiffMode: Hashable { case summary, raw }

    nonisolated static func diffAnnouncement(
        parseFailed: Bool, noDifferences: Bool, headline: String
    ) -> String {
        if parseFailed {
            return L("Could not read this as a structured diff \u{2014} showing raw output.")
        }
        return noDifferences ? L("No differences between these backups.") : headline
    }

    @ViewBuilder
    private var diffSummaryBody: some View {
        if diffGroups.isEmpty {
            Text("No differences between these backups.")
                .font(Theme.Fonts.mono(11.5))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .padding(8)
        } else {
            ForEach(diffGroups) { group in
                DiffGroupView(group: group)
            }
        }
    }

    @ViewBuilder
    private var diffRawBody: some View {
        if diffRawText.isEmpty {
            ForEach(diffOutput) { line in
                DiffLineView(text: line.text, fallbackColor: color(for: line.level))
            }
        } else {
            if diffParseFailed {
                Text("Could not read this as a structured diff \u{2014} showing raw output.")
                    .font(Theme.Fonts.mono(11.5))
                    .foregroundStyle(Theme.Colors.warn)
                    .padding(.horizontal, 6)
            }
            if !diffParseFailed {
                // The quotes inside new_value are jamf-cli's: it sends each changed field as
                // a JSON string. Raw shows its output as received.
                Text("jamf-cli sends each changed field as a JSON string, so quotes inside it show escaped. Raw is its output unchanged.")
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(.horizontal, 6)
            }
            Text(diffRawText)
                .font(Theme.Fonts.mono(11.5))
                .foregroundStyle(Theme.Text.secondary)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Decode the captured payload into the collapsed view. A payload that
    /// isn't the expected JSON array falls back to Raw rather than rendering an
    /// empty summary, which would read as "no differences".
    private func applyDiffPayload(_ payload: Data) {
        diffRawText = String(decoding: payload, as: UTF8.self)
        guard let items = BackupDiffModel.parse(payload) else {
            diffParseFailed = true
            diffGroups = []
            diffHeadline = ""
            diffMode = .raw
            return
        }
        diffParseFailed = false
        diffGroups = BackupDiffModel.group(items)
        diffHeadline = BackupDiffModel.headline(items)
        diffMode = .summary
    }

    /// Copies whatever the operator is looking at: the collapsed summary is what goes in a
    /// ticket, the raw payload is what goes to a script. Both leave with credential-shaped
    /// values masked, since the pasteboard can sync to other devices; the raw view itself
    /// stays selectable for a deliberate copy of the payload as received.
    private func copyDiffToPasteboard() {
        let (text, listed) = BackupDiffModel.copyText(
            summary: diffMode == .summary && !diffParseFailed, groups: diffGroups,
            raw: diffRawText, profile: workspace.profile)
        SystemActions.copyToClipboard(text)
        SystemActions.warnOfSharingGap(isListed: listed)
    }

    /// The failure a save of a backup choice leaves, for the profile it was made for; nil when
    /// it saved.
    static func saveBackupChoice(
        _ choice: BackupChoiceConfigWriter.Choice, on: Bool, profile: String
    ) -> ProfileSaveNote? {
        do {
            try BackupChoiceConfigWriter.save(choice, on: on, profile: profile)
            return nil
        } catch {
            return ProfileSaveNote(
                profile: profile,
                line: L("Couldn't save the backup setting: \(error.localizedDescription)"))
        }
    }

    /// Why a typed label is refused, nil when it is not: the clean-up would take the backup for a
    /// scheduled one.
    nonisolated static func labelRefusal(_ label: String) -> String? {
        BackupMaintenance.isScheduledLabel(label.trimmingCharacters(in: .whitespacesAndNewlines))
            ? L("A label cannot begin with \"scheduled-\": the clean-up of old scheduled backups would delete this backup too. Type another label.")
            : nil
    }

    /// The line above the diff: a caution, so it has a mark and is not drawn like a note.
    fileprivate static func sharingCaution(_ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Theme.Colors.warn)
                .accessibilityHidden(true)
            text
                .font(.callout)
                .foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func runBackup() {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
        let label = backupLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if let refusal = Self.labelRefusal(label) {
            errorNote = ProfileSaveNote(profile: profile, line: refusal)
            return
        }
        backupOutput.removeAll()
        backupReading = nil
        runProfile = profile
        // Another workspace's failure, not shown here, is not this run's to clear.
        if errorNote?.profile == profile { errorNote = nil }
        isRunningBackup = true
        let honesty = CollectHonestyWatcher()
        Task {
            let run: CLIBridge.BackupRun
            do {
                run = try await bridge.backupRun(
                    profile: profile, label: label.isEmpty ? nil : label
                ) { line in
                    honesty.observe(line.text)
                    Task { @MainActor in backupOutput.append(line) }
                }
            } catch {
                backupReading = .exit(-1)
                isRunningBackup = false
                errorNote = ProfileSaveNote(
                    profile: profile, line: L("Backup failed: \(error.localizedDescription)"))
                return
            }
            backupReading = .of(exit: run.exit, honesty: honesty)
            ScheduledRunSignals.giveBackPartStamp(after: run.hasNoHeldPart, profile: profile)
            isSettlingBackup = true
            isRunningBackup = false
            if run.exit == 0 { backupLabel = "" }
            // A partial backup is kept too.
            if run.exit == 0 || run.folder != nil { await reloadAfterChange() }
            if run.exit != 0 {
                errorNote = ProfileSaveNote(
                    profile: profile,
                    line: run.failureText(operation: L("Backup for \(profile)")))
            }
            // Last, so the banners are said once, with the error.
            isSettlingBackup = false
        }
    }

    private func diffSelected() {
        let selected = backups.filter { selectedBackups.contains($0.id) }
            .sorted { $0.created < $1.created }
        guard selected.count == 2 else { return }
        diff(selected[0], against: selected[1])
    }

    private func diff(_ backup: BackupRecord, against latest: BackupRecord?) {
        guard !workspace.demoMode, let latest,
              BackupRecord.canDiff(backup, against: latest) else { return }
        diffOutput.removeAll()
        diffGroups = []
        diffHeadline = ""
        diffRawText = ""
        diffParseFailed = false
        diffMode = .summary
        diffExitCode = nil
        diffIncludesProtect = backup.includesProtectFiles || latest.includesProtectFiles
        let profile = workspace.profile
        if errorNote?.profile == profile { errorNote = nil }
        showingDiff = true
        isRunningDiff = true
        Task {
            let result: (exitCode: Int32, payload: Data)
            do {
                result = try await bridge.diffBackups(
                    profile: profile,
                    left: backup.url,
                    right: latest.url
                ) { line in
                    Task { @MainActor in diffOutput.append(line) }
                }
            } catch {
                diffExitCode = -1
                isRunningDiff = false
                errorNote = ProfileSaveNote(
                    profile: profile, line: L("Backup diff failed: \(error.localizedDescription)"))
                return
            }
            applyDiffPayload(result.payload)
            diffExitCode = result.exitCode
            isRunningDiff = false
            if result.exitCode == 0 {
                AccessibilityNotification.Announcement(Self.diffAnnouncement(
                    parseFailed: diffParseFailed, noDifferences: diffGroups.isEmpty,
                    headline: diffHeadline)).post()
            }
            if result.exitCode != 0 {
                errorNote = ProfileSaveNote(
                    profile: profile,
                    line: CLIBridge.explainExit(result.exitCode, operation: L("Backup diff")))
            }
        }
    }

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    private func reload() async {
        let source = dataSource
        let profile = workspace.profile
        // Walks every backup folder and reads its manifest, which can be slow on a synced share.
        let listed: BackupLibrary.Listing?
        if workspace.demoMode {
            listed = .init(backups: demoBackups, problem: demoFolderProblem)
        } else {
            listed = await ScreenLoad.paint(
                stillCurrent: { source == dataSource },
                read: { BackupLibrary().listing(profile: profile) })
        }
        guard let listed else { return }
        backups = listed.backups
        folderProblem = listed.problem
        selectedBackups = selectedBackups.intersection(Set(backups.map(\.id)))
        loadedSource = source
    }

    @MainActor
    private func deleteBackup(_ backup: BackupRecord) async {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
        // A backup folder can hold thousands of files on synced or SMB storage.
        let url = backup.url
        let failure: String? = await Task.detached {
            do {
                try FileManager.default.removeItem(at: url)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        if let failure { errorNote = ProfileSaveNote(profile: profile, line: failure) }
        await reloadAfterChange()
    }

    /// The list, and the missing-backup item, which is read from the backups kept.
    private func reloadAfterChange() async {
        await reload()
        await workspace.refreshDataFreshness()
    }

    private func color(for level: CLIBridge.LogLevel) -> Color {
        switch level {
        case .info: Theme.Text.secondary
        case .ok: Theme.Colors.ok
        case .warn: Theme.Colors.warn
        case .fail: Theme.Colors.danger
        }
    }
}

private struct DiffLineView: View {
    let text: String
    let fallbackColor: Color
    @Environment(\.colorSchemeContrast) private var contrast

    private var kind: DiffKind {
        if text.hasPrefix("@@") { return .hunk }
        if text.hasPrefix("+++") || text.hasPrefix("---") { return .fileHeader }
        if text.hasPrefix("+") { return .addition }
        if text.hasPrefix("-") { return .deletion }
        return .unchanged
    }

    var body: some View {
        Text(text)
            .font(Theme.Fonts.mono(11.5))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 4))
    }

    private var foreground: Color {
        switch kind {
        case .addition: Theme.Colors.ok
        case .deletion: Theme.Colors.danger
        case .hunk: Theme.Colors.goldBright
        case .fileHeader: Theme.Text.secondary
        case .unchanged: text.hasPrefix("[") ? fallbackColor : Theme.Text.tertiary(contrast)
        }
    }

    private var background: Color {
        switch kind {
        case .addition: Theme.Colors.ok.opacity(0.10)
        case .deletion: Theme.Colors.danger.opacity(0.10)
        case .hunk: Theme.Colors.gold.opacity(0.10)
        case .fileHeader, .unchanged: .clear
        }
    }

    private enum DiffKind {
        case addition, deletion, unchanged, hunk, fileHeader
    }
}

/// The sortable columns of the backups table and the value each sorts by. Column ids are fixed
/// English ids: they are also stored (`TableSort.stored`), so a title never stands in.
extension BackupsView {
    enum Column: String, CaseIterable { case backup, created, files, size }

    static let sortColumns = Column.allCases.map(\.rawValue)

    /// The library lists newest first, and the table opens in that order.
    static let defaultSort = TableSort<BackupRecord>(column: Column.created.rawValue, order: .reverse)

    /// The Backup column sorts by what it shows: the label, or the folder name without one. A
    /// folder that is no current backup has no date to sort by, so it comes last either way.
    nonisolated static func sortValue(_ backup: BackupRecord, _ column: String) -> SortValue? {
        switch Column(rawValue: column) {
        case .backup: SortValue.nonEmpty(backup.displayName)
        case .created: backup.isCurrent ? .date(backup.created) : nil
        case .files: .number(Double(backup.fileCount))
        case .size: .number(Double(backup.sizeBytes))
        case nil: nil
        }
    }
}

struct BackupLibrary {
    /// Why no backup can be listed, which is not that there is none.
    enum FolderProblem: Sendable { case unusable, away }

    struct Listing: Sendable {
        var backups: [BackupRecord] = []
        var problem: FolderProblem?
    }

    func listing(profile: String) -> Listing {
        switch BackupMaintenance.backupsFolder(for: profile) {
        case .usable: Listing(backups: list(profile: profile))
        case .notMade: Listing()
        case .unusable: Listing(problem: .unusable)
        // A profile that has no workspace yet has nothing to list, and nothing is away.
        case .away: Listing(problem: Self.isAway(profile) ? .away : nil)
        }
    }

    private static func isAway(_ profile: String) -> Bool {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return false }
        return FileManager.default.fileExists(atPath: workspace.path)
            || ConfigDoctorService.workspacesFolderIsMissing(workspace: workspace)
    }

    static var folderUnusableText: String {
        L("""
            It is a link, or this Mac may not open it, so the app can neither keep backups there \
            nor list the ones it holds. Make it an ordinary folder this Mac can open.
            """)
    }

    /// Newest first, then the folders that are no finished backup or are dated ahead, so none of
    /// those is the "latest" one or what Diff compares with.
    func list(profile: String, now: Date = Date()) -> [BackupRecord] {
        guard let root = WorkspacePathGuard.root(for: profile) else { return [] }
        let backupsRoot = root.appendingPathComponent("backups", isDirectory: true)
        guard let validatedRoot = WorkspacePathGuard.validate(backupsRoot, under: root),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: validatedRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        // In typed steps: one chain that does all of it is more than Swift 6.2 can type-check.
        let read: [BackupRecord] = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { record(from: $0, root: root, now: now) }
        let newestFirst = read.sorted { $0.created > $1.created }
        let current: [BackupRecord] = newestFirst.filter(\.isCurrent)
        let rest: [BackupRecord] = newestFirst.filter { !$0.isCurrent }
        return current + rest
    }

    /// Finished when a manifest gives the number of files. Unlike `isRecoveryPoint`, 0 counts: a
    /// backup that kept none is the latest one, and its notes on what failed are read from there.
    private func record(from url: URL, root: URL, now: Date) -> BackupRecord? {
        guard let dir = WorkspacePathGuard.validate(url, under: root) else { return nil }
        let manifest = readManifest(dir.appendingPathComponent("manifest.json"), root: root)
        let stats = directoryStats(dir, root: root)
        let modified = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        let created = BackupRecord.created(
            manifest: manifest.created, name: dir.lastPathComponent, modified: modified)
        let ahead = BackupMaintenance.isDatedAhead(created, now: now)
            || BackupRecord.dateInName(dir.lastPathComponent)
                .map { BackupMaintenance.isDatedAhead($0, now: now) } == true
        return BackupRecord(
            name: dir.lastPathComponent,
            label: manifest.label,
            created: created,
            sizeBytes: manifest.sizeBytes ?? stats.sizeBytes,
            fileCount: manifest.fileCount ?? stats.fileCount,
            url: dir,
            protect: manifest.protect,
            proFailed: manifest.pro?.state == .failed,
            proSkipped: manifest.pro?.state == .skipped,
            noJamfPro: manifest.pro?.isNoJamfPro == true,
            notCurrent: ahead ? .datedAhead : manifest.isUnread ? .recordUnread
                : (manifest.fileCount ?? -1) >= 0 ? nil : .unfinished
        )
    }

    private func readManifest(_ url: URL, root: URL) -> BackupManifest {
        guard let file = WorkspacePathGuard.validate(url, under: root),
              let data = try? BoundedFile.read(
                file, limit: BoundedFile.documentLimit, followSymlinks: false),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return BackupManifest(isUnread: AtomicInstall.isEntry(url))
        }
        return BackupManifest(
            label: object["label"] as? String ?? "",
            created: parseDate(object["created_at"] as? String),
            fileCount: object["file_count"] as? Int,
            sizeBytes: object["size_bytes"] as? Int64,
            protect: BackupProductResult.protect(inManifest: object),
            pro: BackupProductResult.pro(inManifest: object)
        )
    }

    private func directoryStats(_ url: URL, root: URL) -> (fileCount: Int, sizeBytes: Int64) {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var fileCount = 0
        var sizeBytes: Int64 = 0
        for case let item as URL in enumerator {
            guard WorkspacePathGuard.validate(item, under: root) != nil,
                  let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }
            fileCount += 1
            sizeBytes = BackupSpace.sum(sizeBytes, Int64(values.fileSize ?? 0))
        }
        return (fileCount, sizeBytes)
    }

    private func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        return ISO8601Time.parse(text)
    }

    private struct BackupManifest {
        var label = ""
        var created: Date?
        var fileCount: Int?
        var sizeBytes: Int64?
        var protect: BackupProductResult?
        var pro: BackupProductResult?
        /// The file is there and does not read.
        var isUnread = false
    }
}

/// One collapsed group of identical changes: the resource and object count,
/// the leaf changes themselves, and the affected object names behind a
/// disclosure so a 47-object group stays one line until asked.
private struct DiffGroupView: View {
    let group: BackupDiffModel.Group
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showNames = false

    private func variantLabel(_ variant: BackupDiffModel.Variant) -> String {
        let shown = variant.names.prefix(3).joined(separator: ", ")
        let rest = variant.names.count - min(3, variant.names.count)
        return rest > 0 ? L("\(shown) +\(rest) more") : shown
    }

    @ViewBuilder
    private func changeRow(_ change: BackupDiffModel.Change) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(change.path.isEmpty ? L("(value)") : change.path)
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            DiffValuePair(old: change.old, new: change.new, size: 11)
        }
    }

    /// One member's change inside a card whose members landed on different values: the
    /// object names, then each field's before → after, labelled when the card has several.
    private func variantRow(_ variant: BackupDiffModel.Variant) -> some View {
        HStack(alignment: .top, spacing: 6) {
            // Cap the inline name list: a variant can legitimately cover a hundred-plus
            // objects, and joining those into one line would clip to meaningless text.
            // The full list is under "Show objects".
            Text(variantLabel(variant))
                .font(Theme.Fonts.mono(10.5))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .frame(maxWidth: 220, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(variant.changes.enumerated()), id: \.offset) { _, change in
                    HStack(alignment: .top, spacing: 6) {
                        let fields = group.fields
                        if let label = BackupDiffModel.fieldLabel(for: change, among: fields) {
                            Text(label)
                                .font(Theme.Fonts.mono(10.5))
                                .foregroundStyle(Theme.Text.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .layoutPriority(1)
                        }
                        DiffValuePair(old: change.old, new: change.new, size: 10.5)
                    }
                }
            }
        }
        .padding(.leading, 24)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(group.resource)
                    .font(Theme.Fonts.mono(11.5).weight(.semibold))
                    .foregroundStyle(Theme.Colors.goldBright)
                Text(group.change)
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                Text(group.names.count == 1 ? L("1 object") : L("\(group.names.count) objects"))
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.secondary)
            }

            // Members share one change: render it once.
            ForEach(Array(group.changes.enumerated()), id: \.offset) { _, change in
                changeRow(change).padding(.leading, 12)
            }

            // Members changed the same field to different values: name the field
            // once, then one line per value, rather than one card per object.
            if !group.variants.isEmpty {
                Text(group.fields.map { $0.isEmpty ? L("(value)") : $0 }.joined(separator: ", "))
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.secondary)
                    .padding(.leading, 12)
                ForEach(Array(group.variants.enumerated()), id: \.offset) { _, variant in
                    variantRow(variant)
                }
            }

            if group.truncated {
                Text("… more changes in this object than shown; use Raw for the full payload")
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(.leading, 12)
            }
            // Only when the value really is an unreadable blob. A short scalar
            // swap renders as a normal before/after row and needs no excuse.
            if group.opaque {
                Text("value replaced — too long to show inline; use Raw")
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(.leading, 12)
            }

            Button {
                showNames.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showNames ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                    Text(showNames ? L("Hide objects") : L("Show objects"))
                        .font(Theme.Fonts.mono(10.5))
                }
                .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            .buttonStyle(.plain)
            .padding(.leading, 12)
            .accessibilityLabel(showNames
                ? L("Hide the objects changed in \(group.resource)")
                : L("Show the objects changed in \(group.resource)"))

            if showNames {
                Text(group.names.joined(separator: ", "))
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Text.secondary)
                    .padding(.leading, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.gold.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// What the Back up now pill says about a finished run. A Jamf Pro part held back exits 0 and
/// logs a `[partial]` line, so the exit code alone reads it as a success; the CLI records such a
/// run as Partial, and the screen takes that decision from the same two places
/// (`CollectHonestyWatcher` over the run's lines, `RunOutcome.backup`) instead of reading text.
enum BackupRunReading: Equatable {
    case exit(Int32)
    case partial

    /// `keptNothing` is false: a backup that stood down for its configuration shows `EXIT 0`, as before.
    static func of(exit: Int32, honesty: CollectHonestyWatcher) -> BackupRunReading {
        RunOutcome.backup(code: exit, keptNothing: false, incomplete: honesty.incomplete) == .partial
            ? .partial : .exit(exit)
    }
}

private struct BackupRunPill: View {
    let reading: BackupRunReading

    var body: some View {
        switch reading {
        case .partial:
            Pill(text: L("PARTIAL"), tone: .warn, icon: "exclamationmark.triangle.fill")
        case .exit(let code):
            Pill(text: L("EXIT \(code)"), tone: code == 0 ? .teal : .danger)
        }
    }
}

/// A before → after pair. Short values share a line; when they do not fit (an icon URL ending
/// in a 64-digit hash) the old value takes its own line and each value shortens in the middle
/// with the whole text in its tooltip, instead of wrapping to one character per line.
private struct DiffValuePair: View {
    let old: String?
    let new: String?
    let size: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    private func value(_ text: String?, color: Color) -> some View {
        Text(text ?? "\u{2014}")
            .font(Theme.Fonts.mono(size))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(text ?? "")
    }

    private var arrow: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: 8))
            .foregroundStyle(Theme.Text.tertiary(contrast))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                value(old, color: Theme.Colors.danger)
                arrow
                value(new, color: Theme.Colors.ok)
            }
            VStack(alignment: .leading, spacing: 2) {
                value(old, color: Theme.Colors.danger)
                HStack(spacing: 6) {
                    arrow
                    value(new, color: Theme.Colors.ok)
                }
            }
        }
    }
}

/// A backup's name with what is wrong with it below, one line each, or its folder's name.
private struct BackupNameCell: View {
    let backup: BackupRecord
    let notes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(backup.displayName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.Text.primary)
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Colors.warn)
            }
            if notes.isEmpty { folderName }
        }
        .lineLimit(1)
        .tableCellText(backup.displayName, whole: hover)
    }

    @ViewBuilder
    private var folderName: some View {
        if backup.label.isEmpty {
            Text("No label set")
                .font(Theme.Fonts.mono(10.5))
                .foregroundStyle(.cellSecondary.opacity(0.65))
        } else {
            Mono(text: backup.name, size: 10.5)
        }
    }

    /// The column can cut each line.
    private var hover: String {
        let names = [backup.displayName, backup.label.isEmpty ? "" : backup.name]
        return (names + notes).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

#if DEBUG
#Preview("Backup pill, Partial beside a stood and a failed run") {
    VStack(alignment: .leading, spacing: 8) {
        BackupRunPill(reading: .exit(0))
        BackupRunPill(reading: .partial)
        BackupRunPill(reading: .exit(1))
    }
    .padding(Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, alignment: .leading)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#Preview("Backups") { sortedPagePreview(BackupsView(), sorts: [:]) }
#Preview("Backups, a folder dated ahead and an unfinished one") {
    let odd = [("20990101T010101", 4_070_912_461.0), ("20260601T010101", 1_780_300_800)].map {
        BackupRecord(
            name: $0.0, label: "", created: Date(timeIntervalSince1970: $0.1), sizeBytes: 90_000,
            fileCount: 4, url: URL(fileURLWithPath: "/dev/null"),
            proSkipped: $0.0.hasPrefix("2099"),
            notCurrent: $0.0.hasPrefix("2099") ? .datedAhead : .unfinished)
    }
    sortedPagePreview(BackupsView(demoBackups: DemoData.backups + odd), sorts: [:])
}
#Preview("Backups, the folder cannot be read") {
    sortedPagePreview(BackupsView(demoBackups: [], demoFolderProblem: .unusable), sorts: [:])
}
#Preview("Backups, the folder is not available") {
    sortedPagePreview(BackupsView(demoBackups: [], demoFolderProblem: .away), sorts: [:])
}
#Preview("Backups, the latest made by hand without its Jamf Pro part") {
    let latest = BackupRecord(
        name: "20260426T090000", label: "before the upgrade",
        created: Date(timeIntervalSince1970: 1_777_194_000), sizeBytes: 90_000, fileCount: 4,
        url: URL(fileURLWithPath: "/dev/null"),
        protect: BackupProductResult(state: .partial, exitCode: 7, objectCounts: ["plans": 3]),
        proFailed: true)
    sortedPagePreview(BackupsView(demoBackups: [latest] + DemoData.backups), sorts: [:])
}
private extension BackupNameCell {
    /// A preview shows English, so the catalog's German notes stand in.
    static let longNotes: [String] = [
        "Nicht lesbar: manifest.json",
        "Jamf Pro-Teil fehlgeschlagen: nur Jamf Protect",
    ]
}
/// At the column's ideal and least widths.
#Preview("Backup name cell, two long notes") {
    HStack(alignment: .top, spacing: 24) {
        ForEach([138, 100] as [CGFloat], id: \.self) { width in
            BackupNameCell(backup: DemoData.backups[0], notes: BackupNameCell.longNotes)
                .frame(width: width, alignment: .leading)
        }
    }
    .padding(22)
    .previewed()
}
/// The diff sheet, whose width is fixed: hidden values beside ordinary ones, and the raw text.
#Preview("Backup diff, Summary") { BackupsView.summaryPreview.previewed() }
#Preview("Backup diff, Raw") { BackupsView.rawPreview.previewed() }
/// A preview shows English, so the catalog's longer captions stand in at the sheet's text width.
#Preview("Backup diff, the caption in German, French, Portuguese and Japanese") {
    VStack(alignment: .leading, spacing: 12) {
        ForEach(BackupsView.longCautions, id: \.self) { text in
            BackupsView.sharingCaution(Text(verbatim: text))
                .frame(width: 716, alignment: .leading)
        }
    }
    .padding(22)
    .previewed()
}
private extension View {
    func previewed() -> some View { background(Theme.Colors.winBG).preferredColorScheme(.dark) }
}
private extension BackupsView {
    static var summaryPreview: some View { BackupsView(previewingDiff: .summary).diffSheet }
    static var rawPreview: some View { BackupsView(previewingDiff: .raw).diffSheet }
    /// Whole literals of a stated type: joined with `+` inside the preview, an older compiler gave
    /// up on them.
    static let longCautions: [String] = [
        """
        „Zusammenfassung“ und die Taste „Kopieren“ blenden gängige Formen von Passwörtern und \
        Schlüsseln aus, „Roh“ zeigt sie. Lesen Sie eine Kopie, bevor Sie sie teilen.
        """,
        """
        « Résumé » et le bouton « Copier » masquent les formes courantes de mots de passe et de \
        clés ; « Brut » les affiche. Relisez une copie avant de la partager.
        """,
        """
        “Resumo” e o botão “Copiar” ocultam as formas comuns de senhas e chaves; “Bruto” as \
        mostra. Leia a cópia antes de compartilhá-la.
        """,
        """
        「サマリー」と「コピー」ボタンではパスワードやキーの一般的な形式が隠され、「Raw」ではそのまま表示されます。\
        共有する前にコピーの内容を確認してください。
        """,
    ]

    private init(previewingDiff mode: DiffMode) {
        self.init()
        let entries: [[String: String]] = [
            ("client_secret", "SSO", "old-value", "new-value"),
            ("payload", "Office Wi-Fi", "<key>Password</key><string>a</string>",
             "<key>Password</key><string>b</string>"),
            ("general", "Password policy", #"{"passwordMinLength":8,"tokenExpiration":"2027"}"#,
             #"{"passwordMinLength":12,"tokenExpiration":"2028"}"#),
        ].map {
            ["change": "modified", "resource": "policies", "field": $0.0, "name": $0.1,
             "old_value": $0.2, "new_value": $0.3]
        }
        let data = (try? JSONEncoder().encode(entries)) ?? Data()
        let items = BackupDiffModel.parse(data) ?? []
        _diffGroups = State(initialValue: BackupDiffModel.group(items))
        _diffHeadline = State(initialValue: BackupDiffModel.headline(items))
        _diffRawText = State(initialValue: String(decoding: data, as: UTF8.self))
        _diffMode = State(initialValue: mode)
        _diffExitCode = State(initialValue: 0)
    }
}
#Preview("Backups, sorted by files") {
    sortedPagePreview(BackupsView(), sorts: ["tableSort.backups": "files:asc"])
}
#endif
