import SwiftUI
import Charts

/// macOS DDM update-plan dashboard. Surfaces DDM update status, plan states,
/// and failure details from `pro report update-status` snapshots via
/// `UpdateStatusService`.
struct UpdatesView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: UpdateStatusService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// The caption: these figures count every device whatever the unmanaged switch says.
    @State private var wholeFleetNote: FleetScopeNote?
    /// Latest OS versions from cached SOFA feeds. Empty until the first collect that
    /// fetches SOFA — view renders nothing new when empty.
    @State private var sofaRows: [SOFAFeedService.OSFamilyRow] = []

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Operations"),
                title: L("OS Updates"),
                subtitle: subtitle,
                // The demo dataset is frozen on purpose; an age warning on it is noise.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: wholeFleetNote)
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("OS updates"))
            } else {
                // Shared StaleDataBanner surfaces snapshot freshness above the main content.
                // Suppressed in demo mode (the demo dataset is intentionally static and
                // not user-perceivably "stale"). Renders nothing when source is .fresh.
                if !workspace.demoMode {
                    CollectNowBanner(source: snapshot.cacheSource, tiers: [.inventory, .scan])
                    // Per-kind file dates are the honest per-screen signal here;
                    // digest-level collectionSources belongs on summary screens only.
                    FreshnessChipRow(
                        sourceDates: snapshot.sourceDates,
                        expectedKinds: Self.expectedKinds(snapshot)
                    )
                }
                switch Self.screenState(snapshot) {
                case .collectedNothing:
                    noUpdateDataState
                    UnreadableScanNote(snapshot: snapshot)
                case .neverCollected:
                    emptyState
                    UnreadableScanNote(snapshot: snapshot)
                case .summaryUnreadable:
                    unreadableSummaryState
                    UnreadableScanNote(snapshot: snapshot)
                case .data:
                    UnreadableScanNote(snapshot: snapshot)
                    kpiGrid
                    planStateCard
                    statusSummaryCard
                    if !snapshot.failedPlans.isEmpty {
                        failedPlansCard
                    }
                    if !snapshot.errorDevices.isEmpty {
                        errorDevicesCard
                    }
                    if !sofaRows.isEmpty {
                        sofaLatestCard
                    }
                }
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .wholeFleetCaption(note: $wholeFleetNote)
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    private var subtitle: String? { Self.subtitle(snapshot) }

    /// None when the tile shows a dash for the total (`totalStatusesText`).
    nonisolated static func subtitle(_ snapshot: UpdateStatusService.Snapshot) -> String? {
        snapshot.total >= snapshot.errorDevices.count ? subtitle(total: snapshot.total) : nil
    }

    /// `total` counts jamf-cli's update-status records, one per device and update (it
    /// fetches `/v1/managed-software-updates/update-statuses`), so it is not a device count.
    nonisolated static func subtitle(total: Int) -> String? {
        guard total > 0 else { return nil }
        return (total == 1 ? L("\(total) update status, one per device and update.") : L("\(total) update statuses, one per device and update."))
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source { loadedSource = nil; snapshot = .empty; sofaRows = [] }
        guard !workspace.demoMode else {
            snapshot = DemoData.updateStatus
            // SOFA rows come from the workspace's cache, which the demo never reads.
            sofaRows = []
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { () -> (UpdateStatusService.Snapshot, [SOFAFeedService.OSFamilyRow]) in
                let rows = (try? WorkspacePaths.dataDir(for: profile))
                    .map { SOFAFeedService.load(dataDir: $0, recording: false).rows } ?? []
                return (UpdateStatusService.load(profile: profile), rows)
            }
        ) else { return }
        snapshot = loaded.0
        sofaRows = loaded.1
        loadedSource = source
    }

    // MARK: - Computed values

    /// A plan count, or a dash when plans exist but their states were not reported.
    nonisolated static func plansText(_ count: Int?) -> String { count.map { "\($0)" } ?? "—" }

    /// The caption under a plan-state tile: its own wording, or why the tile shows a dash.
    nonisolated static func planTileSub(_ count: Int?, _ text: String) -> String {
        count == nil ? L("Plan states not reported") : text
    }

    /// From plan_state_summary — the same number the plan-state donut shows; nil when plans
    /// exist but no summary came with them. (The failedPlans array only exists after a
    /// --scan-failures run; counting it rendered "0 failing plans" next to a
    /// donut showing thousands of PlanFailed states.)
    private var failingPlansCount: Int? {
        snapshot.plansFailedFromStates
    }

    private var errorDevicesValue: String {
        snapshot.scanFailuresAvailable ? "\(snapshot.errorDevices.count)" : "—"
    }

    private var errorDevicesSubtitle: String {
        Self.errorDevicesCaption(
            available: snapshot.scanFailuresAvailable, unreadable: snapshot.scanFailuresUnreadable)
    }

    /// The Error Devices tile's caption: the scan's own, or why there is no count.
    nonisolated static func errorDevicesCaption(available: Bool, unreadable: Bool) -> String {
        if available { return L("Device-level failures") }
        return unreadable ? L("Failure scan could not be read") : L("Failure scan not run")
    }

    // MARK: - Sections

    private var noUpdateDataState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "arrow.triangle.2.circlepath",
                title: L("Jamf Pro reports no managed software updates"),
                message: L("The latest collection found no update statuses and no update plans, so there is nothing to chart here.")
            )
        }
    }

    /// The status summary could not be read, so the screen has nothing to chart: not a collect
    /// never run, which "No update status data yet" says.
    @ViewBuilder private var unreadableSummaryState: some View {
        if let refusal = snapshot.folderRefusal {
            ReadFailureCard(refusedFolder: refusal) { reloads += 1 }
        } else {
            Self.unreadableSummaryCard(
                profile: workspace.profile,
                action: workspace.collectEmptyAction(tiers: [.inventory, .scan]),
                announcement: Self.unreadableSummaryAnnouncement(snapshot))
        }
    }

    nonisolated static var unreadableSummaryMessage: String {
        L("The update status summary could not be read, so there is nothing to chart here. Collect again, or check that the data folder holds a readable file.")
    }

    /// The card's one announcement: what failed, how to fix it, and a failure scan not read
    /// either. Two posted at once cut each other off.
    nonisolated static func unreadableSummaryAnnouncement(
        _ snapshot: UpdateStatusService.Snapshot
    ) -> String {
        let failed = L("Update status could not be read")
        return (["\(failed). \(unreadableSummaryMessage)"]
            + [unreadableScanNote(snapshot)].compactMap { $0 }).joined(separator: " ")
    }

    /// What the notes say: nothing under the card that already says it.
    nonisolated static func notesAnnouncement(
        _ snapshot: UpdateStatusService.Snapshot
    ) -> String? {
        screenState(snapshot) == .summaryUnreadable
            ? nil : unreadableNotes(snapshot).joined(separator: " ")
    }

    /// Takes what it draws, so a preview can draw it: the screen loads its own snapshot.
    fileprivate static func unreadableSummaryCard(
        profile: String, action: EmptyStateAction?, announcement: String
    ) -> some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "exclamationmark.triangle",
                title: L("Update status could not be read"),
                message: unreadableSummaryMessage,
                commands: [EmptyStateView.collectCommand(
                    profile: profile,
                    kinds: ["update-status", "update-device-failures"])],
                primaryAction: action
            )
            .announces(announcement)
        }
    }

    /// The failure scan is on disk and could not be read, but the state shows no tile that would
    /// say so: no summary file (only the scan is there) or a summary that reports nothing.
    nonisolated static func unreadableScanNote(
        _ snapshot: UpdateStatusService.Snapshot
    ) -> String? {
        guard snapshot.scanFailuresUnreadable, screenState(snapshot) != .data else { return nil }
        return L("Failure scan could not be read")
    }

    /// The kinds the chips expect: one that could not be read and has no file date is not "never
    /// collected", so no chip is drawn for it and the note says what is wrong.
    nonisolated static func expectedKinds(_ snapshot: UpdateStatusService.Snapshot) -> [String] {
        let unread = [
            "update-status": snapshot.summaryUnreadable,
            "update-device-failures": snapshot.scanFailuresUnreadable,
        ]
        return ["update-status", "update-device-failures"].filter {
            snapshot.sourceDates[$0] != nil || unread[$0] != true
        }
    }

    /// The summary is on disk and could not be read. Under every state: a scan that stands in
    /// for it fills the tiles, and no tile says the summary is missing.
    nonisolated static func unreadableSummaryNote(
        _ snapshot: UpdateStatusService.Snapshot
    ) -> String? {
        snapshot.summaryUnreadable ? L("Status summary could not be read") : nil
    }

    /// What the notes view draws, in order.
    nonisolated static func unreadableNotes(_ snapshot: UpdateStatusService.Snapshot) -> [String] {
        [unreadableSummaryNote(snapshot), unreadableScanNote(snapshot)].compactMap { $0 }
    }

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "arrow.triangle.2.circlepath",
                title: L("No update status data yet"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or collect the Inventory and Scan tiers from the command line."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: ["update-status", "update-device-failures"])],
                primaryAction: workspace.collectEmptyAction(tiers: [.inventory, .scan])
            )
        }
    }

    private var kpiGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            StatTile(
                label: L("Update Statuses"),
                value: Self.totalStatusesText(snapshot),
                sub: L("One per device and update"),
                fillsHeight: true
            )
            // plan_total is every plan, completed and failed ones included (the
            // donut's percentages divide by it); "Plans Active" misnamed it.
            StatTile(
                label: L("Total Plans"),
                value: Self.totalPlansText(snapshot),
                sub: L("Update plans tracked"),
                fillsHeight: true
            )
            StatTile(
                label: L("Failing Plans"),
                value: Self.plansText(failingPlansCount),
                sub: Self.planTileSub(failingPlansCount, L("Failed or exception state")),
                fillsHeight: true
            )
            StatTile(
                label: L("Error Devices"),
                value: errorDevicesValue,
                sub: errorDevicesSubtitle,
                fillsHeight: true
            )
            .countHelp(.updateErrors)
            let completed = snapshot.plansCompletedFromStates
            StatTile(
                label: L("Plans Completed"),
                value: Self.plansText(completed),
                sub: Self.planTileSub(completed, L("Successfully finished")),
                fillsHeight: true
            )
        }
    }

    @ViewBuilder
    private var planStateCard: some View {
        if !snapshot.planStateBreakdown.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        SectionHeader(title: L("Plan State Distribution"))
                        PNPButton(
                            title: L("Export PNG"),
                            icon: "square.and.arrow.down",
                            style: .neutral,
                            size: .sm,
                            action: exportPlanStateDonut
                        )
                        .disabled(snapshot.planStateBreakdown.allSatisfy { $0.count == 0 })
                        .accessibilityLabel("Export plan state distribution chart as PNG")
                        .help("Save the update plan state distribution donut as a PNG image")
                    }
                    HStack(alignment: .top, spacing: 28) {
                        planStateDonut
                            .frame(width: 220, height: 220)
                        planStateLegend
                            .frame(maxWidth: 320, alignment: .leading)
                    }
                }
            }
        }
    }

    /// A file that does not report plan_total names its source and no count, where 0 would say
    /// no plans are tracked.
    nonisolated static func planStateFootnote(
        hasTotal: Bool, planTotal: Int, demo: Bool
    ) -> String {
        let source = FigureSource.named("pro report update-status", demo: demo)
        guard hasTotal else { return "Source: \(source)" }
        let plans = ExportText.counted(planTotal, "plan tracked", "plans tracked")
        return "Source: \(source) · \(plans)"
    }

    private func exportPlanStateDonut() {
        let slices = snapshot.planStateBreakdown
        let planTotal = snapshot.planTotal
        let hasTotal = snapshot.planTotalReported
        let result = DashboardChartExport.run(
            title: "Plan State Distribution",
            subtitle: "OS Updates",
            footnote: Self.planStateFootnote(
                hasTotal: hasTotal, planTotal: planTotal, demo: workspace.demoMode),
            suggestedFilename: DashboardChartExport.filename(for: "update-plan-states", profile: workspace.profile),
            percentFormat: percentFormat
        ) {
            UpdatesPlanStateDonutExport(slices: slices, planTotal: planTotal)
        }
        if case .failure(let error) = result {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    private var planStateDonut: some View {
        Chart(snapshot.planStateBreakdown.filter { $0.count > 0 }) { slice in
            SectorMark(
                angle: .value("Count", slice.count),
                innerRadius: .ratio(0.62),
                angularInset: 1.6
            )
            .foregroundStyle(Color(hex: slice.colorHex))
            .accessibilityLabel(UpdateStatusService.planStateDisplayName(slice.label))
            .accessibilityValue(
                slice.count == 1 ? L("\(slice.count) plan") : L("\(slice.count) plans"))
        }
        .chartLegend(.hidden)
        .accessibilityLabel("Update plan state distribution")
        .accessibilityChartDescriptor(
            SectorChartDescriptor(
                title: L("Update Plan State Distribution"),
                unit: "",
                slices: snapshot.planStateBreakdown.filter { $0.count > 0 }.map { slice in
                    SectorChartDescriptor.Slice(
                        label: UpdateStatusService.planStateDisplayName(slice.label),
                        value: Double(slice.count)
                    )
                }
            )
        )
    }

    private var planStateLegend: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(snapshot.planStateBreakdown) { slice in
                let name = UpdateStatusService.planStateDisplayName(slice.label)
                let share = PercentFormat.share(slice.count, of: snapshot.planTotal)
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(hex: slice.colorHex))
                        .frame(width: 12, height: 12)
                    Text(name)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                    Spacer()
                    Text("\(slice.count)")
                        .font(Theme.Fonts.mono(12, weight: .semibold))
                        .foregroundStyle(Theme.Colors.fg2)
                        .monospacedDigit()
                    Text(percentFormat.text(share))
                        .font(Theme.Fonts.mono(11))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .frame(minWidth: 56, alignment: .trailing)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Self.planLegendSpoken(name, count: slice.count, share: share, percentFormat))
            }
        }
    }

    @ViewBuilder
    private var statusSummaryCard: some View {
        if !snapshot.statusBreakdown.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: L("Update Status Summary"))
                    ForEach(snapshot.statusBreakdown) { slice in
                        statusBar(for: slice)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statusBar(for slice: UpdateStatusService.Snapshot.Slice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let share = PercentFormat.share(slice.count, of: snapshot.total)
            HStack {
                HStack(spacing: 4) {
                    let icon = Self.statusIcon(for: slice.label)
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(hex: slice.colorHex))
                    Text(ManagementDetail.displayValue(slice.label))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                }
                Spacer()
                Text(slice.count == 1 ? L("\(slice.count) status") : L("\(slice.count) statuses"))
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                Text(percentFormat.text(share))
                    .font(Theme.Fonts.mono(11, weight: .semibold))
                    .foregroundStyle(Color(hex: slice.colorHex))
                    .frame(minWidth: 56, alignment: .trailing)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.06))
                    // An unread share draws an empty track; the figure above reads the dash.
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(hex: slice.colorHex))
                        .frame(width: max(0, min(
                            geo.size.width, geo.size.width * (share ?? 0) / 100)))
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.statusSpoken(slice, of: snapshot.total, percentFormat))
    }

    static func statusIcon(for status: String) -> String {
        switch UpdateStatusService.statusKind(for: status) {
        case .installed: "checkmark.circle"
        case .inProgress: "arrow.triangle.2.circlepath"
        case .failed: "exclamationmark.triangle"
        case .other: "circle.fill"
        }
    }

    @ViewBuilder
    private var failedPlansCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: L("Failed Plans"),
                    trailing: failingPlansCount.map {
                        Self.failedPlansTrailing(listed: snapshot.failedPlans.count, failing: $0)
                    })
                if let failing = failingPlansCount, snapshot.failedPlans.count < failing {
                    Text("jamf-cli looks up a random sample of failing plans, not all of them. The Failing Plans tile counts every one.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Table(snapshot.failedPlans) {
                    TableColumn("Device") { plan in
                        Text(plan.name)
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                            .accessibilityLabel("\(plan.name), device name")
                    }
                    .width(min: 120, ideal: 120)

                    TableColumn("Serial") { plan in
                        Mono(text: plan.serial, size: 11)
                    }
                    .width(min: 80, ideal: 80)

                    TableColumn("OS Version") { plan in
                        Mono(text: plan.osVersion, size: 11)
                    }
                    .width(min: 80, ideal: 80)

                    TableColumn("State") { plan in
                        let state = UpdateStatusService.planStateDisplayName(plan.state)
                        Pill(text: state, tone: Self.pillTone(for: plan.state)).truncatingWithHelp()
                            .accessibilityLabel("State \(state)")
                    }
                    .width(min: 118, ideal: 118)

                    TableColumn("Action") { plan in
                        Text(ManagementDetail.displayValue(plan.action))
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                    }
                    .width(min: 80, ideal: 80)

                    TableColumn("Error") { plan in
                        Text(truncatedError(ManagementDetail.displayValue(plan.error)))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .lineLimit(1)
                            .help(plan.error)
                    }
                    .width(min: 150, ideal: 240)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let plan = snapshot.failedPlans.first(where: { $0.id == ids.first }),
                       !plan.serial.isEmpty {
                        Button(L("Copy Serial Number")) { SystemActions.copyToClipboard(plan.serial) }
                    }
                }
                .pageTableHeight(
                    rows: snapshot.failedPlans.count, columns: [120, 80, 80, 118, 80, 240])
            }
        }
    }

    @ViewBuilder
    private var errorDevicesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Error Devices"), trailing: L("\(snapshot.errorDevices.count) total"))
                Table(snapshot.errorDevices) {
                    TableColumn("Device") { device in
                        Text(device.name)
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                            .accessibilityLabel("\(device.name), device name")
                    }
                    .width(min: 120, ideal: 120)

                    TableColumn("Serial") { device in
                        Mono(text: device.serial, size: 11)
                    }
                    .width(min: 80, ideal: 80)

                    TableColumn("Status") { device in
                        Pill(text: ManagementDetail.displayValue(device.status), tone: .danger)
                            .truncatingWithHelp()
                            .accessibilityLabel("Status \(ManagementDetail.displayValue(device.status))")
                    }
                    .width(min: 80, ideal: 80)

                    TableColumn("Product Key") { device in
                        Mono(text: device.productKey, size: 10.5, color: Theme.Colors.fg2)
                    }
                    .width(min: 150, ideal: 150)

                    TableColumn("Updated") { device in
                        Text(formatDate(device.updated))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    .width(min: 100, ideal: 100)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let device = snapshot.errorDevices.first(where: { $0.id == ids.first }),
                       !device.serial.isEmpty {
                        Button(L("Copy Serial Number")) { SystemActions.copyToClipboard(device.serial) }
                    }
                }
                .pageTableHeight(
                    rows: snapshot.errorDevices.count, columns: [120, 80, 80, 150, 100])
            }
        }
    }

    // MARK: - Helpers

    /// jamf-cli's --scan-failures samples failing plans (max(10%, 100) by default).
    nonisolated static func failedPlansTrailing(listed: Int, failing: Int) -> String {
        listed < failing ? L("\(listed) sampled of \(failing)") : L("\(listed) total")
    }

    enum ScreenState: Equatable {
        /// A file was read and it holds no statuses and no plans.
        case collectedNothing
        /// No file was read. A file that reports no plan total is `.data` (a dash, not 0 plans).
        case neverCollected
        /// The status summary could not be read (a file that does not decode, or a data folder
        /// the app refused) and no scan puts totals on the screen.
        case summaryUnreadable
        case data
    }

    /// Which body the screen shows. Plans with no device statuses are data too: one failed plan
    /// and no statuses showed "No update status data yet" over a collect five hours old. A file
    /// that does not report plan_total is not "no plans" (`planTotalReported`).
    nonisolated static func screenState(_ snapshot: UpdateStatusService.Snapshot) -> ScreenState {
        // Failing devices and plans a scan listed are shown whatever its totals say.
        if !snapshot.errorDevices.isEmpty || !snapshot.failedPlans.isEmpty { return .data }
        let nothingReported = snapshot.total == 0 && snapshot.planTotal == 0
        // A summary that could not be read is neither of the empty states: a scan that stands in
        // with zero totals is not "Jamf Pro reports no managed software updates".
        if snapshot.summaryUnreadable, nothingReported { return .summaryUnreadable }
        if snapshot.collectedWithNoData { return .collectedNothing }
        return nothingReported && snapshot.planTotalReported ? .neverCollected : .data
    }

    /// The Total Plans tile's figure: a dash when the file did not report a plan total, where 0
    /// would claim there are no plans. So too for a total below the plans the scan listed: the
    /// two came from different files.
    nonisolated static func totalPlansText(_ snapshot: UpdateStatusService.Snapshot) -> String {
        snapshot.planTotalReported && snapshot.planTotal >= snapshot.failedPlans.count
            ? "\(snapshot.planTotal)" : "—"
    }

    /// The Update Statuses tile's figure, a dash for the same reason.
    nonisolated static func totalStatusesText(_ snapshot: UpdateStatusService.Snapshot) -> String {
        snapshot.total >= snapshot.errorDevices.count ? "\(snapshot.total)" : "—"
    }

    /// The pill for a plan state, read the way the donut and the tiles read it.
    static func pillTone(for state: String) -> Pill.Tone {
        let kind = UpdateStatusService.planStateKind(for: state)
        if kind == .completed { return .teal }
        return kind.isFailure ? .danger : .muted
    }

    /// The spoken line for a plan-state legend row; the share is left out when there is no total.
    /// A `String` is not looked up in the catalog, so the line goes through `L`, one whole
    /// sentence for one plan and one for several.
    nonisolated static func planLegendSpoken(
        _ name: String, count: Int, share: Double?, _ percentFormat: PercentFormat
    ) -> String {
        guard let share else {
            return count == 1 ? L("\(name), \(count) plan") : L("\(name), \(count) plans")
        }
        let percent = percentFormat.numberText(share)
        return count == 1
            ? L("\(name), \(count) plan, \(percent) percent")
            : L("\(name), \(count) plans, \(percent) percent")
    }

    /// The spoken line for a status bar; the share is left out when there is no total to divide.
    static func statusSpoken(
        _ slice: UpdateStatusService.Snapshot.Slice, of total: Int, _ percentFormat: PercentFormat
    ) -> String {
        let name = ManagementDetail.displayValue(slice.label)
        let count = slice.count
        guard let share = PercentFormat.share(count, of: total) else {
            return count == 1
                ? L("\(name) update status, \(count) update status")
                : L("\(name) update status, \(count) update statuses")
        }
        let percent = percentFormat.numberText(share)
        return count == 1
            ? L("\(name) update status, \(percent) percent, \(count) update status")
            : L("\(name) update status, \(percent) percent, \(count) update statuses")
    }

    private func truncatedError(_ error: String) -> String {
        error.count > 80 ? String(error.prefix(77)) + "..." : error
    }

    private func formatDate(_ dateString: String) -> String {
        guard let date = ISO8601Time.parse(dateString) else {
            return dateString
        }
        return Self.shortFormatter.string(from: date)
    }

    // Built once: this runs per table row, and neither is mutated after creation.
    nonisolated private static let shortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        // A formatter built per call read the zone at that moment; this one follows changes.
        formatter.timeZone = .autoupdatingCurrent
        return formatter
    }()

    // MARK: - SOFA OS Latest Versions

    /// Shows the latest OS version per platform from the cached SOFA feed.
    /// Renders only when SOFA data has been collected — no error state when absent.
    @ViewBuilder
    private var sofaLatestCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("OS Latest Versions"))
                ForEach(sofaRows, id: \.osFamily) { row in
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.osFamily)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Theme.Colors.fg)
                            Text(row.platform)
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(row.productVersion)
                                .font(Theme.Fonts.mono(12, weight: .semibold))
                                .foregroundStyle(Theme.Colors.fg)
                            if let days = row.daysSinceRelease {
                                Text("\(days)d ago")
                                    .font(Theme.Fonts.mono(10.5))
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            } else if !row.releaseDate.isEmpty {
                                Text(IssuesBlockText.day(row.releaseDate, yearUnlessCurrent: true))
                                    .font(Theme.Fonts.mono(10.5))
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        "\(row.osFamily): \(row.productVersion)" +
                        (row.daysSinceRelease.map { L(", released \($0) days ago") } ?? "")
                    )
                    if row.osFamily != sofaRows.last?.osFamily {
                        Divider()
                    }
                }
                Text("Source: SOFA (sofa.macadmins.io)")
                    .font(.caption2)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }
}

// MARK: - Export-only chart

/// Light-mode export rendering of the update plan state donut. Uses the
/// slice color hex values directly — they're already chosen for state
/// semantics (green completed / blue active / red failed).
private struct UpdatesPlanStateDonutExport: View {
    @Environment(\.percentFormat) private var percentFormat
    let slices: [UpdateStatusService.Snapshot.Slice]
    let planTotal: Int

    private var visibleSlices: [UpdateStatusService.Snapshot.Slice] {
        slices.filter { $0.count > 0 }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            Chart(visibleSlices) { slice in
                SectorMark(
                    angle: .value("Count", slice.count),
                    innerRadius: .ratio(0.62),
                    angularInset: 1.6
                )
                .foregroundStyle(Color(hex: slice.colorHex))
            }
            .chartLegend(.hidden)
            .frame(width: 260, height: 260)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(slices) { slice in
                    let share = PercentFormat.share(slice.count, of: planTotal)
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(hex: slice.colorHex))
                            .frame(width: 10, height: 10)
                        Text(UpdateStatusService.planStateDisplayName(slice.label))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0x111827))
                        Spacer(minLength: 6)
                        Text("\(slice.count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x111827))
                            .monospacedDigit()
                        Text(percentFormat.text(share))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x475569))
                            .frame(width: 50, alignment: .trailing)
                            .monospacedDigit()
                    }
                }
                if planTotal > 0 {
                    Text("Total: " + ExportText.counted(planTotal, "plan", "plans"))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0x475569))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The summary's note under every state, the scan's under the states with no tiles, where the
/// Error Devices caption is not drawn.
struct UnreadableScanNote: View {
    let snapshot: UpdateStatusService.Snapshot

    var body: some View {
        let notes = UpdatesView.unreadableNotes(snapshot)
        ForEach(notes, id: \.self) { note in
            // One announcement for them all: several at once cut each other off.
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                announcement: note == notes.first ? UpdatesView.notesAnnouncement(snapshot) : nil
            ) { Text(note) }
        }
    }
}

#if DEBUG
#Preview("Updates") { pagePreview(UpdatesView()) }

/// A failure scan and a summary on disk that could not be read. The screen loads its own
/// snapshot, so this draws the notes and the empty card alone.
#Preview("Updates: failure scan could not be read") {
    var snapshot = UpdateStatusService.Snapshot.empty
    snapshot.scanFailuresUnreadable = true
    snapshot.summaryUnreadable = true
    return VStack(alignment: .leading, spacing: 16) {
        UpdatesView.unreadableSummaryCard(
            profile: "demo",
            action: EmptyStateAction(label: "Collect now", icon: "arrow.down.circle") {},
            announcement: UpdatesView.unreadableSummaryAnnouncement(snapshot))
        UnreadableScanNote(snapshot: snapshot)
    }
    .padding(20)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// The Plans Completed tile when plan states were not reported, when none completed, and when
/// some did. Demo data always carries the states, so the dash is not reachable from the screen.
#Preview("Updates: plan tile states") {
    EqualHeightTileGrid(minTileWidth: 220) {
        ForEach([nil, 0, 656] as [Int?], id: \.self) { count in
            StatTile(
                label: L("Plans Completed"), value: UpdatesView.plansText(count),
                sub: UpdatesView.planTileSub(count, L("Successfully finished")),
                fillsHeight: true)
        }
    }
    .padding(20)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Updates: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(UpdatesView(), workspace: workspace)
}
#endif
