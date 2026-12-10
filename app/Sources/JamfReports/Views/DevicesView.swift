import SwiftUI
import AppKit
import Charts
import UniformTypeIdentifiers

struct DevicesView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot = DeviceInventorySnapshot.empty
    @State private var ddmSnapshot: DDMDeviceStatusService.Snapshot = .empty
    @State private var healthSnapshot: MDMCommandHealthService.Snapshot = .empty
    @State private var query = ""
    @State private var filter: DeviceFilter = .all
    @State private var selectedID: DeviceInventoryRecord.ID?
    @State private var staleDays = 30
    /// One-shot guard so the picker seeds from `thresholds.stale_device_days`
    /// on first appear, then stays user-adjustable for the session.
    @State private var didSeedStaleDays = false
    @State private var osFilter: String?
    /// True until the first read lands, so the first frame does not say nothing is collected.
    @State private var isLoading = true
    /// The `dataSource` `snapshot` was read for.
    @State private var loadedSource: String?
    @State private var deviceDetail: DeviceDetail?
    @State private var deviceDetailState: DeviceDetailState = .idle
    @State private var deviceDetailRequestKey = ""
    @State private var sortOrder = [KeyPathComparator(\DeviceSortRow.device.displayName)]
    @State private var isExportingCSV = false
    @State private var exportError: String?
    /// Per-device EA values for the configured security agent's column, keyed
    /// by lowercased device identifiers. Feeds the security-agent risk factor
    /// (v3.5's hardcoded "Nessus" check, now driven by security_agents config).
    @State private var agentStatusLookup: [String: String] = [:]
    /// Bumped whenever `snapshot` or `agentStatusLookup` is replaced, so the cached list and
    /// risk ratings rebuild on exactly the changes that can alter them.
    @State private var dataRevision = 0
    /// Bumped only when `snapshot` is replaced: what `Figures` are keyed on.
    @State private var snapshotRevision = 0
    /// Built off the main actor by `rebuildFigures`; read through `figuresToShow`.
    @State private var figuresState: FiguresState?
    @State private var listCache = ListCache()
    /// Per-kind newest-file dates for the freshness chip row (Devices merges
    /// several kinds; the snapshot's single generatedDate can't express that).
    @State private var sourceDates: [String: Date] = [:]
    // Tracks the Devices page width so the inventory table can hide low-priority
    // columns under 1200pt — avoids truncation on 13" displays.
    @State private var pageWidth: CGFloat = 1400
    /// The "Since last collect" count the list was opened from, and its Macs once compared.
    @State private var changeFilter: ChangeFilter?
    @State private var changeResult: ChangeFilterResult?
    @State private var changeMatch: ChangeMatch?
    @State private var changeRevision = 0
    @State private var changeNotInList: Int?
    /// The No prestage filter: the stamps the card counted from, the Macs today's lists name,
    /// and whether those lists replaced the card's.
    @State private var noPrestageStamps: EnrollmentSafetyNet.Stamps?
    @State private var noPrestageKeys: Set<String> = []
    @State private var noPrestageReplaced = false
    @State private var noPrestageRevision = 0
    @FocusState private var isSearchFocused: Bool

    private enum DeviceDetailState: Equatable {
        case idle
        case loading
        case loaded
        case unavailable(String)
    }

    private var activeSnapshot: DeviceInventorySnapshot {
        workspace.demoMode ? DemoData.deviceSnapshot : snapshot
    }

    enum DeviceFilter: String, CaseIterable, Identifiable {
        case all, stale, contactGap, binaryMissing, management, patch, security, priorityAction
        /// One control reading off, opened from the Security Posture tiles; not a segment.
        case fileVaultOff, sipOff, firewallOff, gatekeeperOff
        /// Enrolled Macs in no prestage, opened from the Management health card; not a segment.
        case noPrestage
        var id: String { rawValue }

        /// The filters the segmented bar offers; the others show as a chip instead.
        static let segments: [DeviceFilter] = allCases.filter {
            $0.offControl == nil && $0 != .noPrestage
        }

        /// The control a per-control filter keeps the Macs with off.
        var offControl: SecurityControl? {
            switch self {
            case .fileVaultOff: .fileVault
            case .sipOff: .sip
            case .firewallOff: .firewall
            case .gatekeeperOff: .gatekeeper
            default: nil
            }
        }

        /// The filter for Macs with `control` off.
        static func off(_ control: SecurityControl) -> DeviceFilter {
            switch control {
            case .fileVault: .fileVaultOff
            case .sip: .sipOff
            case .firewall: .firewallOff
            case .gatekeeper: .gatekeeperOff
            }
        }

        var label: String {
            switch self {
            case .all:            L("All")
            case .stale:          L("Stale")
            case .contactGap:     L("Contact gap")
            case .binaryMissing:  L("Binary missing")
            case .management:     L("Management")
            case .patch:          L("Patch")
            case .security:       L("Security")
            case .priorityAction: L("Priority")
            case .fileVaultOff:   L("FileVault off")
            case .sipOff:         L("SIP off")
            case .firewallOff:    L("Firewall off")
            case .gatekeeperOff:  L("Gatekeeper off")
            case .noPrestage:     L("No prestage")
            }
        }

        var icon: String {
            switch self {
            case .all:            "list.bullet"
            case .stale:          "clock.badge.exclamationmark"
            case .contactGap:     "wifi.exclamationmark"
            case .binaryMissing:  "shippingbox"
            case .management:     "gearshape.2"
            case .patch:          "square.and.arrow.down.badge.clock"
            case .security:       "lock.shield"
            case .priorityAction: "exclamationmark.triangle.fill"
            case .fileVaultOff, .sipOff, .firewallOff, .gatekeeperOff: "lock.open"
            case .noPrestage: "tray"
            }
        }

        /// The `.navigateToTab` userInfo key that carries a filter's raw value.
        static let userInfoKey = "devicesFilter"

        /// The post that opens Devices with this filter applied.
        func navigationUserInfo() -> [String: String] {
            ["tab": Tab.devices.rawValue, Self.userInfoKey: rawValue]
        }

        /// The filter a navigation asks Devices to open with: only a post to Devices carries
        /// one, so a request meant for another tab cannot wait for a later visit.
        static func pending(from userInfo: [AnyHashable: Any]?, destination: Tab) -> String? {
            guard destination == .devices else { return nil }
            return userInfo?[userInfoKey] as? String
        }

        init?(deepLink raw: String?) {
            guard let raw, let filter = Self(rawValue: raw) else { return nil }
            self = filter
        }
    }

    /// True when the table sits beside the detail panel at a width too narrow to show every
    /// inventory column at full fidelity. Drives the responsive Device + User column behavior.
    /// Under the panel the table has the whole page, so it is never compact.
    private var isCompact: Bool {
        pageWidth < 1200 && Self.detailFitsBeside(pageWidth: pageWidth)
    }

    /// True when the User column is left out: beside the detail panel, and on a page too narrow
    /// for all eight columns (about 875 pt of table, 990 pt of page), where Risk was cut off
    /// behind a sideways scrollbar. The user is still in the detail panel and the CSV.
    private var hidesUser: Bool { isCompact || pageWidth < 990 }

    /// The User column's widths: a sliver when it is left out (the column is empty then), else flexible.
    private var userColumnWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        hidesUser ? (8, 8, 8) : (90, 130, nil)
    }

    /// One label column for every detail-panel section. Fixed rather than a minimum,
    /// so LAST INVENTORY (the widest label, about 102 pt) no longer pushes its value
    /// past the others.
    static let detailLabelWidth: CGFloat = 112

    private var dataKey: DataKey {
        DataKey(
            dataRevision: dataRevision, demoMode: workspace.demoMode, staleDays: staleDays,
            agentConnectedValue: configuredAgent?.connectedValue, warningDays: certWarningDays,
            hourBucket: Int(Date().timeIntervalSince1970 / 3600))
    }

    /// The filtered, sorted list: rebuilt only when `ListKey`'s inputs change, so a redraw
    /// that changes none of them (a selection, a resize) reuses it.
    private var derivedList: DerivedList {
        let data = dataKey
        let key = ListKey(
            data: data, query: query, osFilter: osFilter, filter: filter, sortOrder: sortOrder,
            change: changeFilter, changeRevision: changeRevision,
            management: Self.managementKey(filter: filter, state: figuresState),
            noPrestageRevision: noPrestageRevision)
        return listCache.list(for: key) {
            Self.buildRows(
                devices: activeSnapshot.devices, query: query, osFilter: osFilter, filter: filter,
                sortOrder: sortOrder, policy: activeSnapshot.securityPolicy, staleRule: staleRule,
                contactGapDays: activeSnapshot.contactGapDays, now: evaluationDate,
                needsManagementAttention: { management?.needsAttention($0) ?? false },
                // A Mac with no serial is never in the finding, which keys on serials.
                inNoPrestage: { [noPrestageKeys] in
                    HardwareEncryption.serialKey($0.serial).map(noPrestageKeys.contains) ?? false
                },
                changeKeep: changeFilter.map { _ in
                    Self.changeKeep(changeResult, match: changeMatch)
                },
                searchableText: { listCache.searchableText(of: $0, key: data) },
                risk: { priorityRisk(for: $0, key: data) })
        }
    }

    /// The demo's own "now", so its Macs read the same here as on the Audit card.
    private var evaluationDate: Date { Self.evaluationDate(demoMode: workspace.demoMode) }

    nonisolated static func evaluationDate(demoMode: Bool) -> Date {
        demoMode ? DemoData.referenceDate : Date()
    }

    /// `thresholds.cert_warning_days`, which the MDM profile warning window follows.
    private var certWarningDays: Int {
        max(Int(workspace.configState.certWarningDays) ?? ManagementHealth.defaultWarningDays, 1)
    }

    private var figuresKey: FiguresKey {
        FiguresKey(
            snapshotRevision: snapshotRevision, demoMode: workspace.demoMode,
            staleDays: staleDays, warningDays: certWarningDays,
            hourBucket: Int(Date().timeIntervalSince1970 / 3600))
    }

    /// This snapshot's figures, or nil while they are built.
    private var figures: Figures? { Self.figuresToShow(figuresState, for: figuresKey).figures }

    /// False while a rebuild for a new stale window, hour or warning days is under way.
    private var staleFiguresCurrent: Bool {
        Self.figuresToShow(figuresState, for: figuresKey).ruleCurrent
    }

    /// The Management filter's findings: the newest built for this snapshot, so the rows keep
    /// their last set while a rebuild runs and are rebuilt when it lands (`ListKey.management`).
    private var management: ManagementHealth? { figures?.management }

    /// `Figures` walk every Mac several times (about 0.65 s at 6,000), so they are built off
    /// the main actor and published only while the key they were built for is still current.
    private func rebuildFigures(for key: FiguresKey) async {
        guard figuresState?.key != key else { return }
        let snapshot = activeSnapshot
        let rule = staleRule
        let warningDays = certWarningDays
        let now = evaluationDate
        guard let built = await ScreenLoad.paint(
            // Kept for the same snapshot even when the hour moved meanwhile: publishing it
            // redraws the view, whose new task id then rebuilds for the new hour
            // (`ruleCurrent` keeps the stale count off until that lands).
            stillCurrent: { figuresKey.sameSnapshot(as: key) },
            read: { Figures(snapshot: snapshot, rule: rule, warningDays: warningDays, now: now) }
        ) else { return }
        figuresState = FiguresState(key: key, figures: built)
    }

    private var filteredDevices: [DeviceInventoryRecord] { derivedList.devices }

    private var sortedRows: [DeviceSortRow] { derivedList.rows }

    /// Applies the filter another screen asked for (`DeviceFilter.pending`) once, on appear or
    /// when a post arrives while Devices is already showing.
    private func applyPendingFilter() {
        if let raw = workspace.pendingDevicesFilter {
            workspace.pendingDevicesFilter = nil
            if let requested = DeviceFilter(deepLink: raw) {
                filter = requested
                endChangeFilter()
            }
            noPrestageStamps = workspace.pendingSafetyNetStamps
                .flatMap(EnrollmentSafetyNet.Stamps.init(json:))
            workspace.pendingSafetyNetStamps = nil
        }
        if let raw = workspace.pendingChangeFilter {
            workspace.pendingChangeFilter = nil
            guard let requested = ChangeFilter(json: raw) else { return }
            filter = .all
            osFilter = nil
            query = ""
            // The same count again keeps its result: the comparison task would not restart.
            guard requested != changeFilter else { return }
            changeResult = nil
            changeMatch = nil
            changeNotInList = nil
            changeFilter = requested
            changeRevision += 1
        }
    }

    private func endChangeFilter() {
        guard changeFilter != nil else { return }
        changeFilter = nil
        changeResult = nil
        changeMatch = nil
        changeNotInList = nil
        changeRevision += 1
    }

    /// The comparison's inputs: a new filter, workspace or rule starts it again.
    private struct ChangeTaskID: Hashable {
        var source: String
        var filter: ChangeFilter?
        var staleDays: Int
        var staleBasis: [String]
        var fileVaultFingerprint: String
    }

    /// The rule and policy the collect counted with: the loaded inventory's, which come from
    /// the same config.yaml read (`ReportConfig.staleRule`, `resolvedSecurityPolicy`), never the
    /// Config screen's text. Nil until the inventory of this workspace has loaded.
    private var changeRule: (rule: StaleRule, policy: SecurityControlPolicy)? {
        guard workspace.demoMode || loadedSource == dataSource else { return nil }
        let snapshot = activeSnapshot
        return (StaleRule(days: snapshot.staleDays, basis: snapshot.staleBasis),
                snapshot.securityPolicy)
    }

    private var changeTaskID: ChangeTaskID {
        let rule = changeRule
        return ChangeTaskID(
            source: dataSource, filter: changeFilter, staleDays: rule?.rule.days ?? -1,
            staleBasis: rule?.rule.basis.map(\.rawValue) ?? [],
            fileVaultFingerprint: rule?.policy.fileVaultFingerprint ?? "")
    }

    /// Compares the count's two snapshots off the main actor; a result lands only while the
    /// same filter and workspace are on screen.
    private func resolveChange() async {
        // A workspace switch clears the filter in the same update; let that land first.
        await Task.yield()
        // Waits for the inventory, whose rule the comparison uses; the task id changes when it lands.
        guard let filter = changeFilter, let rule = changeRule, !Task.isCancelled else { return }
        let source = dataSource
        if changeResult != nil {
            changeResult = nil
            changeMatch = nil
            changeNotInList = nil
            changeRevision += 1
        }
        let result = await workspace.resolveChangeFilter(
            filter, rule: rule.rule, policy: rule.policy)
        guard result.outcome != .cancelled, changeFilter == filter, source == dataSource
        else { return }
        changeResult = result
        if case .macs(let keys) = result.outcome { changeMatch = ChangeMatch(keys) }
        changeRevision += 1
        updateChangeNotInList()
    }

    /// Counted only against a loaded inventory, so it never reads every Mac as missing.
    private func updateChangeNotInList() {
        guard let changeMatch, workspace.demoMode || loadedSource == dataSource else {
            changeNotInList = nil
            return
        }
        changeNotInList = changeMatch.unmatchedCount(in: activeSnapshot.devices)
    }

    /// The segmented bar: choosing a segment ends a change list.
    private var filterSelection: Binding<DeviceFilter> {
        Binding(get: { filter }, set: { filter = $0; endChangeFilter() })
    }

    /// The one rating of a Mac, from `RiskScoringService`: the Risk pill, the detail panel,
    /// the Priority filter and the CSV all read it. Kept in `listCache` until the data, the
    /// stale window or the agent column changes, so a redraw rates no Mac again.
    private func priorityRisk(for device: DeviceInventoryRecord) -> DeviceRisk {
        priorityRisk(for: device, key: dataKey)
    }

    private func priorityRisk(for device: DeviceInventoryRecord, key: DataKey) -> DeviceRisk {
        listCache.risk(of: device, key: key) {
            RiskScoringService.risk(
                for: device, agentCheck: agentCheck(for: device),
                policy: activeSnapshot.securityPolicy, staleRule: staleRule, now: evaluationDate)
        }
    }

    /// The first security agent with a column, which the agent risk factor follows.
    private var configuredAgent: ConfigSecurityAgent? {
        workspace.configState.securityAgents.first {
            !$0.column.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// The device's status against the tenant's configured security agent, or
    /// nil when no agent is configured / no EA value exists for this device.
    private func agentCheck(for device: DeviceInventoryRecord) -> RiskScoringService.SecurityAgentCheck? {
        guard !agentStatusLookup.isEmpty, let agent = configuredAgent else { return nil }
        let keys = [device.serial, device.jamfID ?? "", device.name]
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        guard let value = keys.compactMap({ agentStatusLookup[$0] }).first else { return nil }
        return .init(value: value, connectedValue: agent.connectedValue)
    }

    private var selectedDevice: DeviceInventoryRecord? {
        let list = derivedList
        return list.device(withID: selectedID) ?? list.devices.first
    }

    private var deviceDetailTaskID: String {
        guard !workspace.demoMode,
              let selectedDevice,
              let lookup = detailLookupID(for: selectedDevice) else {
            return "\(workspace.profile)|\(workspace.demoMode)|none"
        }
        return "\(workspace.profile)|\(lookup)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                // Devices had no freshness surface before 2.6; add the shared
                // Collect banner + per-kind chips. Per-kind file dates are the
                // honest signal here — digest collectionSources is summary-only.
                if !workspace.demoMode {
                    CollectNowBanner(
                        source: CacheSource.from(
                            snapshotDate: activeSnapshot.generatedDate, kind: "computers"
                        ),
                        tiers: [.inventory]
                    )
                    FreshnessChipRow(
                        sourceDates: sourceDates,
                        expectedKinds: [
                            "computers", "device-compliance",
                            "patch-device-failures", "patch-status",
                        ]
                    )
                }
                if let err = exportError {
                    Button { exportError = nil } label: {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.danger)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Dismisses this message")
                }
                if !workspace.demoMode && activeSnapshot.devices.isEmpty && !isLoading {
                    if activeSnapshot.warnings.isEmpty {
                        emptyState
                    } else {
                        deviceErrorState
                    }
                } else {
                    controls
                    if filter == .noPrestage, noPrestageReplaced {
                        Text(L("The data this list came from has been replaced; showing today's"))
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                    }
                    summary
                    if let changeFilter {
                        DevicesChangeFilterBanner(
                            filter: changeFilter, result: changeResult,
                            notInList: changeNotInList, onClear: endChangeFilter)
                    }
                    inventoryAndDetail
                }
            }
            .padding(EdgeInsets(top: Theme.Metrics.pagePadTop,
                                leading: Theme.Metrics.pagePadH,
                                bottom: Theme.Metrics.pagePadBottom,
                                trailing: Theme.Metrics.pagePadH))
        }
        // The scroll view's own width: the content's width would include a side-by-side
        // layout's minimums and keep the panel beside the table on a narrow page.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            pageWidth = width
        }
        .onAppear {
            guard !didSeedStaleDays else { return }
            didSeedStaleDays = true
            let configured = workspace.configState.staleRule.days
            staleDays = min(max(configured, AppConstants.staleDaysMin), AppConstants.staleDaysMax)
        }
        .onChange(of: workspace.pendingDevicesFilter, initial: true) { applyPendingFilter() }
        .onChange(of: workspace.pendingChangeFilter, initial: true) { applyPendingFilter() }
        .onChange(of: dataSource) {
            workspace.pendingChangeFilter = nil
            endChangeFilter()
        }
        .onChange(of: dataRevision) { updateChangeNotInList() }
        .task(id: changeTaskID) { await resolveChange() }
        .task(id: noPrestageTaskID) { await resolveNoPrestage() }
        .task(id: figuresKey) { await rebuildFigures(for: figuresKey) }
        .task(id: dataSource) {
            await reload()
        }
        .task(id: deviceDetailTaskID) {
            await loadSelectedDeviceDetail()
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
            isSearchFocused = true
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search computers")
    }

    /// The table with the detail panel beside it when the page is wide enough for both, and
    /// the panel under it when not. Squeezed beside a 360 pt panel the table was narrower than
    /// its columns and ran underneath it, hiding the Risk column and the legend.
    @ViewBuilder
    private var inventoryAndDetail: some View {
        let sidePanels = VStack(spacing: 14) {
            detailPanel(selectedDevice)
            osDistributionCard
            sourceCard
        }
        if Self.detailFitsBeside(pageWidth: pageWidth) {
            HStack(alignment: .top, spacing: 14) {
                inventoryTable
                sidePanels.frame(width: Self.detailPanelWidth)
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                inventoryTable
                sidePanels
            }
        }
    }

    nonisolated static let detailPanelWidth: CGFloat = 360
    private nonisolated static let panelGap: CGFloat = 14
    /// The widths of the inventory table's columns at their minimums, plus room for the
    /// cell padding between them.
    nonisolated static let minInventoryTableWidth: CGFloat = 700

    /// Whether the table keeps `minInventoryTableWidth` with the panel beside it. `pageWidth`
    /// includes the page padding, as the width the view measures does.
    nonisolated static func detailFitsBeside(pageWidth: CGFloat) -> Bool {
        let content = pageWidth - 2 * Theme.Metrics.pagePadH
        return content - panelGap - detailPanelWidth >= minInventoryTableWidth
    }

    private var header: some View {
        PageHeader(
            kicker: isLoading ? L("Loading inventory") : L("Detailed Inventory · \(activeSnapshot.generatedAt)"),
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigateToOverview() })],
            title: L("Computers"),
            subtitle: L("\(activeSnapshot.totalDevices) records · \(workspace.profile)"),
            // The demo dataset is frozen on purpose; an age warning on it is noise.
            lastModified: workspace.demoMode ? nil : activeSnapshot.generatedDate,
            wrapsTrailing: true
        ) {
            HStack(spacing: 8) {
                staleDaysPicker
                PNPButton(title: L("Refresh"), icon: "arrow.clockwise") {
                    Task { await reload() }
                }
                .help("Reload computer inventory from the cached jamf-cli snapshots.")
                PNPButton(
                    title: isExportingCSV ? L("Exporting…") : L("Export CSV"),
                    icon: "square.and.arrow.up",
                    style: .neutral
                ) {
                    Task { await exportFilteredCSV() }
                }
                .disabled(workspace.demoMode || isExportingCSV || filteredDevices.isEmpty)
                .help(workspace.demoMode
                      ? DemoData.liveOnlyHelp
                      : L("Export the currently filtered computer list to a CSV file"))
            }
        }
    }

    /// Stale-days picker — see `EditableNumberStepper` for the input shape.
    private var staleDaysPicker: some View {
        EditableNumberStepper(
            value: $staleDays,
            range: AppConstants.staleDaysMin...AppConstants.staleDaysMax,
            prefix: L("Stale"),
            suffix: "d",
            label: L("Stale after days"),
            help: L("Computers with no \(staleRule.basisPhrase) for more than this many days are flagged stale.")
        )
    }

    private func navigateToOverview() {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: ["tab": Tab.overview.rawValue]
        )
    }

    /// One row when it fits; otherwise the search field sits above the filters. At the
    /// minimum window width the single row was wider than the page and pushed the sidebar
    /// off the window.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                searchField
                filterControls
            }
            VStack(alignment: .leading, spacing: 10) {
                searchField
                HStack(spacing: 10) {
                    filterControls
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.Colors.fgMuted)
            TextField("Search computers", text: $query)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg)
                .focused($isSearchFocused)
                .accessibilityLabel("Search computers")
        }
        .padding(.horizontal, 10)
        .frame(width: 260, height: 30)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius)
                .strokeBorder(
                    isSearchFocused ? Theme.Colors.gold.opacity(0.6) : Theme.Colors.hairlineStrong,
                    lineWidth: isSearchFocused ? 1 : 0.5
                )
                .motionSafeAnimation(.easeInOut(duration: 0.2), value: isSearchFocused)
        )
    }

    @ViewBuilder
    private var filterControls: some View {
        SegmentedControl(
            selection: filterSelection,
            options: DeviceFilter.segments.map { ($0, $0.label, $0.icon) }
        )

        if let control = filter.offControl {
            filterChip(label: filter.label, hint: L("Show all computers, not only those with \(control.displayName) off")) {
                filter = .all
                endChangeFilter()
            }
        }
        if filter == .noPrestage {
            filterChip(label: filter.label, hint: L("Show all computers, not only those in no prestage")) {
                filter = .all
            }
        }

        if let osFilter {
            Button {
                self.osFilter = nil
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                    Mono(text: osFilter, color: Theme.Colors.goldBright)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Theme.Colors.gold.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
        }

        Spacer()

        let isFiltered = filteredDevices.count < activeSnapshot.devices.count
        HStack(spacing: 6) {
            if isFiltered {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.Colors.goldBright)
            }
            Pill(
                text: L("\(filteredDevices.count) shown"),
                tone: isFiltered ? .gold : .muted
            )
        }
    }

    /// A removable chip for a filter the segmented bar does not offer.
    private func filterChip(label: String, hint: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                Mono(text: label, color: Theme.Colors.goldBright)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.Colors.gold.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(hint)
        .accessibilityHint(hint)
    }

    /// Filters the table to what a tile counts: the search and the macOS chip are cleared so
    /// the rows are exactly the tile's set.
    private func show(_ requested: DeviceFilter) {
        filter = requested
        osFilter = nil
        query = ""
        endChangeFilter()
    }

    private var summary: some View {
        EqualHeightTileGrid(minTileWidth: 200) {
            StatTile(label: L("Computers"), value: "\(activeSnapshot.totalDevices)",
                     sub: activeSnapshot.isDemo ? L("Demo inventory") : L("Current workspace"),
                     fillsHeight: true,
                     action: { show(.all) },
                     actionHint: L("Shows every computer in the table below"))
            StatTile(label: L("Stale"),
                     value: staleFiguresCurrent
                         ? (figures.map { "\($0.staleCount)" } ?? "—") : "—",
                     sub: staleTileSub,
                     fillsHeight: true,
                     action: { show(.stale) },
                     actionHint: L("Filters the table below to stale Macs"))
            StatTile(label: L("Patch Issues"),
                     value: figures.map { "\($0.patchIssueCount)" } ?? "—",
                     sub: L("\(activeSnapshot.patchTitles.count) patch titles"),
                     fillsHeight: true,
                     action: { show(.patch) },
                     actionHint: L("Filters the table below to Macs with patch failures"))
            // Inert: the value is a share of Macs with FileVault on, which no filter lists.
            StatTile(label: L("FileVault"),
                     value: Self.fileVaultTileValue(figures?.fileVaultPercent),
                     sub: fileVaultTileSub, fillsHeight: true)
        }
    }

    /// The stale rule in words, plus the Macs it leaves out because their Jamf binary is
    /// missing (`BinaryMissing`).
    private var staleTileSub: String {
        let rule = L(">\(staleDays) days since \(staleRule.basisPhrase)")
        let missing = figures?.binaryMissingCount ?? 0
        return missing == 0 ? rule : L("\(rule) · \(missing) without the Jamf binary not counted")
    }

    /// "—" when no Mac's FileVault value reads as on or off.
    nonisolated static func fileVaultTileValue(_ percent: Double?) -> String {
        PercentFormat.whole.text(percent)
    }

    /// Macs the hardware rule took out of the gaps are named, so the share and the gap
    /// count do not look as if they disagree.
    private var fileVaultTileSub: String {
        guard let figures else { return "" }
        // A dash over a gap count read as FileVault's gaps; say why there is no share.
        guard figures.fileVaultPercent != nil else { return L("No Mac reports FileVault") }
        let gaps = figures.securityGapCount
        let moved = figures.fileVaultOffHardwareEncryptedCount
        // "97 security gaps" under "FileVault 99%" read as FileVault's own gaps.
        guard moved > 0 else { return L("\(gaps) gaps across all security controls") }
        return L("\(gaps) gaps across all security controls · \(moved) more hardware-encrypted, FileVault off")
    }

    private var inventoryTable: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                // Beside the table's detail panel the card can be too narrow for the
                // title and legend on one row; the legend then drops below the title
                // instead of hyphenating its words.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        SectionHeader(title: L("Computer Inventory"))
                        Spacer()
                        riskLegend
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: L("Computer Inventory"))
                        riskLegend
                    }
                }
                .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
                Divider().background(Theme.Colors.hairlineStrong)

                Table(sortedRows, selection: $selectedID, sortOrder: $sortOrder) {
                    // Device collapses to single line under 1200pt; full name + model
                    // line is preserved on roomier windows where it earns the height.
                    // The model string remains accessible via the detail panel and the
                    // row's textSelection — no popover added to keep table scroll perf.
                    TableColumn("Computer", value: \.device.displayName) { row in
                        let device = row.device
                        if isCompact {
                            Text(device.displayName)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.Colors.fg)
                                .lineLimit(1)
                                .textSelection(.enabled)
                                .help(device.model.isEmpty ? device.source : device.model)
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.displayName)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Theme.Colors.fg)
                                    .textSelection(.enabled)
                                Text(device.model.isEmpty ? device.source : device.model)
                                    .font(.caption)
                                    .foregroundStyle(.cellSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .width(min: 140, ideal: 140)
                    TableColumn("Serial", value: \.device.serial) { row in
                        Mono(text: row.device.displaySerial)
                            .textSelection(.enabled)
                    }
                    .width(min: 100, ideal: 100, max: 140)
                    TableColumn("macOS", value: \.device.osVersion) { row in
                        Mono(text: row.device.osVersion.isEmpty ? L("Unknown") : row.device.osVersion)
                    }
                    .width(min: 64, ideal: 64, max: 96)
                    // Empty when left out, so it keeps a sliver rather than a share of the row.
                    TableColumn(hidesUser ? "" : "User", value: \.device.user) { row in
                        if !hidesUser {
                            Text(row.device.user.isEmpty ? "Unassigned" : row.device.user)
                                .font(.footnote)
                                .foregroundStyle(.cellSecondary)
                                .lineLimit(1)
                        }
                    }
                    .width(
                        min: userColumnWidth.min, ideal: userColumnWidth.ideal,
                        max: userColumnWidth.max)
                    TableColumn("Last Check-in", value: \.contactDays) { row in
                        let device = row.device
                        HStack(spacing: 4) {
                            if isStale(device) {
                                Image(systemName: "clock.badge.exclamationmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.Colors.warn)
                                    .accessibilityLabel("Stale")
                            }
                            Mono(text: lastContactLabel(device),
                                 color: isStale(device) ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
                        }
                    }
                    .width(min: 90, ideal: 90, max: 160)
                    TableColumn("Patch", value: \.patchFailures) { row in patchPill(row.device) }
                        .width(min: 60, ideal: 60, max: 90)
                    TableColumn("Security", value: \.securityGaps) { row in
                        securityIndicators(for: row.device)
                    }
                        .width(min: 70, ideal: 70, max: 90)
                    // Wide enough for the longest band, Critical.
                    TableColumn("Risk", value: \.riskScore) { row in
                        riskPill(priorityRisk(for: row.device).level)
                    }
                    .width(min: 84, ideal: 84, max: 110)
                }
                .frame(minHeight: 430)
                .scrollContentBackground(.hidden)
                .overlay {
                    // A filter that matches nothing otherwise leaves blank zebra rows. An
                    // empty inventory (still loading, or none) is not a filter result.
                    if filteredDevices.isEmpty && !activeSnapshot.devices.isEmpty {
                        EmptyStateView(
                            systemImage: "line.3.horizontal.decrease.circle",
                            title: L("No matching computers"),
                            message: L("No inventory rows match the current filters.")
                        )
                        .padding(24)
                    }
                }
                .contextMenu(forSelectionType: DeviceInventoryRecord.ID.self) { selection in
                    if let id = selection.first, let device = activeSnapshot.devices.first(where: { $0.id == id }) {
                        Button(L("Copy Name")) {
                            SystemActions.copyToClipboard(device.displayName)
                        }
                        Button(L("Copy Serial Number")) {
                            SystemActions.copyToClipboard(device.serial)
                        }
                        Button(L("Copy User Email")) {
                            SystemActions.copyToClipboard(device.email.isEmpty ? device.user : device.email)
                        }
                        if let url = consoleURL(for: device) {
                            Button(L("Open in Jamf Pro")) {
                                SystemActions.open(url)
                            }
                            .disabled(workspace.demoMode)
                        }
                    }
                }
            }
        }
    }

    /// The Jamf Pro console page of a computer, or nil without a Jamf ID or a server URL.
    private func consoleURL(for device: DeviceInventoryRecord) -> URL? {
        device.numericJamfID.flatMap { workspace.consoleURL(forComputerID: $0) }
    }

    private var riskLegend: some View {
        WrappingRow(spacing: 8) {
            legendDot(color: Theme.Colors.danger, label: DeviceRisk.Level.critical.displayLabel)
            legendDot(color: Theme.Colors.warn, label: DeviceRisk.Level.high.displayLabel)
            legendDot(color: Theme.Colors.gold, label: DeviceRisk.Level.medium.displayLabel)
            legendDot(color: Theme.Colors.fgMuted, label: DeviceRisk.Level.low.displayLabel)
            legendDot(color: Theme.Colors.ok, label: DeviceRisk.Level.clean.displayLabel)
        }
    }

    private func detailPanel(_ device: DeviceInventoryRecord?) -> some View {
        Card(padding: 18) {
            if let device {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                SectionHeader(title: device.displayName)
                                CopyButton(text: device.displayName, what: L("computer name"))
                            }
                            HStack(spacing: 6) {
                                Mono(text: device.displaySerial, color: Theme.Colors.goldBright)
                                    .textSelection(.enabled)
                                if !device.serial.isEmpty {
                                    CopyButton(text: device.serial, what: L("serial number"))
                                }
                            }
                        }
                        Spacer()
                        riskPill(priorityRisk(for: device).level)
                    }

                    detailSection(L("Inventory"), rows: [
                        (L("Model"), device.model),
                        ("macOS", device.osVersion),
                        (L("Managed"), device.managedState),
                        (L("Last check-in"), Self.timestampText(device.lastContact)),
                        (L("Last inventory"), Self.timestampText(device.lastInventory)),
                        (L("Last contact"), Self.contactText(device)),
                        (L("Contact gap"), contactGap(of: device)?.label ?? ""),
                        (L("User"), userLabel(device)),
                        (L("Department"), device.department),
                        (L("Site"), device.site),
                    ])

                    binaryMissingSection(for: device)

                    managementSection(for: device)

                    securitySection(for: device)

                    priorityRiskSection(for: device)

                    scanSections(for: device)

                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: L("Patch"))
                        if device.patchFailures.isEmpty {
                            PatchClearPill()
                                .id("patch-clear-\(device.id)")
                        } else {
                            ForEach(device.patchFailures) { failure in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(failure.title)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Theme.Colors.fg)
                                    HStack(spacing: 6) {
                                        Pill(text: failure.status, tone: .warn)
                                        if !failure.latestVersion.isEmpty {
                                            Mono(text: failure.latestVersion)
                                        }
                                        if !failure.date.isEmpty {
                                            Mono(text: failure.date)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }

                    liveDeviceDetailSection(for: device)

                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Mono(text: device.source)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(device.source)
                        Spacer()
                        if let url = consoleURL(for: device) {
                            PNPButton(
                                title: L("Open in Jamf Pro"), icon: "arrow.up.right.square",
                                size: .sm
                            ) {
                                SystemActions.open(url)
                            }
                            .disabled(workspace.demoMode)
                            .help(workspace.demoMode
                                  ? DemoData.liveOnlyHelp
                                  : L("Open this computer's record in the Jamf Pro console."))
                        }
                    }
                }
                .textSelection(.enabled)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: L("No Computer Selected"))
                    Text("No inventory rows match the current filters.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    @ViewBuilder
    private func liveDeviceDetailSection(for device: DeviceInventoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: L("jamf-cli Detail"))
                Spacer()
                if workspace.demoMode {
                    Pill(text: L("Live mode only"), tone: .muted)
                } else if case .loading = deviceDetailState {
                    Pill(text: L("Loading"), tone: .gold)
                } else if case .loaded = deviceDetailState {
                    Pill(text: L("Loaded"), tone: .teal, icon: "checkmark")
                } else if case .unavailable = deviceDetailState {
                    Pill(text: L("Unavailable"), tone: .warn)
                }
            }

            if workspace.demoMode {
                Text(L("Available with a live profile."))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            } else {
                switch deviceDetailState {
                case .idle:
                    Text("Select a computer to load jamf-cli detail.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Loading computer detail")
                        Text("Loading computer detail...")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                case .loaded:
                    if let deviceDetail {
                        jamfDetailSections(deviceDetail)
                    }
                case .unavailable(let message):
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.warn)
                }
            }
        }
    }

    private func jamfDetailSections(_ detail: DeviceDetail) -> some View {
        // All sections render — the panel sits inside the page-level ScrollView, so
        // truncating here previously dropped sections (e.g. Policy History) silently.
        VStack(alignment: .leading, spacing: 12) {
            ForEach(detail.sections) { section in
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: section.title)
                    ForEach(section.items.prefix(8)) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            // A zero-width space after each underscore lets
                            // INSTALLED_APPLICATION_LIST wrap between words, not mid-word.
                            Text(item.label.replacingOccurrences(of: "_", with: "_\u{200B}"))
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .frame(width: Self.detailLabelWidth, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ManagementDetail.statusValue(item.value))
                                    .font(.footnote)
                                    .foregroundStyle(Theme.Colors.fg2)
                                    .lineLimit(3)
                                if !item.note.isEmpty {
                                    Mono(text: item.note, size: 10.5,
                                         color: Theme.Text.tertiary(contrast))
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                    }
                    if section.items.count > 8 {
                        Mono(text: L("+ \(section.items.count - 8) more"), size: 10.5)
                    }
                }
            }
            ForEach(detail.warnings, id: \.self) { warning in
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.warn)
            }
        }
    }

    private var osDistributionCard: some View {
        let osDistribution = figures?.osDistribution ?? []
        return Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader(title: L("macOS Versions"))
                    Spacer()
                    Pill(text: figures.map { "\($0.osDistribution.count)" } ?? "—", tone: .muted)
                }

                if figures == nil {
                    ProgressView().controlSize(.small)
                } else if osDistribution.isEmpty {
                    Text("No OS data available.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    Chart(osDistribution.prefix(6)) { item in
                        BarMark(
                            x: .value("Computers", item.count),
                            y: .value("Version", item.version)
                        )
                        .foregroundStyle(Color(hex: item.colorHex))
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading) {
                            AxisValueLabel()
                                .font(Theme.Fonts.mono(10))
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                    .frame(height: 150)
                    .accessibilityChartDescriptor(BarDistributionChartDescriptor(
                        title: L("macOS Version Distribution"),
                        unit: L(" computers"),
                        bars: osDistribution.prefix(6).map {
                            .init(label: $0.version, value: Double($0.count))
                        }
                    ))

                    VStack(spacing: 0) {
                        ForEach(osDistribution.prefix(5)) { item in
                            Button {
                                osFilter = osFilter == item.version ? nil : item.version
                            } label: {
                                HStack {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Color(hex: item.colorHex))
                                        .frame(width: 9, height: 9)
                                    Text(item.version)
                                        .font(Theme.Fonts.mono(11.5))
                                        .foregroundStyle(osFilter == item.version ? Theme.Colors.goldBright : Theme.Colors.fg2)
                                    Spacer()
                                    Mono(text: "\(item.count)")
                                    Text(percentFormat.text(item.pct))
                                        .font(Theme.Fonts.mono(10.5))
                                        .foregroundStyle(Theme.Text.tertiary(contrast))
                                }
                                .padding(.vertical, 5)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var sourceCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: L("Sources"))
                    Spacer()
                    Pill(text: activeSnapshot.isDemo ? L("Demo") : L("Workspace"),
                         tone: activeSnapshot.isDemo ? .gold : .teal)
                }

                if activeSnapshot.sourceFiles.isEmpty {
                    Text("No current inventory, compliance, or patch snapshots were found.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    ForEach(activeSnapshot.sourceFiles, id: \.self) { file in
                        HStack(spacing: 8) {
                            Image(systemName: file.hasSuffix(".csv") ? "tablecells" : "curlybraces")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                            Mono(text: Self.sourceRowLabel(file))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(file)
                        }
                    }
                }

                if !activeSnapshot.warnings.isEmpty {
                    Divider().background(Theme.Colors.hairline)
                    ForEach(activeSnapshot.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.warn)
                    }
                }
            }
        }
    }

    /// The shared workspace prefix filled the narrow rail, so every path truncated to
    /// the same text; the filename begins with the kind and tells the rows apart.
    static func sourceRowLabel(_ displayPath: String) -> String {
        let name = (displayPath as NSString).lastPathComponent
        return name.isEmpty ? displayPath : name
    }

    private var emptyState: some View {
        Card(padding: 32) {
            EmptyStateView(
                systemImage: "desktopcomputer.and.arrow.down",
                title: L("No computer inventory yet"),
                message: L("run Generate Report to populate")
            )
            .frame(maxWidth: .infinity)
        }
    }

    /// Shown when the inventory came back empty *and* the loader recorded warnings —
    /// a true read failure (broken workspace path, unreadable/undecodable source file),
    /// distinct from the not-collected-yet `emptyState`.
    private var deviceErrorState: some View {
        Card(padding: 32) {
            ErrorStateView(
                title: L("Couldn't read computer inventory"),
                message: activeSnapshot.warnings.joined(separator: "\n"),
                commands: [L("Re-run collection from Data Sources, then Refresh.")],
                retry: { Task { await reload() } }
            )
            .frame(maxWidth: .infinity)
        }
    }

    private func detailSection(_ title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: title)
            VStack(spacing: 0) {
                ForEach(rows.filter { !$0.1.isEmpty }, id: \.0) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.0.uppercased())
                            .font(Theme.Fonts.mono(10.5, weight: .semibold))
                            .tracking(1.0)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .frame(width: Self.detailLabelWidth, alignment: .leading)
                        Text(row.1)
                            .font(row.0 == L("Serial") ? Theme.Fonts.mono(11.5) : .footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// What to do for a Mac enrolled without the Jamf binary; absent for every other Mac.
    @ViewBuilder
    private func binaryMissingSection(for device: DeviceInventoryRecord) -> some View {
        if device.isBinaryMissing {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: BinaryMissing.title)
                Text("Jamf Pro lists this Mac as not managed or as never inventoried, and it has never checked in. It needs manual intervention. Any one of these gets the binary on:")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                ForEach(Array(BinaryMissing.remediation.enumerated()), id: \.offset) { step in
                    Text("\(step.offset + 1). \(step.element)")
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.fg2)
                }
            }
        }
    }

    /// Every management field the Mac reported, and what to do about a gap; absent without facts.
    @ViewBuilder
    private func managementSection(for device: DeviceInventoryRecord) -> some View {
        if let facts = device.management {
            let now = evaluationDate
            let rows = ManagementDetail.rows(facts, now: now)
            let steps = ManagementDetail.remediation(facts, warningDays: certWarningDays, now: now)
            if !rows.isEmpty || !steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    detailSection(L("Management"), rows: rows)
                    ForEach(steps, id: \.self) { step in
                        Text(step)
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.fg2)
                    }
                }
            }
        }
    }

    private func securitySection(for device: DeviceInventoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: L("Security State"))
            VStack(spacing: 0) {
                securityRow(L("FileVault"), value: fileVaultText(device, short: true),
                            tone: securityTone(.fileVault, of: device))
                securityRow(L("SIP"), value: device.sip, tone: securityTone(.sip, of: device))
                securityRow(L("Firewall"), value: device.firewall,
                            tone: securityTone(.firewall, of: device))
                securityRow(L("Gatekeeper"), value: device.gatekeeper,
                            tone: securityTone(.gatekeeper, of: device))
                if !device.bootstrapToken.isEmpty {
                    securityRow(L("Bootstrap"), value: device.bootstrapToken,
                                tone: bootstrapTone(device.bootstrapToken))
                }
            }
        }
    }

    /// Computed Priority Action List section — only visible when the
    /// `RiskScoringService` has triggered factors. Clean devices skip this
    /// block entirely so the detail panel stays uncluttered for healthy
    /// inventory. Lifts v3.5's "Priority Action List" remediation hints
    /// directly into the per-device drill.
    @ViewBuilder
    private func priorityRiskSection(for device: DeviceInventoryRecord) -> some View {
        let risk = priorityRisk(for: device)
        // Configured security-agent name labels the agent factor
        // (e.g. "Nessus Agent Disconnected" instead of the generic label).
        let agentName = workspace.edrAgentName
        if !risk.triggered.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionHeader(title: L("Priority Risk"))
                    Spacer()
                    Pill(
                        text: Self.priorityRiskBadgeText(risk),
                        tone: Self.riskTone(for: risk.level)
                    )
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(risk.triggered, id: \.factor) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.factor.displayLabel(agentName: agentName))
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Theme.Colors.fg)
                                Spacer()
                                Pill(text: "+\(entry.points)", tone: .warn)
                            }
                            if let detail = entry.detail {
                                Mono(text: detail)
                            }
                            Text(entry.factor.remediation(agentName: agentName))
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        .padding(.vertical, 3)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(
                            "\(entry.factor.displayLabel(agentName: agentName)), \(entry.points) points. Remediation: \(entry.factor.remediation(agentName: agentName))"
                        )
                    }
                }
            }
        }
    }

    struct ScanSectionModel {
        var ddmLines: [(String, String)] = []
        var mdmLines: [(String, String)] = []
        var ddmDate: Date?
        var mdmDate: Date?
    }

    /// Snapshot-fed lines for one device. Internal (not private) for tests.
    static func scanSectionModel(
        ddm: DDMDeviceStatusService.Snapshot, health: MDMCommandHealthService.Snapshot,
        jamfID: String?
    ) -> ScanSectionModel {
        guard let jamfID, !jamfID.isEmpty else { return ScanSectionModel() }
        var m = ScanSectionModel(ddmDate: ddm.snapshotDate, mdmDate: health.snapshotDate)
        if let r = ddm.record(forDeviceId: jamfID) {
            m.ddmLines.append((L("Reported"), r.ddmReported ? L("Yes") : L("Not yet")))
            let inactive = r.declarations.filter { $0.active == false }.count
            let invalid = r.declarations.filter { $0.valid == false }.count
            var decl = "\(r.declarations.count)"
            var notes: [String] = []
            if inactive > 0 { notes.append(L("\(inactive) inactive")) }
            if invalid > 0 { notes.append(L("\(invalid) invalid")) }
            if !notes.isEmpty { decl += " (" + notes.joined(separator: ", ") + ")" }
            m.ddmLines.append((L("Declarations"), decl))
            if let v = r.softwareUpdate.pendingOSVersion {
                let state = r.softwareUpdate.installState.map { " (\($0))" } ?? ""
                m.ddmLines.append((L("Pending update"), v + state))
            }
            if let f = r.softwareUpdate.failureReason { m.ddmLines.append((L("Update failure"), f)) }
        }
        if let h = health.record(forDeviceId: jamfID) {
            let names = h.failedCommands.isEmpty
                ? "" : " — " + h.failedCommands.joined(separator: ", ")
            m.mdmLines.append((L("Failed"), "\(h.failedCount)\(names)"))
            let oldest = h.oldestPendingDays.map { L(", oldest \($0)d") } ?? ""
            m.mdmLines.append((L("Pending"), "\(h.pendingCount)\(oldest)"))
        }
        return m
    }

    @ViewBuilder
    private func scanSections(for device: DeviceInventoryRecord) -> some View {
        let m = Self.scanSectionModel(
            ddm: ddmSnapshot, health: healthSnapshot, jamfID: device.jamfID)
        if !m.ddmLines.isEmpty {
            scanSection(title: L("DDM"), lines: m.ddmLines, date: m.ddmDate)
        }
        if !m.mdmLines.isEmpty {
            scanSection(title: L("MDM commands"), lines: m.mdmLines, date: m.mdmDate)
        }
    }

    private func scanSection(title: String, lines: [(String, String)], date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let date {
                let caption = Mono(
                    text: L("snapshot \(date.formatted(date: .abbreviated, time: .shortened))"),
                    size: 10.5)
                    .fixedSize()
                // The detail panel is too narrow at the minimum width for both on one
                // row; the caption then sits under the title rather than wrapping.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        SectionHeader(title: title)
                        Spacer()
                        caption
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: title)
                        caption
                    }
                }
            } else {
                SectionHeader(title: title)
            }
            ForEach(lines, id: \.0) { line in
                HStack(alignment: .top, spacing: 8) {
                    Text(line.0).font(.footnote).foregroundStyle(Theme.Text.tertiary(contrast))
                        .frame(width: Self.detailLabelWidth, alignment: .leading)
                    Text(line.1).font(.footnote)
                        .foregroundStyle(Theme.Colors.fg)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The band's colour on the Risk pill, the panel's Priority Risk badge and the legend.
    nonisolated static func riskTone(for level: DeviceRisk.Level) -> Pill.Tone {
        switch level {
        case .clean:    return .teal
        case .low:      return .muted
        case .medium:   return .gold
        case .high:     return .warn
        case .critical: return .danger
        }
    }

    /// The Risk pill's text: the band alone. The panel's badge adds the score.
    nonisolated static func riskPillText(_ level: DeviceRisk.Level) -> String {
        level.displayLabel
    }

    nonisolated static func priorityRiskBadgeText(_ risk: DeviceRisk) -> String {
        "\(riskPillText(risk.level)) · \(risk.score)"
    }

    @ViewBuilder
    private func securityRow(_ label: String, value: String, tone: Pill.Tone) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(label.uppercased())
                    .font(Theme.Fonts.mono(10.5, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .frame(width: Self.detailLabelWidth, alignment: .leading)
                Pill(text: ManagementDetail.securityValue(value), tone: tone)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
    }

    /// The workspace's verdict sets the tone, so a control the policy calls a warning
    /// reads amber, and an ignored or unmeasured one grey.
    private func securityTone(
        _ control: SecurityControl, of device: DeviceInventoryRecord
    ) -> Pill.Tone {
        let value = switch control {
        case .fileVault: device.fileVault
        case .sip: device.sip
        case .firewall: device.firewall
        case .gatekeeper: device.gatekeeper
        }
        let verdict = activeSnapshot.securityPolicy.verdict(
            for: control, value: value, hardwareEncrypted: device.hardwareEncrypted)
        switch verdict {
        case .pass: return .teal
        case .fail: return .danger
        case .warning: return .warn
        case .ignored, .unknown: return .muted
        }
    }

    /// The policy does not govern the bootstrap token, so its tone is the value read alone.
    private func bootstrapTone(_ value: String) -> Pill.Tone {
        switch SecurityControlPolicy.reading(value) {
        case true?: return .teal
        case false?: return .danger
        case nil: return .muted
        }
    }

    /// `short` for the detail pill, which already sits under a "FileVault" label.
    private func fileVaultText(_ device: DeviceInventoryRecord, short: Bool = false) -> String {
        activeSnapshot.securityPolicy.fileVaultLabel(
            device.fileVault, hardwareEncrypted: device.hardwareEncrypted, short: short)
    }

    // Per-control glyph row for the inventory table. Five tight icons:
    // FV / SIP / FW / GK / BT. Uses the detail panel's tones so the two agree.
    @ViewBuilder
    private func securityIndicators(for device: DeviceInventoryRecord) -> some View {
        let controls: [(String, String, Pill.Tone)] = [
            (L("FV"), fileVaultText(device), securityTone(.fileVault, of: device)),
            (L("SIP"), device.sip, securityTone(.sip, of: device)),
            (L("FW"), device.firewall, securityTone(.firewall, of: device)),
            (L("GK"), device.gatekeeper, securityTone(.gatekeeper, of: device)),
            (L("BT"), device.bootstrapToken, bootstrapTone(device.bootstrapToken)),
        ]
        HStack(spacing: 3) {
            ForEach(controls, id: \.0) { (label, value, tone) in
                securityGlyph(label: label, value: value, tone: tone)
            }
        }
    }

    private func securityGlyph(label: String, value: String, tone: Pill.Tone) -> some View {
        let symbol: String
        let color: Color
        switch tone {
        case .teal:
            symbol = "checkmark.circle.fill"
            color = Theme.Colors.ok
        case .danger:
            symbol = "xmark.circle.fill"
            color = Theme.Colors.danger
        case .warn:
            symbol = "exclamationmark.circle.fill"
            color = Theme.Colors.warn
        default:
            symbol = "minus.circle"
            color = Theme.Colors.fgMuted
        }
        let display = value.isEmpty ? L("Not collected") : ManagementDetail.securityValue(value)
        return Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .help("\(label): \(display)")
            .accessibilityLabel("\(label) \(display)")
    }

    private func riskPill(_ level: DeviceRisk.Level) -> Pill {
        Pill(text: Self.riskPillText(level), tone: Self.riskTone(for: level))
    }

    private func patchPill(_ device: DeviceInventoryRecord) -> Pill {
        if device.patchFailureCount == 0 {
            return Pill(text: L("Clear"), tone: .teal)
        }
        return Pill(text: "\(device.patchFailureCount)", tone: device.patchFailureCount > 2 ? .danger : .warn)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    /// The stale rule the screen follows: its window picker over the workspace's
    /// `stale_basis`.
    private var staleRule: StaleRule {
        StaleRule(days: staleDays, basis: activeSnapshot.staleBasis)
    }

    private func isStale(_ device: DeviceInventoryRecord) -> Bool {
        device.isStale(staleRule, now: evaluationDate)
    }

    private func contactGap(of device: DeviceInventoryRecord) -> ContactGap? {
        device.contactGap(
            rule: staleRule, gapDays: activeSnapshot.contactGapDays, now: evaluationDate)
    }

    /// Jamf Pro's Last Contact, which counts MDM and declarative device management, written as
    /// the check-in and inventory dates are: an ISO 8601 timestamp.
    nonisolated static func contactText(_ device: DeviceInventoryRecord) -> String {
        device.contactDate.map(ISO8601Time.string) ?? ""
    }

    /// A device timestamp in the form the Last contact row uses; text that is not a date as given.
    nonisolated static func timestampText(_ raw: String) -> String {
        DeviceInventoryService.parseDate(raw).map(ISO8601Time.string) ?? raw
    }

    private func lastContactLabel(_ device: DeviceInventoryRecord) -> String {
        if let days = device.daysSinceContact {
            if days == 0 { return L("Today") }
            if days == 1 { return L("1 day") }
            return L("\(days) days")
        }
        return device.lastContact.isEmpty ? L("Unknown") : device.lastContact
    }

    private func userLabel(_ device: DeviceInventoryRecord) -> String {
        if !device.email.isEmpty { return device.email }
        return device.user
    }

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.profile)-\(workspace.demoMode)" }

    /// The No prestage list is rebuilt for a new workspace, snapshot or request.
    private struct NoPrestageTaskID: Hashable {
        var active: Bool
        var source: String
        var revision: Int
        var stamps: EnrollmentSafetyNet.Stamps?
    }

    private var noPrestageTaskID: NoPrestageTaskID {
        NoPrestageTaskID(
            active: filter == .noPrestage, source: dataSource, revision: dataRevision,
            stamps: noPrestageStamps)
    }

    /// Today's safety net, off the main actor, through the one judge the card used.
    private func resolveNoPrestage() async {
        guard filter == .noPrestage else { return }
        let source = dataSource
        let profile = workspace.profile
        let demo = workspace.demoMode
        let devices = activeSnapshot.devices
        guard let net = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { () -> EnrollmentSafetyNet? in
                if demo { return DemoData.safetyNet }
                guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else { return nil }
                let maxAge = ProfileService.workspaceURL(for: profile).flatMap {
                    try? ConfigLoader.load(from: $0.appendingPathComponent("config.yaml"))
                }?.jamfCli?.resolvedMaxCacheAgeHours
                return EnrollmentSafetyNet.load(
                    dataDir: dataDir, records: devices, maxCacheAgeHours: maxAge)
            }
        ) else { return }
        noPrestageKeys = net?.noPrestageKeys ?? []
        noPrestageReplaced = noPrestageStamps.map { $0 != net?.stamps } ?? false
        noPrestageRevision += 1
    }

    /// Each phase goes through `ScreenLoad.paint` and paints only while `source` is still the
    /// screen's: the key task is cancelled on a switch, but a refresh task is not, so a read
    /// for another profile would otherwise land on this one.
    private func reload() async {
        let source = dataSource
        let profile = workspace.profile
        let demoMode = workspace.demoMode
        if loadedSource != source { clearForNewSource() }
        isLoading = true
        let current: @MainActor () -> Bool = { source == dataSource }
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: current,
            read: { DeviceInventoryService.load(profile: profile, demoMode: demoMode) }
        ) else { return }
        applyLoaded(snapshot: loaded)
        loadedSource = source
        guard let dates = await ScreenLoad.paint(
            stillCurrent: current,
            read: { DeviceInventoryService.sourceDates(profile: profile, demoMode: demoMode) }
        ) else { return }
        sourceDates = dates
        guard await loadDeviceHealth(stillCurrent: current, profile: profile, demoMode: demoMode)
        else { return }
        if selectedID == nil || !loaded.devices.contains(where: { $0.id == selectedID }) {
            selectedID = loaded.devices.first?.id
        }

        // Security-agent risk factor: build the per-device EA lookup for the
        // first configured agent. Empty when none configured or no ea-results
        // snapshot exists — the factor then never triggers.
        let agentColumn = workspace.configState.securityAgents
            .first { !$0.column.trimmingCharacters(in: .whitespaces).isEmpty }?
            .column ?? ""
        guard let lookup = await ScreenLoad.paint(stillCurrent: current, read: {
            demoMode || agentColumn.isEmpty
                ? [:]
                : RiskScoringService.agentStatusLookup(profile: profile, eaColumn: agentColumn)
        }) else { return }
        applyLoaded(agentStatusLookup: lookup)
        isLoading = false
    }

    /// Nothing of the previous profile stays on screen while the new one loads.
    private func clearForNewSource() {
        loadedSource = nil
        applyLoaded(snapshot: .empty, agentStatusLookup: [:])
        sourceDates = [:]
        ddmSnapshot = .empty
        healthSnapshot = .empty
        osFilter = nil
    }

    /// The DDM and MDM command-health snapshots; false when the source changed while they read.
    private func loadDeviceHealth(
        stillCurrent: @MainActor () -> Bool, profile: String, demoMode: Bool
    ) async -> Bool {
        guard let read = await ScreenLoad.paint(stillCurrent: stillCurrent, read: {
            demoMode
                ? (DDMDeviceStatusService.Snapshot.empty, MDMCommandHealthService.Snapshot.empty)
                : (DDMDeviceStatusService.load(profile: profile),
                   MDMCommandHealthService.load(profile: profile))
        }) else { return false }
        ddmSnapshot = read.0
        healthSnapshot = read.1
        return true
    }

    /// The one writer of `snapshot` and `agentStatusLookup`: the cached list and ratings are
    /// keyed on `dataRevision`, so a write that skipped the bump would serve stale rows. A
    /// lookup equal to the current one (no agent configured, or a refresh) bumps nothing, so
    /// the rows are not rebuilt for it.
    private func applyLoaded(
        snapshot newSnapshot: DeviceInventorySnapshot? = nil,
        agentStatusLookup newLookup: [String: String]? = nil
    ) {
        var changed = false
        if let newSnapshot {
            snapshot = newSnapshot
            snapshotRevision += 1
            changed = true
        }
        if let newLookup, newLookup != agentStatusLookup {
            agentStatusLookup = newLookup
            changed = true
        }
        if changed { dataRevision += 1 }
    }

    private func loadSelectedDeviceDetail() async {
        guard !workspace.demoMode else {
            deviceDetail = nil
            deviceDetailState = .idle
            return
        }
        guard let device = selectedDevice else {
            deviceDetail = nil
            deviceDetailState = .idle
            return
        }
        guard let lookup = detailLookupID(for: device) else {
            deviceDetail = nil
            deviceDetailState = .unavailable(
                L("Computer detail needs a serial number or computer name."))
            return
        }

        let profile = workspace.profile
        let requestKey = "\(profile)|\(lookup)"
        deviceDetailRequestKey = requestKey
        deviceDetail = nil
        deviceDetailState = .loading

        guard let data = await CLIBridge().deviceDetailWithProvenance(profile: profile, deviceID: lookup)?.data else {
            if deviceDetailRequestKey == requestKey {
                deviceDetailState = .unavailable(L("Computer detail unavailable for \(lookup)."))
            }
            return
        }

        do {
            let decoded = try DeviceDetail.decode(from: data, lookupID: lookup)
            if deviceDetailRequestKey == requestKey {
                deviceDetail = decoded
                deviceDetailState = .loaded
            }
        } catch {
            if deviceDetailRequestKey == requestKey {
                deviceDetailState = .unavailable(L("Could not decode computer detail for \(lookup)."))
            }
        }
    }

    private func detailLookupID(for device: DeviceInventoryRecord) -> String? {
        let serial = device.serial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !serial.isEmpty { return serial }
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    @MainActor
    private func exportFilteredCSV() async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ExportNaming.filename(
            kind: "devices", profile: workspace.profile, ext: "csv"
        )
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        // The save panel is the user's explicit, per-action consent for this
        // exact path — no additional allow-list gate (matches every other
        // export flow: Patch, Runs, Reports, chart PNGs).
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExportingCSV = true
        defer { isExportingCSV = false }
        let text = Localization.english {
            Self.exportCSV(
                devices: filteredDevices, policy: activeSnapshot.securityPolicy,
                riskLevel: { priorityRisk(for: $0).level })
        }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            // Path is user-confirmed via NSSavePanel — safe to reveal directly.
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            exportError = error.localizedDescription
        }
    }

    /// The filtered list as CSV, one row per device, each field through
    /// `StaleDeviceService.csvField` so a typed formula opens as text. FileVault is labelled
    /// as on screen, so a Mac the hardware rule lowered does not read UNENCRYPTED beside its
    /// risk. `riskLevel` is the screen's own rating, so the Risk column matches the pill.
    nonisolated static func exportCSV(
        devices: [DeviceInventoryRecord], policy: SecurityControlPolicy,
        riskLevel: (DeviceInventoryRecord) -> DeviceRisk.Level
    ) -> String {
        let header = "Name,Serial,OS Version,User,Email,Department,FileVault,Last Check-in,Risk\n"
        let body = devices.map { d in
            [d.name, d.serial, d.osVersion, d.user, d.email, d.department,
             policy.fileVaultLabel(d.fileVault, hardwareEncrypted: d.hardwareEncrypted),
             d.lastContact, riskLevel(d).rawValue]
                .map(StaleDeviceService.csvField)
                .joined(separator: ",")
        }.joined(separator: "\n")
        return header + body
    }
}

/// Patch-clear pill with a brief scale + opacity pulse on first appearance.
/// `@State` justified: animation flag is purely view-local presentation state.
private struct PatchClearPill: View {
    @State private var pulsed = false

    var body: some View {
        Pill(text: L("No patch failures"), tone: .teal, icon: "checkmark")
            .scaleEffect(pulsed ? 1.0 : 1.05)
            .opacity(pulsed ? 1.0 : 0.6)
            .onAppear {
                withMotionSafeAnimation(.easeOut(duration: 0.45)) { pulsed = true }
            }
            .transition(.scale.combined(with: .opacity))
    }
}
