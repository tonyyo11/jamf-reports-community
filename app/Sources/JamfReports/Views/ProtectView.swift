import SwiftUI
import Charts

/// Jamf Protect telemetry dashboard. Surfaces overview KPIs, alerts, computer
/// agent health, and plans from `jamf-cli protect *` snapshots. Renders a
/// clear empty state when no Protect data exists (many tenants don't run Protect).
struct ProtectView: View {
    /// True on the Overview of a Jamf Protect-only workspace: the issues block draws above the
    /// content. The Jamf Protect sidebar row's page has none.
    var asOverview = false
    /// A match and its note drawn in place of the ones the load works out, so a preview can
    /// reach the cards the page's own task sets (`SecurityPostureView(pinned:)` does the same).
    var pinnedMatch: PinnedMatch?
    /// What demo mode shows; a preview passes another to draw a state demo data lacks.
    var demoSnapshot: ProtectDashboardService.Snapshot = DemoData.protectSnapshot

    struct PinnedMatch {
        var match: ProtectProCorrelation?
        var note: FleetScopeNote?
        /// Keeps only this many of the demo's computers, so the card below the grid is within a
        /// preview's reach (the demo grid is 524 rows).
        var computerRows: Int?
    }

    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: ProtectDashboardService.Snapshot = .empty
    /// The age bands and the ordered alerts for `snapshot`, made where it is decoded: both parse
    /// every alert's date, which a body would repeat on each render.
    @State private var alertViews = AlertViews.empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// Rises when `snapshot` lands, so the counts built from its rows start again.
    @State private var snapshotRevision = 0
    @State private var environment = EnvironmentProfiles.none
    @State private var showingConnect = false
    /// The "no Protect record" counts, built off the main actor from the store's devices.
    @State private var noRecord: ProtectPartModel.NoRecordLines?
    /// What the scope leaves out of the match share and the counts beside it.
    @State private var matchScopeNote: FleetScopeNote?
    /// The match over the Macs the scope keeps, as the summary records it; nil where the store's
    /// own match is the figure (`ProtectPartModel.matchUnderScope`).
    @State private var scopedMatch: ProtectProCorrelation?
    @State private var health: OverviewHealth?
    @State private var collecting = CollectingSignals()
    @State private var isCollecting = false

    /// Protect is connected to this workspace (`EnvironmentProfiles.protect`). Before 2.10
    /// the screen decided from snapshots on disk alone, so an unconnected workspace was told
    /// to run jamf-cli commands that write nothing into it.
    private var protectConnected: Bool {
        workspace.environmentProducts.has(.protect)
    }

    /// The collect-now banner and the freshness chips say when the data was fetched. A failed
    /// read has no date, so beside its error card they would say "never fetched" and offer a
    /// collect that cannot repair a folder the app refuses.
    static func showsFreshness(
        _ snapshot: ProtectDashboardService.Snapshot, connected: Bool, demoMode: Bool
    ) -> Bool {
        !demoMode && connected && snapshot.loadError == nil
    }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Protect"),
                title: L("Jamf Protect"),
                subtitle: subtitle,
                // The demo dataset is fixed; an age measured from today would grow
                // for as long as the demo stays open.
                lastModified: workspace.demoMode ? nil : headerDate
            )

            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("Jamf Protect data"))
            } else {
                if asOverview {
                    CollectingLine(
                        health: health, signals: collecting, isCollecting: isCollecting,
                        onCollect: collect, navigate: { navigate(to: $0) })
                    // The Jamf Protect rows would link to this page.
                    OverviewIssuesBlock(health: health, omitLinks: [.protectDashboard]) {
                        navigate(to: $0)
                    }
                }
                // Shared StaleDataBanner surfaces snapshot freshness above the main content.
                // Suppressed in demo mode (the demo dataset is intentionally static and
                // not user-perceivably "stale"). Renders nothing when source is .fresh.
                if Self.showsFreshness(
                    snapshot, connected: protectConnected, demoMode: workspace.demoMode) {
                    CollectNowBanner(source: snapshot.cacheSource, tiers: [.refresh])
                    // A tenant that doesn't run Protect at all has no expected
                    // kinds — every one of them would render a false-alarm "never"
                    // chip. Only assert expectations once Protect is detected;
                    // present-kind chips still show either way.
                    FreshnessChipRow(
                        sourceDates: snapshot.sourceDates,
                        expectedKinds: snapshot.isDetected ? [
                            "protect-overview", "protect-alerts", "protect-computers",
                            "protect-plans",
                        ] : []
                    )
                }

                // A data folder the rules refuse is not "not connected" or "no data yet".
                SnapshotReadStateView(
                    read: snapshot.screenRead,
                    failureTitle: L("Couldn't read Jamf Protect data"),
                    sentence: ProtectDashboardService.text(for:),
                    retry: { reloads += 1 },
                    notCollected: {
                        if protectConnected { emptyState } else { notConnectedState }
                    }
                ) { loaded in
                    if !loaded.unreadableKinds.isEmpty { unreadableBanner }
                    if loaded.isDetected { dataSections }
                }
            }
        }
        .tint(Theme.Colors.goldBright)
        .loadsOverviewHealth(into: $health, when: asOverview)
        .tracksCollecting(into: $collecting, when: asOverview)
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .task(id: noRecordKey) { await loadNoRecord() }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    private func collect() {
        guard !isCollecting else { return }
        isCollecting = true
        Task {
            // The collect this page's own banner runs: Jamf Protect has its own collect path.
            await workspace.runTierRefresh([.refresh])
            reloads += 1
            isCollecting = false
        }
    }

    private func navigate(to tab: Tab) {
        NotificationCenter.default.post(
            name: .navigateToTab, object: nil, userInfo: ["tab": tab.rawValue])
    }

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    private var subtitle: String? {
        // Protect runs on Macs only; School + Protect shows iPads beside this page.
        let covers = L("Covers: \("macOS")")
        guard snapshot.isDetected else { return covers }
        let severityAlertCount = snapshot.highAlerts + snapshot.mediumAlerts
            + snapshot.lowAlerts + snapshot.informationalAlerts
        // Protect covers 12 of the demo fleet's 524 Macs; say it is a pilot rather
        // than leave the gap to read as missing data.
        let computers = snapshot.totalComputers
        let computersPart: String? = computers == 0 ? nil : (workspace.demoMode
            ? L("Pilot: \(computers) of \(DemoData.totalDevices) Macs")
            : (computers == 1 ? L("\(computers) computer") : L("\(computers) computers")))
        let parts: [String] = [
            computersPart,
            !snapshot.alerts.isEmpty
                ? Self.alertCountText(total: snapshot.alerts.count, open: severityAlertCount) :
                (severityAlertCount > 0 ?
                 (severityAlertCount == 1 ? L("\(severityAlertCount) alert") : L("\(severityAlertCount) alerts")) : nil)
        ].compactMap { $0 }
        return ([covers] + parts).joined(separator: " • ")
    }

    /// The header counts every alert row, the severity chart only open ones; say both when
    /// they differ.
    nonisolated static func alertCountText(total: Int, open: Int) -> String {
        if open == total { return total == 1 ? L("\(total) alert") : L("\(total) alerts") }
        return total == 1 ? L("\(total) alert (\(open) open)") : L("\(total) alerts (\(open) open)")
    }

    /// The page is dated as the coverage row dates the match once the store has landed under
    /// the host; otherwise by the newest Protect file it read itself.
    private var headerDate: Date? {
        let store = workspace.fleetDevices
        return ProtectPartModel.headerDate(
            layerDates: store.layerDates, serviceDate: snapshot.snapshotDate,
            hasInventory: hasInventory, storeLoaded: store.state == .loaded).date
    }

    private var hasInventory: Bool { SecurityCoverage.hasInventory(workspace.environmentProducts) }

    // MARK: - Data loading

    struct AlertViews: Sendable {
        let ages: [ProtectDashboardService.AgeBandCount]?
        let recent: [ProtectAlertRow]
        static let empty = AlertViews(ages: nil, recent: [])

        init(ages: [ProtectDashboardService.AgeBandCount]?, recent: [ProtectAlertRow]) {
            self.ages = ages
            self.recent = recent
        }

        init(_ snapshot: ProtectDashboardService.Snapshot, asOf: Date?) {
            self.init(
                ages: ProtectDashboardService.openAlertAges(snapshot.alerts, asOf: asOf),
                recent: ProtectDashboardService.recentAlerts(snapshot.alerts))
        }
    }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        let profile = workspace.profile
        if loadedSource != source {
            loadedSource = nil
            snapshot = .empty
            alertViews = .empty
            environment = .none
        }
        // The demo's rows are drawn by the same code as a live tenant's, and its
        // counts are taken from those rows.
        if workspace.demoMode {
            snapshot = demoSnapshot
            alertViews = AlertViews(snapshot, asOf: DemoData.referenceDate)
            environment = .none
        } else {
            guard let loaded = await ScreenLoad.paint(
                stillCurrent: { source == dataSource },
                read: {
                    let snapshot = ProtectDashboardService.load(profile: profile)
                    return (snapshot, EnvironmentProfiles.read(workspace: profile),
                            AlertViews(snapshot, asOf: snapshot.sourceDates["protect-alerts"]))
                }
            ) else { return }
            snapshot = loaded.0
            environment = loaded.1
            alertViews = loaded.2
        }
        loadedSource = source
        snapshotRevision += 1
    }

    /// Changes when the workspace does, when the store lands different devices or a different
    /// withheld verdict, and when the Protect snapshot lands, so the counts follow each input
    /// they are made from.
    private var noRecordKey: String {
        let store = workspace.fleetDevices
        return ProtectPartModel.noRecordKey(
            source: dataSource, storeRevision: store.revision, storeLoaded: store.state == .loaded,
            withheld: store.layerWithheld[.protect], hasInventory: hasInventory,
            school: workspace.environmentProducts.isSchool,
            opensDeviceList: workspace.opensDeviceList, snapshotRevision: snapshotRevision)
    }

    /// Counts the Macs off the main actor: the store holds every device in the workspace. Until
    /// the store has loaded there are no counts, since 0 would read as "none are missing".
    private func loadNoRecord() async {
        let store = workspace.fleetDevices
        // Counts made before the snapshot landed would copy its empty rows.
        guard hasInventory, store.state == .loaded, loadedSource == dataSource else {
            noRecord = nil
            matchScopeNote = nil
            scopedMatch = nil
            return
        }
        let inputs = (
            devices: store.devices,
            inventory: workspace.environmentProducts.isSchool
                ? ProtectProCorrelation.Inventory.jamfSchool : .jamfPro,
            withheld: store.layerWithheld[.protect], opens: workspace.opensDeviceList,
            scope: store.fleetScope, protect: snapshot.computers, profile: workspace.profile,
            demoMode: workspace.demoMode)
        let key = noRecordKey
        guard let made = await ScreenLoad.paint(
            stillCurrent: { key == noRecordKey },
            read: {
                (ProtectPartModel.noRecordLines(
                    devices: inputs.devices, inventory: inputs.inventory,
                    withheldHours: inputs.withheld, opensDeviceList: inputs.opens,
                    hasInventory: true, scope: inputs.scope),
                 ProtectPartModel.matchUnderScope(
                    protect: inputs.protect, profile: inputs.profile, demoMode: inputs.demoMode,
                    school: inputs.inventory == .jamfSchool, devices: inputs.devices,
                    scope: inputs.scope))
            }
        ) else { return }
        noRecord = made.0
        scopedMatch = made.1.match
        matchScopeNote = made.1.note
    }

    // MARK: - Sections

    @ViewBuilder
    private var dataSections: some View {
        if snapshot.totalComputers > 0 || !snapshot.alerts.isEmpty {
            kpiGrid
        }
        if let health = snapshot.agentHealth {
            ProtectAgentsCard(health: health)
        }
        if !snapshot.alerts.isEmpty {
            alertsBySeverityCard
            openAlertAgeCard
            recentAlertsCard
        }
        if Self.showsAgentVersions(snapshot) {
            agentVersionCard
        }
        if !snapshot.computers.isEmpty {
            computersCard
            proMatchCard
        }
        if !snapshot.plans.isEmpty {
            plansCard
        }
    }

    /// A newest file is there but cannot be read: the rows it would hold are unknown, not zero.
    private var unreadableBanner: some View {
        InlineBanner(
            icon: "exclamationmark.triangle.fill", tone: .warn,
            action: InlineBannerAction(
                label: L("Refresh"), icon: "arrow.clockwise",
                help: L("Collect the Jamf Protect data again.")
            ) {
                Task {
                    await workspace.runTierRefresh([.refresh])
                    NotificationCenter.default.post(name: .refreshActiveTab, object: nil)
                }
            }
        ) {
            let kinds = snapshot.unreadableKinds
                .map { $0.replacingOccurrences(of: "protect-", with: "") }.joined(separator: ", ")
            Text(L("Could not be read: \(kinds). Refresh to collect it again; the file is named in Settings › Logging."))
        }
    }

    /// Connected, nothing collected yet: Protect follows each Jamf Pro or Jamf School collect.
    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "shield.lefthalf.filled",
                title: L("No Jamf Protect data yet"),
                message: L("Jamf Protect is connected. Its data arrives with the next collect: Refresh on the Overview, or the next scheduled run."),
                primaryAction: workspace.collectEmptyAction(tiers: [.refresh])
            )
        }
    }

    private var notConnectedState: some View {
        Card(padding: 24) {
            VStack(alignment: .leading, spacing: 12) {
                EmptyStateView(
                    systemImage: "shield.lefthalf.filled",
                    title: L("Jamf Protect is not connected"),
                    message: L("Connect Jamf Protect to this workspace with an API client from the Protect console. Its alerts, computers and plans are then collected with the workspace's data.")
                )
                PNPButton(title: L("Connect Jamf Protect"), icon: "link", style: .gold) {
                    showingConnect = true
                }
            }
        }
        .sheet(isPresented: $showingConnect, onDismiss: { reloads += 1 }) {
            ProductConnectSheetView(profileSlug: workspace.profile)
        }
    }

    /// The spoken line of a distribution bar; the percent is left out when there is no total.
    nonisolated static func distributionSpoken(
        _ stage: String, count: Int, total: Int, share: Double?, _ format: PercentFormat
    ) -> String {
        guard let share else { return L("\(stage): \(count) of \(total)") }
        let percent = format.numberText(share)
        return L("\(stage): \(count) of \(total), \(percent) percent")
    }

    /// The spoken line of an alert severity bar; the percent is left out when there is no total.
    nonisolated static func severitySpoken(
        _ label: String, count: Int, total: Int, share: Double?, _ format: PercentFormat
    ) -> String {
        guard let share else { return L("\(label) severity alerts: \(count) of \(total) total") }
        let percent = format.numberText(share)
        return L("\(label) severity alerts: \(count) of \(total) total, \(percent) percent")
    }

    @ViewBuilder
    private func distributionBar(stage: String, count: Int, total: Int) -> some View {
        let pct = PercentFormat.share(count, of: total)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(ManagementDetail.eventTypeValue(stage))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                Spacer()
                Text("\(count)")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg2)
                    .monospacedDigit()
                Text(percentFormat.text(pct))
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .frame(width: 48, alignment: .trailing)
                    .monospacedDigit()
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.Colors.hairline)
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.Colors.goldBright)
                        .frame(width: barFill(geometry.size.width, pct), height: 6)
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Self.distributionSpoken(stage, count: count, total: total, share: pct, percentFormat))
    }

    /// The card was the deep dive's; any workspace with Jamf Protect computers shows it.
    static func showsAgentVersions(_ snapshot: ProtectDashboardService.Snapshot) -> Bool {
        !snapshot.computers.isEmpty
    }

    private var agentVersionCard: some View {
        let versions = ProtectDashboardService.agentVersionDistribution(snapshot.computers)
        let total = versions.reduce(0) { $0 + $1.count }
        let shown = ProtectPartModel.agentVersionRows(versions)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Endpoint Agent Versions"), trailing: shown.note)
                if total == 0 {
                    Text("No Protect computers reporting agent version.")
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    VStack(spacing: 6) {
                        ForEach(shown.rows, id: \.version) { entry in
                            distributionBar(stage: entry.version, count: entry.count, total: total)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Open alerts by age

    // The ages are aged against the alerts file's own date; the demo's against its reference
    // date, not today's, so the card reads the same whenever the demo is open (see `load`).

    private var openAlertAgeCard: some View {
        let ages = alertViews.ages
        let open = snapshot.openAlertCount
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Open Alerts by Age"))
                if let ages {
                    if open == 0 {
                        Text("No open alerts. Resolved and AutoResolved alerts are not counted.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else {
                        VStack(spacing: 6) {
                            // "No date" appears only when an alert has none.
                            ForEach(ages.filter { $0.band != .noDate || $0.count > 0 },
                                    id: \.band) { entry in
                                distributionBar(
                                    stage: entry.band.label, count: entry.count, total: open)
                            }
                        }
                    }
                } else {
                    Text(L("Not collected"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                    Text(L("The alerts file has no date, so the age of an alert cannot be worked out."))
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    /// "3 of 12 (25%)": the share goes through `PercentFormat`, so a total of 0 prints a dash.
    private func countOfComputers(_ count: Int) -> String {
        Self.countOfComputers(count, of: snapshot.totalComputers, format: percentFormat)
    }

    static func countOfComputers(_ count: Int, of total: Int, format: PercentFormat) -> String {
        let share = PercentFormat.share(count, of: total)
        return L("\(count) of \(total) (\(format.text(share)))")
    }

    /// Tiles with and without a caption share a row, so the grid evens each row's height.
    private var kpiGrid: some View {
        EqualHeightTileGrid(minTileWidth: 220) {
            if snapshot.totalComputers > 0 {
                StatTile(
                    label: L("Total Computers"),
                    value: "\(snapshot.totalComputers)",
                    fillsHeight: true
                )
            }

            if snapshot.totalComputers > 0 {
                StatTile(
                    label: L("Web Protection"),
                    value: "\(snapshot.webProtectionActiveCount)",
                    sub: countOfComputers(snapshot.webProtectionActiveCount),
                    fillsHeight: true
                )
            }

            if snapshot.totalComputers > 0 {
                StatTile(
                    label: L("Full Disk Access"),
                    value: "\(snapshot.fullDiskAccessCount)",
                    sub: countOfComputers(snapshot.fullDiskAccessCount),
                    fillsHeight: true
                )
            }

            if snapshot.totalComputers > 0 {
                StatTile(
                    // Protect's live connection at collect time, not the agent being installed
                    // (the Security Score's agent factor, from a Jamf Pro EA).
                    label: L("Connected now"),
                    value: "\(snapshot.connectedCount)",
                    sub: L("\(snapshot.connectedCount) of \(snapshot.totalComputers), live connection when collected"),
                    fillsHeight: true
                )
            }

            if !snapshot.alerts.isEmpty {
                StatTile(
                    label: L("High Alerts"),
                    value: "\(snapshot.highAlerts)",
                    fillsHeight: true
                )
            }
        }
    }

    private var alertsBySeverityCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                let totalAlerts = snapshot.highAlerts + snapshot.mediumAlerts
                    + snapshot.lowAlerts + snapshot.informationalAlerts
                HStack {
                    SectionHeader(title: L("Open Alerts by Severity"))
                    if totalAlerts > 0 {
                        PNPButton(
                            title: L("Export PNG"),
                            icon: "square.and.arrow.down",
                            style: .neutral,
                            size: .sm,
                            action: exportAlertSeverityChart
                        )
                        .accessibilityLabel("Export alerts by severity chart as PNG")
                        .help("Save the alerts by severity bar chart as a PNG image")
                    }
                }
                if totalAlerts == 0 {
                    Text("No open alerts. Resolved and AutoResolved alerts are not counted.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                if totalAlerts > 0 {
                    VStack(spacing: 6) {
                        ForEach(Self.alertSeverityRows(
                            high: snapshot.highAlerts, medium: snapshot.mediumAlerts,
                            low: snapshot.lowAlerts, informational: snapshot.informationalAlerts)
                        ) { row in
                            alertSeverityBar(row, total: totalAlerts)
                        }
                    }
                }
            }
        }
    }

    /// One bar of the severity card and of its PNG export. The bar is told apart by `severity`:
    /// its glyph and colour come from it, and `label` is only the text shown, which another
    /// language translates.
    struct AlertSeverityRow: Identifiable, Equatable {
        let severity: Theme.Severity
        let count: Int
        var id: Theme.Severity { severity }

        var systemImage: String { severity.systemImage }

        var label: String {
            switch severity {
            case .critical: L("Critical")
            case .high: L("High")
            case .medium: L("Medium")
            case .low: L("Low")
            case .informational: L("Informational")
            }
        }
    }

    /// The bars to draw, most severe first, with no bar for a severity that has no alert.
    nonisolated static func alertSeverityRows(
        high: Int, medium: Int, low: Int, informational: Int
    ) -> [AlertSeverityRow] {
        [
            AlertSeverityRow(severity: .high, count: high),
            AlertSeverityRow(severity: .medium, count: medium),
            AlertSeverityRow(severity: .low, count: low),
            AlertSeverityRow(severity: .informational, count: informational),
        ].filter { $0.count > 0 }
    }

    nonisolated static func alertsFootnote(total: Int, demo: Bool) -> String {
        "Source: \(FigureSource.named("jamf-cli protect alerts", demo: demo)) · "
            + ExportText.counted(total, "open alert", "open alerts")
    }

    private func exportAlertSeverityChart() {
        let high = snapshot.highAlerts
        let medium = snapshot.mediumAlerts
        let low = snapshot.lowAlerts
        let informational = snapshot.informationalAlerts
        let total = high + medium + low + informational
        let result = DashboardChartExport.run(
            title: "Open Alerts by Severity",
            subtitle: "Jamf Protect",
            footnote: Self.alertsFootnote(total: total, demo: workspace.demoMode),
            suggestedFilename: DashboardChartExport.filename(for: "protect-alerts-by-severity", profile: workspace.profile),
            percentFormat: percentFormat
        ) {
            ProtectAlertsSeverityExport(
                high: high, medium: medium, low: low, informational: informational
            )
        }
        if case .failure(let error) = result {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    @ViewBuilder
    private func alertSeverityBar(_ row: AlertSeverityRow, total: Int) -> some View {
        let count = row.count
        let label = row.label
        let color = row.severity.inApp
        let pct = PercentFormat.share(count, of: total)

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: row.systemImage)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(color)
                    Text(label)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                }
                Spacer()
                Text("\(count)")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg2)
                    .monospacedDigit()
                Text(percentFormat.text(pct))
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .frame(width: 48, alignment: .trailing)
                    .monospacedDigit()
            }

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.Colors.hairline)
                        .frame(height: 6)

                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .frame(width: barFill(geometry.size.width, pct), height: 6)
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Self.severitySpoken(label, count: count, total: total, share: pct, percentFormat))
    }

    private var recentAlertsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: L("Recent Alerts"),
                    trailing: snapshot.alerts.count > 50
                        ? L("Showing 50 of \(snapshot.alerts.count)") : nil)

                let sortedAlerts = alertViews.recent

                if !sortedAlerts.isEmpty {
                    VStack(spacing: 0) {
                        alertHeaderRow
                        ForEach(Array(sortedAlerts.enumerated()), id: \.offset) { index, alert in
                            alertRow(alert, isLast: index == sortedAlerts.count - 1)
                        }
                    }
                }
            }
        }
    }

    /// The alert list's Severity and Status widths, shared by the headings and the rows. Each
    /// holds its widest pill with the icon it always draws: 124 and 128 for English
    /// "INFORMATIONAL" and "AUTO RESOLVED", wider for Brazilian "RESOLVIDO AUTOMATICAMENTE".
    nonisolated static func alertPillWidths(
        severities: [String] = ["high", "medium", "low", "informational"]
            .map(ManagementDetail.severityValue) + [L("Unknown")],
        statuses: [String] = [nil, "new", "inprogress", "resolved", "autoresolved"]
            .map(statusLabel)
    ) -> (severity: CGFloat, status: CGFloat) {
        let severity = PageTableMetrics.pillColumn(
            severities, floor: 124, glyph: true,
            icons: [Theme.Severity.high, .medium, .low, .informational].map(\.systemImage)
                + ["circle.fill"])
        let status = PageTableMetrics.pillColumn(
            statuses, floor: 128, glyph: true,
            icons: ["exclamationmark.circle", "magnifyingglass", "checkmark.circle", "info.circle"])
        return (severity, status)
    }

    /// Headings over the same widths as `alertRow`.
    private var alertHeaderRow: some View {
        let heading = { (title: String) in
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(Theme.Text.secondary)
        }
        let widths = Self.alertPillWidths()
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                heading(L("Severity")).frame(width: widths.severity, alignment: .leading)
                heading(L("Rule")).frame(maxWidth: .infinity, alignment: .leading)
                heading(L("Created")).frame(width: 80, alignment: .trailing)
                heading(L("Status")).frame(width: widths.status, alignment: .trailing)
            }
            .padding(.bottom, 6)
            .accessibilityHidden(true)
            Divider().background(Theme.Colors.hairline)
        }
    }

    /// The rule, as Protect names its analytics, over the event type and the host. A long
    /// list of analytics keeps one line; the whole text is on hover.
    private func alertRuleColumn(_ alert: ProtectAlertRow) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: alert.analytics ?? "—")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(alert.analytics ?? "")
            if let eventType = alert.eventType {
                Text(verbatim: ManagementDetail.eventTypeValue(eventType))
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .lineLimit(1)
            }
            if let host = alert.hostName {
                Text(host)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func alertRow(_ alert: ProtectAlertRow, isLast: Bool) -> some View {
        let widths = Self.alertPillWidths()
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Pills keep their full width, so each column fits its longest label:
                // INFORMATIONAL here, AUTO RESOLVED in the status column.
                severityPill(alert.severity)
                    .frame(width: widths.severity, alignment: .leading)

                alertRuleColumn(alert)

                // A missing date keeps its column, so the status pill stays in line.
                Text(alert.created.map(formatCreatedDate) ?? "—")
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .frame(width: 80, alignment: .trailing)

                statusPill(alert.status)
                    .frame(width: widths.status, alignment: .trailing)
            }
            .padding(.vertical, 8)

            if !isLast {
                Divider()
                    .background(Theme.Colors.hairline)
            }
        }
    }

    private func severityPill(_ severity: String?) -> some View {
        let text = severity.map(ManagementDetail.severityValue) ?? L("Unknown")
        let (tone, icon): (Pill.Tone, String) = {
            guard let sev = severity?.lowercased() else { return (.muted, "circle.fill") }
            if sev.contains("high") { return (Theme.Severity.high.pillTone, Theme.Severity.high.systemImage) }
            if sev.contains("medium") || sev.contains("med") { return (Theme.Severity.medium.pillTone, Theme.Severity.medium.systemImage) }
            if sev.contains("low") { return (Theme.Severity.low.pillTone, Theme.Severity.low.systemImage) }
            if sev.hasPrefix("info") {
                let info = Theme.Severity.informational
                return (info.pillTone, info.systemImage)
            }
            return (.muted, "circle.fill")
        }()

        return Pill(text: text, tone: tone, icon: icon)
            .accessibilityLabel("\(text) severity")
    }

    private func statusPill(_ status: String?) -> some View {
        let text = Self.statusLabel(status)
        let (tone, icon): (Pill.Tone, String) = {
            guard let stat = status?.lowercased() else { return (.muted, "info.circle") }
            switch stat {
            case "new": return (.warn, "exclamationmark.circle")
            case "inprogress": return (.gold, "magnifyingglass")
            case "resolved", "autoresolved": return (.teal, "checkmark.circle")
            default: return (.muted, "info.circle")
            }
        }()

        return Pill(text: text, tone: tone, icon: icon)
    }

    /// Status pill text: New/InProgress/Resolved/AutoResolved (Protect's real
    /// ALERT_STATUS values) get a spaced display form; anything else passes
    /// through unchanged; empty/nil is "Unknown".
    nonisolated static func statusLabel(_ status: String?) -> String {
        guard let status, !status.isEmpty else { return L("Unknown") }
        switch status.lowercased() {
        case "new": return L("New")
        case "inprogress": return L("In Progress")
        case "resolved": return L("Resolved")
        case "autoresolved": return L("Auto Resolved")
        default: return status
        }
    }

    private var computersCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Computers"))

                // Every computer, lazily: a large Protect tenant lists thousands.
                let computers = pinnedMatch?.computerRows.map {
                    Array(snapshot.computers.prefix($0))
                } ?? snapshot.computers
                if !computers.isEmpty {
                    // Measured once for the grid: each pill column builds symbol images and
                    // measures fonts, which a row cannot repeat on every redraw.
                    let pills = Self.computerPillWidths()
                    let text = Self.computerTextWidths(pills: pills)
                    LazyVStack(spacing: 0) {
                        computerHeaderRow(pills: pills, text: text)
                        ForEach(computers.indices, id: \.self) { index in
                            computerRow(
                                computers[index], isLast: index == computers.count - 1,
                                pills: pills, text: text)
                        }
                    }
                }
            }
        }
    }

    typealias ComputerPillWidths = (web: CGFloat, fullDiskAccess: CGFloat, connection: CGFloat)
    typealias ComputerTextWidths = (computer: CGFloat, plan: CGFloat)

    /// The agent columns' widths: Last Connection, Signatures and Last Disconnection.
    nonisolated static let computerAgentWidths: (
        lastConnection: CGFloat, signatures: CGFloat, lastDisconnection: CGFloat
    ) = (80, 56, 150)

    /// The space left of the agent line when it sits under the identity line: its columns and the
    /// 12 pt between them, 310 pt in all, start after the plan and never pass the card. Under
    /// the plain "after the plan" indent the English line (140 + 80 + 12 + 310) ran 11 pt past
    /// the card at `PageScaffold.minSupportedWidth`.
    nonisolated static func computerAgentIndent(text: ComputerTextWidths) -> CGFloat {
        let widths = computerAgentWidths
        let agent = widths.lastConnection + widths.signatures + widths.lastDisconnection + 2 * 12
        let card = PageTableMetrics.pageTableWidth - 2 * Theme.Metrics.cardPad
        return max(0, min(text.computer + text.plan + 12, card - agent))
    }

    /// The computers grid's three pill columns, each its widest pill with the glyph Differentiate
    /// Without Color adds: 92, 56 and 88 for English, wider for Spanish "SIN CONEXIÓN" or
    /// "DESCONOCIDO". Web Protection and Full Disk Access also show Unknown for a field Protect
    /// left out.
    nonisolated static func computerPillWidths(
        web: [String] = [L("Active"), L("Inactive"), L("Unknown")],
        fullDiskAccess: [String] = [L("Yes"), L("No"), L("Unknown")],
        connection: [String] = [L("Online"), L("Offline")]
    ) -> ComputerPillWidths {
        let icons = ["checkmark", "xmark"]
        return (
            PageTableMetrics.pillColumn(web, floor: 92, glyph: true, icons: icons),
            PageTableMetrics.pillColumn(fullDiskAccess, floor: 56, glyph: true, icons: icons),
            PageTableMetrics.pillColumn(connection, floor: 88, glyph: true))
    }

    /// The identity line's Computer and Plan widths: 140 and 80, less what the pill columns take
    /// past their English widths so the line still fits the card at `minSupportedWidth` (Spanish
    /// pills need 331 pt of the 483 the five columns share). Computer gives up width first, to
    /// 72, then Plan to 56; both truncate with their full text on hover.
    nonisolated static func computerTextWidths(
        pills: ComputerPillWidths
    ) -> ComputerTextWidths {
        let spacing: CGFloat = 4 * 12
        let rest = PageTableMetrics.pageTableWidth - 2 * Theme.Metrics.cardPad - spacing
            - pills.web - pills.fullDiskAccess - pills.connection
        // 72, not 96: macOS 15 measures Spanish pills about 7 pt wider than macOS 27 does.
        let computer = min(140, max(72, rest - 56))
        return (computer, min(80, max(56, rest - computer)))
    }

    /// Headings over the same widths as `computerRow`, on one line or two as the rows are; the
    /// pills and second-line values had no labels.
    private func computerHeaderRow(
        pills: ComputerPillWidths, text: ComputerTextWidths
    ) -> some View {
        let identity: [(String, CGFloat, Alignment)] = [
            (L("Computer"), text.computer, .leading), (L("Plan"), text.plan, .leading),
            (L("Web Protection"), pills.web, .center),
            (L("Full Disk Access"), pills.fullDiskAccess, .center),
            (L("Connection"), pills.connection, .center)
        ]
        let agent: [(String, CGFloat, Alignment)] = [
            (L("Last Connection"), Self.computerAgentWidths.lastConnection, .trailing),
            (L("Signatures"), Self.computerAgentWidths.signatures, .trailing),
            (L("Last Disconnection"), Self.computerAgentWidths.lastDisconnection, .leading)
        ]
        func cells(_ columns: [(String, CGFloat, Alignment)]) -> some View {
            ForEach(columns, id: \.0) { title, width, alignment in
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.Text.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(alignment == .center ? .center : .leading)
                    .frame(width: width, alignment: alignment)
            }
        }
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 12) { cells(identity); cells(agent) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .bottom, spacing: 12) { cells(identity) }
                    HStack(alignment: .bottom, spacing: 12) { cells(agent) }
                        .padding(.leading, Self.computerAgentIndent(text: text))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 6)
            .accessibilityHidden(true)
            Divider().background(Theme.Colors.hairline)
        }
    }

    private func computerRow(
        _ computer: ProtectComputerRow, isLast: Bool,
        pills: ComputerPillWidths, text: ComputerTextWidths
    ) -> some View {
        VStack(spacing: 0) {
            // Every column has a fixed width, about 830 pt in all. Where the page is narrower the
            // agent columns move to a second line under the plan, instead of the row pushing the
            // whole page wider than the window.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    computerIdentityColumns(computer, pills: pills, text: text)
                    computerAgentColumns(computer)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        computerIdentityColumns(computer, pills: pills, text: text)
                    }
                    HStack(spacing: 12) { computerAgentColumns(computer) }
                        .padding(.leading, Self.computerAgentIndent(text: text))
                }
            }
            // Every column is a fixed width, so on a wide card the row was centred and
            // started with empty space left of the name.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)

            if !isLast {
                Divider()
                    .background(Theme.Colors.hairline)
            }
        }
    }

    /// Name and OS, plan, Web Protection, Full Disk Access and connection: 504 pt in English.
    @ViewBuilder
    private func computerIdentityColumns(
        _ computer: ProtectComputerRow, pills: ComputerPillWidths, text: ComputerTextWidths
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(computer.hostName ?? L("Unknown"))
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
                .lineLimit(1)

            Text(computer.osString ?? L("Unknown OS"))
                .font(.caption.monospaced())
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
        .frame(width: text.computer, alignment: .leading)

        // A long plan name ("Protect NFR Threat Prevention") wrapped to three lines in 80 pt
        // and pushed the agent line down; two lines, with the whole name on hover.
        Text(computer.planName ?? "—")
            .font(.caption.monospaced())
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .lineLimit(2)
            .frame(width: text.plan, alignment: .leading)
            .help(computer.planName ?? "")

        // Each column holds its widest pill, UNKNOWN included (`computerPillWidths`).
        booleanPill(computer.webProtectionActive, trueLabel: L("Active"), falseLabel: L("Inactive"))
            .frame(width: pills.web, alignment: .center)
            .accessibilityLabel("Web Protection " + Self.spokenState(
                computer.webProtectionActive, trueWord: "active", falseWord: "inactive"))

        booleanPill(computer.fullDiskAccess, trueLabel: L("Yes"), falseLabel: L("No"))
            .frame(width: pills.fullDiskAccess, alignment: .center)
            .accessibilityLabel("Full Disk Access " + Self.spokenState(
                computer.fullDiskAccess, trueWord: "granted", falseWord: "denied"))

        connectionPill(computer.connectionStatus)
            .frame(width: pills.connection, alignment: .center)
    }

    /// Last connection, signatures version and last disconnection reason: 310 pt.
    @ViewBuilder
    private func computerAgentColumns(_ computer: ProtectComputerRow) -> some View {
        // A missing value keeps its column, so the columns after it stay in line.
        Text(computer.lastConnection.map(formatCreatedDate) ?? "—")
            .font(.caption2.monospaced())
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .frame(width: Self.computerAgentWidths.lastConnection, alignment: .trailing)

        Text(computer.signaturesVersionText ?? "—")
            .font(.caption.monospaced())
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .frame(width: Self.computerAgentWidths.signatures, alignment: .trailing)
            .accessibilityLabel(L("Signatures version"))

        Text(computer.lastDisconnectionReason.map(ManagementDetail.disconnectReasonValue) ?? "—")
            .font(.caption2.monospaced())
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: Self.computerAgentWidths.lastDisconnection, alignment: .leading)
            .accessibilityLabel(L("Last disconnection reason"))
    }

    // MARK: - Jamf Pro (or Jamf School) match

    private static let proMatchRowLimit = 50

    /// The match the store holds, or with the unmanaged switch on the one over the kept Macs that
    /// the summary records; the coverage row above counts the same one. A workspace with
    /// no inventory, or a list newer than its inventory by too much, draws a fixed line and reads
    /// nothing from the store.
    @ViewBuilder
    private var proMatchCard: some View {
        let store = workspace.fleetDevices
        let inventory = workspace.environmentProducts.isSchool
            ? ProtectProCorrelation.Inventory.jamfSchool : .jamfPro
        let card = ProtectPartModel.matchCard(
            hasInventory: hasInventory, withheldHours: store.layerWithheld[.protect])
        switch card {
        case .noInventory:
            fixedMatchCard(title: L("Inventory match"), text: card.text)
        case .withheld:
            fixedMatchCard(title: L("\(inventory.product) match"), text: card.text)
        case .fromStore:
            if store.state == .loaded,
               let match = pinnedMatch?.match ?? scopedMatch ?? store.protectCorrelation {
                storeMatchCard(match)
            }
        }
    }

    /// The pinned note when a preview pins one, else the one the load worked out.
    private var shownMatchNote: FleetScopeNote? { pinnedMatch.map(\.note) ?? matchScopeNote }

    private func fixedMatchCard(
        title: String, text: String?, note: FleetScopeNote? = nil
    ) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: title)
                if let text {
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                ScopeFootnote(note: note)
            }
        }
    }

    @ViewBuilder
    private func storeMatchCard(_ match: ProtectProCorrelation) -> some View {
        let product = match.inventory.product
        // No inventory record to match against: a workspace with Jamf Pro whose computers have
        // not been collected. The figures would all read 0.
        if match.inventorySize == 0 {
            fixedMatchCard(
                title: L("\(product) match"), text: Self.emptyInventoryText(match),
                note: shownMatchNote)
        } else {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: L("\(product) match"))
                    matchExperimentalNote(match.inventory)
                    Text(Self.matchSummary(match))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                    ForEach(Self.matchNotes(match), id: \.self) { note in
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    noRecordLines
                    Text(Self.matchFootnote)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                    Text(SecurityCoverageText.differsLine)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                    ScopeFootnote(note: shownMatchNote)
                    if !match.notInPro.isEmpty {
                        unmatchedList(
                            title: L("Not in \(product)"), total: match.notInPro.count,
                            rows: match.notInPro.prefix(Self.proMatchRowLimit).map {
                                ($0.hostName ?? L("Unknown"), $0.serial ?? "—")
                            })
                    }
                }
            }
        }
    }

    /// The Macs the match leaves out, as counts that open Devices. A zero count draws no line.
    @ViewBuilder
    private var noRecordLines: some View {
        if case .lines(let noRecord, let other)? = noRecord {
            if noRecord.n > 0 {
                countLine(ProtectPartModel.noRecordText(noRecord), noRecord.query)
            }
            if other.n > 0 {
                countLine(ProtectPartModel.noIdentifierText(other), other.query)
            }
        }
    }

    /// A link while it opens Devices, plain text without one.
    @ViewBuilder
    private func countLine(_ text: String, _ query: DeviceQuery?) -> some View {
        if let query {
            Button { query.open() } label: {
                HStack(spacing: 4) {
                    Text(text)
                    Image(systemName: "chevron.right").font(.caption2)
                        .accessibilityHidden(true)
                }
                .font(.footnote)
            }
            .buttonStyle(.plain)
            .help(L("Open Devices filtered to these devices."))
            .accessibilityHint(L("Opens Devices filtered to these devices."))
        } else {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    private func unmatchedList(
        title: String, total: Int, rows: [(name: String, serial: String)]
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(
                title: title,
                trailing: total > rows.count ? L("Showing \(rows.count) of \(total)") : nil,
                style: .headline)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    Text(row.name)
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.fg)
                        .lineLimit(1)
                    Spacer()
                    Text(row.serial)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    @ViewBuilder
    private func matchExperimentalNote(_ inventory: ProtectProCorrelation.Inventory) -> some View {
        if inventory == .jamfSchool {
            Text(Self.schoolMatchExperimentalText)
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    nonisolated static var schoolMatchExperimentalText: String {
        L("Experimental: Jamf Protect with Jamf School.")
    }

    nonisolated static func noInventoryText(
        _ inventory: ProtectProCorrelation.Inventory
    ) -> String {
        L("Collect \(inventory.product) inventory to match Protect computers to \(inventory.product).")
    }
    /// The line for a match with nothing to match against: the inventory was never collected,
    /// or the Unmanaged setting left out every Mac that could have matched, which collecting
    /// does not change. A kept Mac with no serial or UDID is not inventory either, and it is
    /// not left out, so the sentence then says which Macs the setting took.
    nonisolated static func emptyInventoryText(_ match: ProtectProCorrelation) -> String {
        guard match.leftOutSize > 0 else { return noInventoryText(match.inventory) }
        return match.noIdentifierRecords.isEmpty
            ? L("Every \(match.inventory.product) Mac was left out because unmanaged devices are left out, so there is nothing to match Protect computers to.")
            : L("Every \(match.inventory.product) Mac with a serial number or UDID was left out because unmanaged devices are left out, so there is nothing to match Protect computers to.")
    }
    nonisolated static var matchFootnote: String {
        L("Matched by hardware UUID or serial number, never by name.")
    }

    nonisolated static func matchSummary(_ match: ProtectProCorrelation) -> String {
        let many = match.protectCount != 1
        return (many ? L("\(match.matched) of \(match.protectCount) Protect computers match a \(match.inventory.product) computer.") : L("\(match.matched) of \(match.protectCount) Protect computer matches a \(match.inventory.product) computer."))
    }

    /// One line per nonzero count, singular or plural. The Macs with no Protect record are the
    /// linked count beside these, from the store.
    nonisolated static func matchNotes(_ match: ProtectProCorrelation) -> [String] {
        func protectLine(_ count: Int, one: String, many: String) -> String? {
            count == 0 ? nil
                : (count == 1 ? L("\(count) Protect computer \(one)") : L("\(count) Protect computers \(many)"))
        }
        let product = match.inventory.product
        return [
            protectLine(match.notInPro.count, one: L("has no \(product) record."),
                        many: L("have no \(product) record.")),
            protectLine(match.ambiguous,
                        one: L("matches more than one \(product) computer and is not counted."),
                        many: L("match more than one \(product) computer and are not counted.")),
            protectLine(match.duplicates,
                        one: L("repeats a matched \(product) computer and is counted once."),
                        many: L("repeat a matched \(product) computer and are counted once.")),
            protectLine(match.noIdentifier, one: L("reports no UUID or serial."),
                        many: L("report no UUID or serial.")),
        ].compactMap { $0 }
    }

    private func booleanPill(_ value: Bool?, trueLabel: String, falseLabel: String) -> some View {
        let state = Self.statePill(value, trueLabel: trueLabel, falseLabel: falseLabel)
        return Pill(text: state.text, tone: state.tone, icon: state.icon)
    }

    /// Protect omits a field it has no value for, so nil is "not reported", not the negative label.
    static func statePill(
        _ value: Bool?, trueLabel: String, falseLabel: String
    ) -> (text: String, tone: Pill.Tone, icon: String?) {
        switch value {
        case true?: return (trueLabel, .teal, "checkmark")
        case false?: return (falseLabel, .muted, "xmark")
        // No icon: the word alone is wider than the narrow Full Disk Access column.
        case nil: return (L("Unknown"), .muted, nil)
        }
    }

    /// VoiceOver wording for the same tri-state.
    static func spokenState(_ value: Bool?, trueWord: String, falseWord: String) -> String {
        switch value {
        case true?: return trueWord
        case false?: return falseWord
        case nil: return "unknown"
        }
    }

    private func connectionPill(_ status: String?) -> some View {
        let isConnected = ProtectDashboardService.isConnected(status)
        return Pill(
            text: isConnected ? L("Online") : L("Offline"),
            tone: isConnected ? .teal : .warn
        )
        .accessibilityLabel("\(isConnected ? L("Online") : L("Offline")) connection status")
    }

    // MARK: - Plans

    private var plansCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader(title: L("Plans"))
                    Spacer()
                    Pill(text: (snapshot.plans.count == 1 ? L("\(snapshot.plans.count) plan") : L("\(snapshot.plans.count) plans")),
                         tone: .muted)
                }
                VStack(spacing: 8) {
                    ForEach(Array(snapshot.plans.enumerated()), id: \.offset) { _, plan in
                        planRow(plan)
                    }
                }
                if let configuration = ProtectConfiguration.counts(plans: snapshot.plans) {
                    Divider()
                    configurationRows(configuration)
                }
            }
        }
    }

    private func configurationRows(_ configuration: ProtectConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            configurationRow(L("Plans with no USB control set"),
                             configuration.noUSBControl.map(Self.shareText)
                                ?? (configuration.reportsUSBControl
                                    ? L("Could not be read") : L("Not reported by this jamf-cli")))
            configurationRow(L("Plans with no prevent list"),
                             configuration.noPreventList.map(Self.shareText)
                                ?? L("Not reported by this jamf-cli (needs 1.37 or later)"))
            ForEach(ProtectSetAttachment.Kind.allCases, id: \.self) { kind in
                if let value = setAttachmentText(kind) {
                    configurationRow(setAttachmentLabel(kind), value)
                }
            }
            Text(L("Counts only; whether a plan needs these is your organization's call."))
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    /// The text for one set list, or nil when it was never collected (no row, as for a workspace
    /// that does not run the source).
    private func setAttachmentText(_ kind: ProtectSetAttachment.Kind) -> String? {
        switch snapshot.setAttachment?.reading(kind) {
        case nil, .notCollected: nil
        case .unreadable: L("Could not be read")
        case .counts(let met, let of)?: Self.shareText(.init(met: met, of: of))
        }
    }

    private func setAttachmentLabel(_ kind: ProtectSetAttachment.Kind) -> String {
        switch kind {
        case .analytic: L("Analytic sets used by no plan")
        case .storageControl: L("Removable storage control sets used by no plan")
        case .preventList: L("Prevent list sets used by no plan")
        }
    }

    private func configurationRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.fg)
            Spacer()
            Text(value)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.Colors.fg)
        }
    }

    nonisolated static func shareText(_ share: MobileSummary.Share) -> String {
        L("\(share.met) of \(share.of)")
    }

    @ViewBuilder
    private func planRow(_ plan: ProtectPlanRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(plan.name ?? L("Unnamed Plan"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                Spacer()
            }
            HStack(spacing: 10) {
                if let level = plan.logLevel, !level.isEmpty {
                    planTag(L("Log: \(level)"))
                }
                planTag(plan.autoUpdate == true ? L("Auto-update on") : L("Auto-update off"))
                planTag(Self.telemetryTag(plan.telemetry))
                Spacer()
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(plan.name ?? L("Unnamed plan")), \(Self.telemetryTag(plan.telemetry))")
    }

    /// Plan card telemetry tag: the assigned configuration's name, or "No telemetry".
    nonisolated static func telemetryTag(_ telemetry: String?) -> String {
        guard let telemetry, !telemetry.isEmpty else { return L("No telemetry") }
        return L("Telemetry: \(telemetry)")
    }

    private func planTag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospaced())
            .foregroundStyle(Theme.Text.tertiary(contrast))
    }

    // MARK: - Utilities

    private func formatCreatedDate(_ dateString: String) -> String {
        guard let date = ISO8601Time.parse(dateString) else { return L("Unknown") }

        // Demo ages are measured from the demo's own "now", not today's date.
        let now = workspace.demoMode ? DemoData.referenceDate : Date()
        let daysSince = Calendar.current.dateComponents([.day], from: date, to: now).day ?? 0

        if daysSince >= 60 {
            // For spans ≥60 days, use absolute date
            return Self.dayFormatter.string(from: date)
        } else {
            // For spans <60 days, use relative formatting
            return Localization.relative(date, to: now, named: false, abbreviated: true)
        }
    }

    // Built once: this runs per table row. Each is configured at creation and never mutated
    // after, so sharing is safe.
    nonisolated private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        // A formatter built per call read the zone at that moment; this one follows changes.
        formatter.timeZone = .autoupdatingCurrent
        return formatter
    }()
}

// MARK: - Export-only chart

/// Light-mode export rendering of the Protect alert severity bars. Hardcodes
/// light-mode-legible severity colors (orange/gold/teal/gray) — the
/// in-dashboard view uses Theme tokens which read poorly on the light export
/// canvas.
private struct ProtectAlertsSeverityExport: View {
    @Environment(\.percentFormat) private var percentFormat
    let high: Int
    let medium: Int
    let low: Int
    let informational: Int

    private var rows: [ProtectView.AlertSeverityRow] {
        ProtectView.alertSeverityRows(
            high: high, medium: medium, low: low, informational: informational)
    }

    private var total: Int { high + medium + low + informational }

    var body: some View {
        VStack(spacing: 10) {
            ForEach(rows) { row in
                let pct = PercentFormat.share(row.count, of: total)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(row.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.Chart.textPrimary)
                        Spacer(minLength: 6)
                        Text("\(row.count)")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(Theme.Chart.textPrimary)
                            .monospacedDigit()
                        Text(percentFormat.text(pct))
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.Chart.textSecondary)
                            .frame(width: 50, alignment: .trailing)
                            .monospacedDigit()
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Theme.Chart.borders)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(row.severity.export)
                                .frame(width: barFill(geo.size.width, pct))
                        }
                    }
                    .frame(height: 10)
                }
            }
            if total > 0 {
                HStack {
                    Spacer()
                    Text("Total: " + ExportText.counted(total, "alert", "alerts"))
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(Theme.Chart.textSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The filled part of a share bar: nothing for a share that could not be worked out, else at
/// least 2 points so a small share still shows.
func barFill(_ track: CGFloat, _ share: Double?) -> CGFloat {
    share.map { max(2, track * $0 / 100) } ?? 0
}

#if DEBUG
#Preview("Protect") { pagePreview(ProtectView()) }
/// The data folder is one the rules refuse: the error card, not "not connected" or "no data".
#Preview("Protect: data folder unreadable") {
    pagePreview(ProtectView(demoSnapshot: .failed(.folderNotUsed)))
}
/// Nothing collected yet: the empty state (the demo workspace has Protect connected).
#Preview("Protect: nothing collected yet") {
    pagePreview(ProtectView(demoSnapshot: .empty))
}
/// One kind did not read: its banner above the sections that did. The snapshot is what a load
/// gives when the alerts file does not read: no alert rows or counts, the kind named.
#Preview("Protect: one kind unreadable") {
    let demo = DemoData.protectSnapshot
    var snapshot = ProtectDashboardService.Snapshot(
        isDetected: true, overviewItems: demo.overviewItems, alerts: [],
        computers: demo.computers, plans: demo.plans, totalComputers: demo.totalComputers,
        webProtectionActiveCount: demo.webProtectionActiveCount,
        fullDiskAccessCount: demo.fullDiskAccessCount, connectedCount: demo.connectedCount,
        highAlerts: 0, mediumAlerts: 0, lowAlerts: 0, informationalAlerts: 0,
        sourceFile: demo.sourceFile, snapshotDate: demo.snapshotDate)
    snapshot.sourceDates = demo.sourceDates
    snapshot.agentHealth = demo.agentHealth
    snapshot.setAttachment = demo.setAttachment
    snapshot.unreadableKinds = ["protect-alerts"]
    return pagePreview(ProtectView(demoSnapshot: snapshot))
}

/// The demo part under the Security host, dark, at the minimum page width.
@MainActor
func protectPartPreview(
    unmanagedLeftOut: Bool = false, height: CGFloat = 1400, from top: CGFloat = 0
) -> some View {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = unmanagedLeftOut
    return PartHostView(selection: .constant(.protectDashboard))
        .environment(workspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: height)
        .offset(y: -top)
        .frame(
            width: PageScaffold<EmptyView>.minSupportedWidth, height: height - top,
            alignment: .top)
        .clipped()
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Jamf Protect") { protectPartPreview() }
#Preview("Jamf Protect: unmanaged left out") { protectPartPreview(unmanagedLeftOut: true) }
/// The match card in a state the page's own task sets, drawn from `pinnedMatch`: the page tall,
/// the store loaded as `PartHostView` loads it, shown from `top`.
@MainActor
func protectMatchPreview(
    _ pin: ProtectView.PinnedMatch, height: CGFloat = 3_400, from top: CGFloat = 1_700
) -> some View {
    let workspace = WorkspaceStore(demoMode: true)
    return ProtectView(pinnedMatch: pin)
        .environment(workspace)
        .task { await workspace.loadFleetDevices() }
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: height)
        .offset(y: -top)
        .frame(
            width: PageScaffold<EmptyView>.minSupportedWidth, height: height - top,
            alignment: .top)
        .clipped()
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Jamf Protect: every Mac left out") {
    protectMatchPreview(.init(
        match: ProtectProCorrelation(protectCount: 12, inventorySize: 0, leftOutSize: 31),
        note: FleetScopeNote(macsLeftOut: 31), computerRows: 3))
}
#Preview("Jamf Protect: match from the newest files") {
    protectMatchPreview(.init(
        match: ProtectProCorrelation(
            protectCount: 12, inventorySize: 40, leftOutSize: 3, matched: 10),
        note: FleetScopeNote(macsLeftOut: 3, readsNewestFiles: true), computerRows: 3))
}
/// The Computers grid, whose second line indents past the agent columns: the page drawn tall
/// and shown from the grid's top, so the render is not scaled down to fit.
#Preview("Jamf Protect: computers grid") {
    protectPartPreview(unmanagedLeftOut: true, height: 3_600, from: 2_350)
}
/// Unmanaged Macs left out, and the Macs kept have no serial number or UDID to match on: the
/// sentence says only the ones with an identifier were left out.
#Preview("Jamf Protect: kept Macs carry no identifier") {
    var match = ProtectProCorrelation(protectCount: 12, inventorySize: 0, leftOutSize: 31)
    match.noIdentifierRecords = [0, 1]
    return protectMatchPreview(.init(
        match: match, note: FleetScopeNote(macsLeftOut: 31), computerRows: 3))
}
#endif
