import SwiftUI
import AppKit

/// Offline Outreach Report dashboard. Lifts the v3.5 outreach workflow into a live GUI.
/// Buckets devices by days-since-checkin (31-90 / 91-180 / 181+) and surfaces manager/email/
/// department for outreach. One-click "Copy email list" mail-merge for the selected tier.
struct OutreachView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: StaleDeviceService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    @State private var selectedTier: StaleDeviceService.Tier = .offline
    @State private var copyConfirmation: String?
    @State private var isCollecting = false
#if DEBUG
    /// A preview's snapshot, shown in place of the one the workspace would load.
    private var previewSnapshot: StaleDeviceService.Snapshot?

    init(previewSnapshot: StaleDeviceService.Snapshot? = nil) {
        self.previewSnapshot = previewSnapshot
    }
#endif

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Posture"),
                title: L("Offline Outreach"),
                subtitle: subtitle,
                // The demo dataset is fixed; an age measured from today would grow
                // for as long as the demo stays open.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: snapshot.scopeNote)
            if Self.showsCollectBanner(
                loadedSource: loadedSource, dataSource: dataSource, demoMode: workspace.demoMode) {
                CollectNowBanner(source: snapshot.cacheSource, tiers: [.inventory])
            }
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("outreach"))
            } else if let refusal = snapshot.folderRefusal {
                RefusedFolderCard(refusal: refusal) { reloads += 1 }
            } else if let kind = Self.emptyKind(snapshot) {
                emptyState(kind)
            } else {
                unreadBanner
                tierKPIGrid
                tierSelector
                actionBar
                devicesTable
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: workspace.savedScopeLoadKey(reloads: reloads)) { await load() }
        .task(id: workspace.overviewHealthLoadKey) { await workspace.loadFleetDevices() }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    /// The Serial cell of a Mac with no device row: a dash for a missing serial, as the shared
    /// cell draws, never a blank.
    nonisolated static func fallbackSerial(_ serial: String) -> String {
        serial.isEmpty ? "—" : serial
    }

    /// The banner reads the snapshot's cache source, which is the empty snapshot's until the
    /// load lands: drawn earlier, it asks for a collect the workspace already has.
    nonisolated static func showsCollectBanner(
        loadedSource: String?, dataSource: String, demoMode: Bool
    ) -> Bool {
        !demoMode && loadedSource == dataSource
    }

    private var subtitle: String? { Self.subtitle(snapshot, staleRule: staleRule) }

    /// What the header says: how many Macs the tiles bucket, then the Macs that are in no tier
    /// and why (no Jamf binary; no usable date), so the tiles' sum is never a surprise.
    nonisolated static func subtitle(
        _ snapshot: StaleDeviceService.Snapshot, staleRule: StaleRule
    ) -> String? {
        guard snapshot.totalDevices > 0 || snapshot.binaryMissingCount > 0
                || snapshot.undatedCount > 0 else { return nil }
        let count = snapshot.totalDevices
        let bucketed = (count == 1 ? L("\(count) computer bucketed by days since \(staleRule.basisPhrase).") : L("\(count) computers bucketed by days since \(staleRule.basisPhrase)."))
        let missing = snapshot.binaryMissingCount
        let withMissing = missing == 0 ? bucketed : missing == 1
            ? L("\(bucketed) \(missing) more has no Jamf binary and is listed on Devices under Binary missing.")
            : L("\(bucketed) \(missing) more have no Jamf binary and are listed on Devices under Binary missing.")
        var parts = [withMissing]
        let undated = snapshot.undatedCount
        if undated > 0 {
            parts.append(undated == 1
                ? L("\(undated) more has no usable date and is in no tier.")
                : L("\(undated) more have no usable date and are in no tier."))
        }
        return parts.joined(separator: " ")
    }

    /// Every unread list, one line each: the tiles and the table can be drawn without one.
    nonisolated static func unreadLines(_ snapshot: StaleDeviceService.Snapshot) -> [String] {
        let computers = snapshot.notRead.map {
            DeviceListText.problemLines(unreadable: [.jamfProComputer: $0], warnings: [])
        }
        return (computers ?? []) + snapshot.otherUnreadLines
    }

    @ViewBuilder private var unreadBanner: some View {
        let lines = Self.unreadLines(snapshot).joined(separator: "\n")
        if !lines.isEmpty {
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn, announcement: lines
            ) { Text(lines) }
        }
    }

    /// The stale rule the tiers follow: the configured window over the dates `stale_basis` lists.
    private var staleRule: StaleRule {
        StaleRule(days: configuredStaleDays, basis: snapshot.staleBasis)
    }

    /// A Mac's stale age as the table shows it: days, "Never" for a Mac without a date the rule
    /// counts, or a dash for a Mac with none. The source's own day count stands in when the rule
    /// reads no date. The spoken label says the same in words, as the Devices list does.
    static func daysSinceCell(_ age: StaleAge?, basis: String) -> (text: String, spoken: String) {
        switch age {
        case .never?:
            return (L("Never"), L("Never"))
        case .days(let days)?:
            let text = String(days)
            return (text, days == 1 ? L("\(text) day since \(basis)")
                                    : L("\(text) days since \(basis)"))
        case nil:
            return ("\u{2014}", L("Unknown"))
        }
    }

    private func ageCell(_ device: DeviceInventoryRecord) -> (text: String, spoken: String) {
        let age = device.staleAge(staleRule, judging: screenJudging)
            ?? device.daysSinceContact.map(StaleAge.days)
        return Self.daysSinceCell(age, basis: staleRule.basisPhrase)
    }

    /// The same age in the copied CSV, which stays English like every export.
    static func csvAge(_ age: StaleAge?, fallbackDays: Int?) -> String {
        guard let age else { return fallbackDays.map(String.init) ?? "\u{2014}" }
        return age.days.map(String.init) ?? "never"
    }

    /// Configured `thresholds.stale_device_days` (default 30). Tier boundaries
    /// scale from it so this screen agrees with the Overview/Fleet tiles.
    private var configuredStaleDays: Int {
        workspace.configState.staleRule.days
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes the computers snapshot off the main thread; the task is cancelled when
    /// `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
#if DEBUG
        if let previewSnapshot {
            snapshot = previewSnapshot
            loadedSource = source
            return
        }
#endif
        if ScreenLoad.mustClear(loadedSource: loadedSource, current: source) {
            loadedSource = nil
            snapshot = .empty
        }
        let staleDays = configuredStaleDays
        if workspace.demoMode {
            // The demo buckets the whole 524-Mac demo fleet by the demo config's own
            // threshold, so the tier counts and their captions always agree.
            snapshot = StaleDeviceService.snapshot(
                from: DemoData.outreachRecords,
                staleDays: staleDays,
                dataCollectedDate: DemoData.referenceDate,
                judging: .now(DemoData.referenceDate),
                scope: FleetScope(excludesUnmanaged: workspace.configState.excludeUnmanaged)
            )
            loadedSource = source
            selectedTier = Self.tierToShow(selectedTier, counts: snapshot.tierCounts)
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: {
                StaleDeviceService.snapshot(
                    profile: profile, demoMode: false, staleDays: staleDays,
                    // An unreadable config.yaml counts the whole fleet (the read logs it).
                    scope: FleetScope.load(profile: profile))
            }
        ) else { return }
        snapshot = loaded
        loadedSource = source
        selectedTier = Self.tierToShow(selectedTier, counts: loaded.tierCounts)
    }

    /// The tier the table opens on: the selected one while it has Macs, else the first listed
    /// tier that does, so a fleet whose stale Macs are all dormant does not open on an empty tab.
    nonisolated static func tierToShow(
        _ selected: StaleDeviceService.Tier, counts: [StaleDeviceService.Tier: Int]
    ) -> StaleDeviceService.Tier {
        guard (counts[selected] ?? 0) == 0 else { return selected }
        return [.offline, .inactive, .dormant].first { (counts[$0] ?? 0) > 0 } ?? selected
    }

    // MARK: - Sections

    /// Why the screen has no table: no inventory collected, the computers snapshot could not be
    /// read (the loader's own sentence), every Mac in it is left out by the unmanaged scope (a
    /// Mac left out is still a Mac, so collecting again would change nothing), or no Mac was read
    /// and another list could not be. The read-failed and left-out states name the other unread
    /// lists too.
    enum EmptyKind: Equatable {
        case noInventory, everyMacLeftOut([String]), notRead(String), filesNotRead([String])
    }

    nonisolated static func emptyKind(_ snapshot: StaleDeviceService.Snapshot) -> EmptyKind? {
        guard snapshot.totalDevices == 0, snapshot.binaryMissingCount == 0,
              snapshot.undatedCount == 0 else { return nil }
        if let why = snapshot.notRead {
            return .notRead(([why] + snapshot.otherUnreadLines).joined(separator: "\n"))
        }
        if EnvironmentComposition.hasMacs(kept: 0, leftOut: snapshot.macsLeftOut) {
            return .everyMacLeftOut(snapshot.otherUnreadLines)
        }
        let unread = snapshot.otherUnreadLines
        return unread.isEmpty ? .noInventory : .filesNotRead(unread)
    }

    @ViewBuilder
    private func emptyState(_ kind: EmptyKind) -> some View {
        OutreachEmptyState(
            kind: kind, demoMode: workspace.demoMode, isCollecting: isCollecting,
            opensDeviceList: workspace.opensDeviceList, macsLeftOut: snapshot.macsLeftOut,
            collect: collectInventory)
    }

    /// Every Mac, unmanaged ones included: the figure is the count the screen left out.
    static func everyMacQuery(_ count: Int) -> DeviceQuery {
        DeviceQuery(platforms: [.macOS],
                    shown: ShownFigure(count: count, figure: .other), listsWholeFleet: true)
    }

    private var tierKPIGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            ForEach(StaleDeviceService.Tier.allCases, id: \.rawValue) { tier in
                StatTile(
                    label: tier.label,
                    value: "\(snapshot.tierCounts[tier] ?? 0)",
                    sub: tierSubtitle(for: tier),
                    fillsHeight: true,
                    // The table lists the Offline, Inactive and Dormant tiers; Recent is not
                    // stale and has no list here.
                    action: tier == .recent ? nil : { selectedTier = tier },
                    actionHint: L("Shows the \(tier.label) computers in the table below"),
                    selected: tier != .recent && tier == selectedTier
                )
                .overlay(
                    // Color accent on left edge for each tier
                    RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                        .strokeBorder(.clear)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(hex: tier.colorHex))
                                .frame(width: 4)
                                .padding(.leading, 2)
                        }
                        .clipped()
                )
            }
        }
    }

    private func tierSubtitle(for tier: StaleDeviceService.Tier) -> String {
        let days = tier.days(staleDays: configuredStaleDays)
        // The oldest tier starts the day after the one before ends (181+ at 30).
        guard let last = days.last else { return L("\(days.first)+ days") }
        return tier == .recent ? L("0-\(last) days") : L("\(days.first)-\(last) days")
    }

    private var tierSelector: some View {
        SegmentedControl(
            selection: $selectedTier,
            options: [
                (.offline, L("Offline"), nil),
                (.inactive, L("Inactive"), nil),
                (.dormant, L("Dormant"), nil)
            ]
        )
    }

    private var actionBar: some View {
        Card(padding: 16) {
            WrappingRow(spacing: 12) {
                PNPButton(
                    title: L("Copy email list"),
                    icon: "envelope",
                    style: .gold,
                    action: copyEmailList
                )
                .accessibilityLabel("Copy email list for \(selectedTier.label)")
                .disabled(selectedTierIsEmpty)

                PNPButton(
                    title: L("Copy table (CSV)"),
                    icon: "doc.text",
                    style: .neutral,
                    action: copyTableCSV
                )
                .disabled(selectedTierIsEmpty)

                PNPButton(
                    title: L("Export CSV"),
                    icon: "square.and.arrow.up",
                    style: .neutral,
                    action: exportOutreachCSV
                )
                // Exporting writes into the workspaces root and reveals the file;
                // the demo profile has no workspace of its own.
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? L("Demo data is fixed. Exporting a CSV needs a live profile.")
                      : L("Export all stale devices across every tier to a CSV in the workspace"))

                if let copyConfirmation {
                    Pill(text: copyConfirmation, tone: .teal)
                        .opacity(reduceMotion ? 1.0 : 0.8)
                        .motionSafeAnimation(.easeInOut(duration: 0.3), value: copyConfirmation)
                }

                Spacer()
            }
        }
    }

    /// The store's devices by key, for drawing a record with the Devices list's own cells; a
    /// key the store repeats keeps its first device (the store makes keys unique anyway).
    static func listedByKey(_ devices: [FleetDevice]) -> [String: FleetDevice] {
        Dictionary(devices.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var devicesTable: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Computers"), trailing: L("\(selectedTier.label) tier"))
                if let devices = snapshot.devicesByTier[selectedTier], !devices.isEmpty {
                    let listed = Self.listedByKey(workspace.fleetDevices.devices)
                    Table(devices) {
                        TableColumn("Device") { device in
                            if let row = listed[FleetDeviceConverters.key(mac: device)] {
                                DeviceCell(column: .name, device: row, staleRule: staleRule)
                                    .accessibilityLabel(
                                        "\(row.name ?? device.displayName), device name")
                            } else {
                                // The shared cell's look, so a Mac the store lacks reads the same.
                                HStack(spacing: 8) {
                                    DevicePlatformGlyph(platform: .macOS)
                                    Text(device.displayName)
                                        .lineLimit(1)
                                        .foregroundStyle(Theme.Colors.fg)
                                }
                                .frame(minHeight: PageTableMetrics.deviceNameMinHeight, alignment: .leading)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("\(device.displayName), device name")
                            }
                        }
                        .width(min: 140, ideal: 140)

                        TableColumn("Serial") { device in
                            if let row = listed[FleetDeviceConverters.key(mac: device)] {
                                DeviceCell(column: .serial, device: row, staleRule: staleRule)
                            } else {
                                Text(Self.fallbackSerial(device.serial))
                                    .lineLimit(1)
                                    .foregroundStyle(Theme.Text.secondary)
                            }
                        }
                        .width(min: 110, ideal: 110)

                        TableColumn("User/Manager") { device in
                            let displayUser = device.user.isEmpty ? "—" : device.user
                            Text(displayUser)
                                .font(.footnote)
                                .foregroundStyle(displayUser == "—" ? Theme.Text.tertiary(contrast) : Theme.Colors.fg2)
                        }
                        .width(min: 120, ideal: 120)

                        TableColumn("Email") { device in
                            let displayEmail = device.email.isEmpty ? "—" : device.email
                            Text(displayEmail)
                                .font(Theme.Fonts.mono(11))
                                .foregroundStyle(displayEmail == "—" ? Theme.Text.tertiary(contrast) : Theme.Colors.fg2)
                                .accessibilityLabel(displayEmail == "—" ? L("No email") : L("Email \(displayEmail)"))
                        }
                        .width(min: 140, ideal: 140)

                        TableColumn("Department") { device in
                            let displayDept = device.department.isEmpty ? "—" : device.department
                            Text(displayDept)
                                .font(.footnote)
                                .foregroundStyle(displayDept == "—" ? Theme.Text.tertiary(contrast) : Theme.Colors.fg2)
                        }
                        .width(min: 100, ideal: 100)

                        TableColumn("Days Since") { device in
                            let cell = ageCell(device)
                            Text(cell.text)
                                .font(Theme.Fonts.mono(11, weight: .semibold))
                                .foregroundStyle(Self.daysSinceColor(
                                    device.staleAge(staleRule, judging: screenJudging),
                                    rule: staleRule, contrast: contrast))
                                .monospacedDigit()
                                // The relative date had a column of its own, which made the
                                // table about 110 pt wider than the page at the default window.
                                .help(lastContactHelp(from: device.lastContact))
                                .accessibilityLabel(cell.spoken)
                        }
                        .width(min: 80, ideal: 80)
                    }
                    .pageTableHeight(
                        rows: devices.count, rowHeight: PageTableMetrics.deviceRowHeight,
                        columns: [140, 110, 120, 140, 100, 80])
                    .contextMenu(forSelectionType: DeviceInventoryRecord.ID.self) { ids in
                        if let id = ids.first, let device = devices.first(where: { $0.id == id }) {
                            Button(L("Copy Name")) { copy(text: device.displayName, then: L("Copied name")) }
                            if !device.serial.isEmpty {
                                Button(L("Copy Serial Number")) {
                                    copy(text: device.serial, then: L("Copied serial number"))
                                }
                            }
                            if !device.email.isEmpty {
                                Button(L("Copy Email")) { copy(text: device.email, then: L("Copied email")) }
                            }
                        }
                    }
                } else {
                    Text("No devices in the \(selectedTier.label.lowercased()) tier.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .padding(.vertical, 20)
                }
            }
        }
    }

    // MARK: - Actions

    /// The empty state's Collect now: the inventory tier, as the banner above runs it.
    private func collectInventory() {
        guard !isCollecting else { return }
        isCollecting = true
        Task {
            await workspace.runTierRefresh([.inventory])
            isCollecting = false
            reloads += 1
        }
    }

    /// Both copy buttons act on the selected tier only; Export CSV covers every tier.
    private var selectedTierIsEmpty: Bool {
        (snapshot.devicesByTier[selectedTier] ?? []).isEmpty
    }

    private func copyEmailList() {
        guard let devices = snapshot.devicesByTier[selectedTier] else { return }
        let recipients = StaleDeviceService.recipientList(from: devices.map(\.email))
        copy(
            text: recipients.list, then: recipients.confirmation,
            announcing: recipients.confirmation)
    }

    private func copyTableCSV() {
        guard let devices = snapshot.devicesByTier[selectedTier] else { return }
        var csv = Localization.english {
            "Name,Serial,Email,Department,Days Since \(staleRule.basisHeading)\n"
        }
        for device in devices {
            let name = StaleDeviceService.csvField(device.displayName)
            let serial = StaleDeviceService.csvField(device.displaySerial)
            let email = StaleDeviceService.csvField(device.email)
            let dept = StaleDeviceService.csvField(device.department)
            let age = Self.csvAge(
                device.staleAge(staleRule, judging: screenJudging),
                fallbackDays: device.daysSinceContact)
            csv += "\(name),\(serial),\(email),\(dept),\(age)\n"
        }
        copy(text: csv, then: L("Copied table data"))
    }

    /// Export all stale-device records (every tier) as a CSV into the workspace's
    /// output directory, then reveal the file in Finder. Gated on the allow-list
    /// via `SystemActions.reveal`, which allows the workspace and this profile's reports folder.
    private func exportOutreachCSV() {
        guard !workspace.demoMode else { return }
        guard let outputDir = try? WorkspacePaths.outputDir(for: workspace.profile) else {
            workspace.toast = Toast(
                message: L("Could not resolve output directory for profile \(workspace.profile)."),
                style: .danger
            )
            return
        }
        let filename = ExportNaming.filename(
            kind: "outreach-stale-devices", profile: workspace.profile, ext: "csv"
        )
        let fileURL = outputDir.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(
                at: outputDir, withIntermediateDirectories: true
            )
            let csv = Localization.english { StaleDeviceService.outreachCSV(snapshot) }
            try csv.write(to: fileURL, atomically: true, encoding: .utf8)
            let n = snapshot.totalDevices + snapshot.undatedCount
            let exported = (n == 1 ? L("Exported \(n) computer to \(filename)") : L("Exported \(n) computers to \(filename)"))
            if let note = SharedConfigPin.outputFolderNote(
                profile: workspace.profile, folder: outputDir) {
                workspace.toast = Toast(message: exported + ". " + note, style: .warning)
            } else {
                workspace.toast = Toast(message: exported, style: .success)
            }
            SystemActions.reveal(fileURL, profile: workspace.profile)
        } catch {
            workspace.toast = Toast(
                message: L("Could not export CSV: \(error.localizedDescription)"),
                style: .danger
            )
        }
    }

    private func copy(text: String, then confirmation: String, announcing: String = L("Copied")) {
        SystemActions.copyToClipboard(text, announcing: announcing)

        copyConfirmation = confirmation
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copyConfirmation = nil
        }
    }

    // MARK: - Helpers

    /// The colour of a Mac's age is its band under the stale rule, the band the tiers and the
    /// Devices list use, so it scales with `stale_device_days`. A Mac with no usable date has
    /// no band, so no status colour.
    static func daysSinceColor(
        _ age: StaleAge?, rule: StaleRule, contrast: ColorSchemeContrast
    ) -> Color {
        switch rule.band(for: age) {
        case .recent?: Theme.Colors.ok
        case .stale?: Theme.Colors.goldBright
        case .older?: Theme.Colors.warn
        case .oldest?: Theme.Colors.danger
        case nil: Theme.Text.tertiary(contrast)
        }
    }

    /// Demo ages are measured from the demo's own "now", not today's date; a live Mac's, from
    /// the date the tiers judged it at, so a cell agrees with its tier.
    private var screenNow: Date {
        Self.screenNow(demoMode: workspace.demoMode, judgedAt: snapshot.judgedAt)
    }

    private var screenJudging: JudgingDate {
        if workspace.demoMode { return .now(DemoData.referenceDate) }
        return snapshot.judging ?? .now(Date())
    }

    static func screenNow(demoMode: Bool, judgedAt: Date?) -> Date {
        demoMode ? DemoData.referenceDate : judgedAt ?? Date()
    }

    private func lastContactHelp(from dateString: String) -> String {
        Self.lastContactHelp(
            from: dateString, now: screenNow, today: workspace.demoMode ? screenNow : Date())
    }

    /// The last contact in words, counted from `now`, the date the cells and tiers judge at. When
    /// that is an earlier day than `today` (an old snapshot), the text names the day it counts
    /// from: a Mac that checked in the day before a month-old snapshot reads "yesterday" only
    /// as of that snapshot.
    static func lastContactHelp(from dateString: String, now: Date, today: Date) -> String {
        let words = relativeDate(from: dateString, now: now)
        guard DeviceInventoryService.parseDate(dateString) != nil,
              !Calendar.current.isDate(now, inSameDayAs: today) else { return words }
        return L("\(words), counted from the snapshot of \(now.formatted(date: .abbreviated, time: .omitted))")
    }

    /// Jamf timestamps carry millisecond fractions of varying length; the one
    /// inventory parser reads them, so Last Contact never says "Unknown" for a
    /// Mac whose Days Since has a value.
    static func relativeDate(from dateString: String, now: Date) -> String {
        guard let date = DeviceInventoryService.parseDate(dateString) else { return L("Unknown") }
        return Localization.relative(date, to: now)
    }

}

/// What Outreach draws in place of its table. Its own view so a preview can draw each state
/// without the screen's disk read.
struct OutreachEmptyState: View {
    let kind: OutreachView.EmptyKind
    let demoMode: Bool
    let isCollecting: Bool
    let opensDeviceList: Bool
    let macsLeftOut: Int
    let collect: @MainActor () -> Void

    private var collectAction: EmptyStateAction? {
        demoMode ? nil : EmptyStateAction(
            label: isCollecting ? L("Collecting…") : L("Collect now"),
            icon: "arrow.down.circle", action: collect)
    }

    var body: some View {
        Card(padding: 24) {
            switch kind {
            case .noInventory:
                EmptyStateView(
                    systemImage: "envelope",
                    title: L("No computer inventory yet"),
                    message: L("Collect data for this screen — use the Collect now banner when shown, or run a scheduled collect — and it will populate."),
                    primaryAction: collectAction
                )
            case .notRead(let why):
                EmptyStateView(
                    systemImage: "exclamationmark.triangle",
                    title: L("Computers snapshot: could not be read"),
                    message: why,
                    primaryAction: collectAction)
                .announced()
            case .filesNotRead(let lines):
                EmptyStateView(
                    systemImage: "exclamationmark.triangle",
                    title: L("A snapshot could not be read"),
                    message: lines.joined(separator: "\n"),
                    primaryAction: collectAction)
                .announced()
            case .everyMacLeftOut(let unread):
                EmptyStateView(
                    systemImage: "envelope",
                    title: L("Every Mac is left out"),
                    message: ([L("Every Mac in the inventory is unmanaged, and unmanaged devices are left out of this screen. The Devices list can show them.")]
                        + unread).joined(separator: "\n"),
                    primaryAction: opensDeviceList ? EmptyStateAction(
                        label: L("Open Devices"), icon: "desktopcomputer"
                    ) { OutreachView.everyMacQuery(macsLeftOut).open() } : nil
                )
                .announced(!unread.isEmpty)
            }
        }
    }
}

#if DEBUG
#Preview("Outreach") { pagePreview(OutreachView()) }

#Preview("Outreach: one Mac with no usable date") {
    // The demo fleet plus one Mac the source never dated: it sits in no tier, so the tiles add up
    // to the header's count and the header names the extra Mac.
    var undated = DeviceInventoryRecord.empty(id: "demo-undated", source: "demo")
    undated.name = "Demo-Undated"
    undated.serial = "DEMOUNDATED"
    return pagePreview(OutreachView(previewSnapshot: StaleDeviceService.snapshot(
        from: DemoData.outreachRecords + [undated], staleDays: 30,
        dataCollectedDate: DemoData.referenceDate)))
}

#Preview("Outreach: a 14-day stale rule") {
    // At 14 days the Offline tier is 15 to 42 days: its Days Since values are the stale colour,
    // none of them the recent green. Wider than the minimum page width, where the table scrolls
    // and the Days Since column is past its visible part.
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.staleDeviceDays = "14"
    return OutreachView(previewSnapshot: StaleDeviceService.snapshot(
        from: DemoData.outreachRecords, staleDays: 14,
        dataCollectedDate: DemoData.referenceDate))
        .environment(workspace)
        .frame(width: 1000, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Outreach: lists not read beside the table") {
    var snapshot = StaleDeviceService.snapshot(
        from: DemoData.outreachRecords, staleDays: 30,
        dataCollectedDate: DemoData.referenceDate)
    snapshot.unreadable = [
        "device-compliance": "Could not parse device-compliance.json",
        "patch-device-failures": "its folder is a link, a plain file or cannot be listed",
    ]
    return pagePreview(OutreachView(previewSnapshot: snapshot))
}

#Preview("Outreach: computers snapshot not read") {
    pagePreview(OutreachEmptyState(
        kind: .notRead("The newest computers snapshot holds null instead of a list\n"
            + "Device compliance report could not be read: Could not parse device-compliance.json"),
        demoMode: false, isCollecting: false, opensDeviceList: true,
        macsLeftOut: 0, collect: {}).padding(24))
}

#Preview("Outreach: another list not read") {
    pagePreview(OutreachEmptyState(
        kind: .filesNotRead([
            "Device compliance report could not be read: Could not parse device-compliance.json",
            "Patch failures could not be read: its folder is a link, a plain file or "
                + "cannot be listed",
        ]),
        demoMode: false, isCollecting: false, opensDeviceList: true,
        macsLeftOut: 0, collect: {}).padding(24))
}

#Preview("Outreach: every Mac left out") {
    pagePreview(OutreachEmptyState(
        kind: .everyMacLeftOut([
            "Device compliance report could not be read: Could not parse device-compliance.json",
        ]), demoMode: true, isCollecting: false, opensDeviceList: true,
        macsLeftOut: 4, collect: {}).padding(24))
}

#Preview("Outreach: no inventory") {
    pagePreview(OutreachEmptyState(
        kind: .noInventory, demoMode: false, isCollecting: false, opensDeviceList: true,
        macsLeftOut: 0, collect: {}).padding(24))
}
#endif
