import AppKit
import SwiftUI

/// The Devices screen: every device of the workspace, on every platform, in one list (spec
/// section 4). Its state is one `DeviceQuery`; the store and the query are worked off the main
/// actor, and only the table runs on it.
struct DeviceListView: View {
    @Environment(WorkspaceStore.self) var workspace
    @State var query: DeviceQuery
    /// Edit > Find (Cmd-F) puts the cursor in the search field.
    @FocusState var isSearchFocused: Bool
    @State var computed: DeviceListComputed?
    /// The export's failure, with the workspace it was exported from: it can end after a switch.
    @State var exportError: ProfileSaveNote?
    /// The device page open over the list; the query stays, so Back returns to the same list.
    @State var page: DevicePageInput?
    /// The query a link opened the list with, until the user narrows it.
    @State var linked: DeviceQuery?
    /// The ends of the change log, for the Changed menu; empty until read.
    @State var changeSummary = ChangeLogSummary()
    /// The user chose to list the unmanaged devices the fleet scope leaves out; a new link or
    /// another workspace puts the scope back.
    @State var includesUnmanaged = false

    init(query: DeviceQuery = DeviceQuery()) {
        _query = State(initialValue: query)
        _linked = State(initialValue: query)
    }

    var store: FleetDeviceStore { workspace.fleetDevices }

    private struct ComputeKey: Equatable {
        var query: DeviceQuery
        var revision: Int
        var loaded: Bool
        var includesUnmanaged: Bool
    }

    var body: some View {
        Group {
            if let page {
                DevicePageView(input: page, onBack: { self.page = nil })
                    .id(Self.pageID(page))
            } else {
                list
            }
        }
        .task(id: workspace.overviewHealthLoadKey) { await workspace.loadFleetDevices() }
        .task(id: store.revision) {
            changeSummary = await workspace.changeLogReader()?.summary() ?? ChangeLogSummary()
        }
        // The Refresh command rereads the cached snapshots.
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            Task { await workspace.loadFleetDevices() }
        }
        .task(id: ComputeKey(
            query: query, revision: store.revision, loaded: store.state == .loaded,
            includesUnmanaged: includesUnmanaged)) {
            await compute()
        }
        // Previous Tab (Cmd-[) reads this to go back from a page first, and clears it to do so.
        .onChange(of: page != nil) { _, open in workspace.devicePageOpen = open }
        .onChange(of: workspace.devicePageOpen) { _, open in if !open { page = nil } }
        .onDisappear { workspace.devicePageOpen = false }
        // A reload shows the open device as it now is, or the list when it has gone.
        .onChange(of: store.revision) { page = DevicePageView.reopened(page, in: store.devices) }
        // Another workspace: a link's change list or prestage stamps belong to the old one.
        .onChange(of: workspace.profile) {
            page = nil
            query = DeviceQuery()
            linked = nil
            includesUnmanaged = false
            exportError = nil
            // The store's next load recomputes it; until then nothing of the old workspace is said.
            computed = nil
        }
        // A link's query, on appear or when a link arrives while the list is showing.
        .onChange(of: workspace.pendingDeviceQuery, initial: true) {
            guard let pending = workspace.pendingDeviceQuery else { return }
            workspace.pendingDeviceQuery = nil
            query = pending
            linked = pending
            includesUnmanaged = Self.includesUnmanaged(opening: pending)
            page = nil
        }
    }

    /// A link opens with unmanaged devices in when its figure counts them whatever the switch says.
    nonisolated static func includesUnmanaged(opening link: DeviceQuery) -> Bool {
        link.listsWholeFleet
    }

    nonisolated static func pageID(_ page: DevicePageInput) -> String {
        switch page {
        case .device(let device): "device:\(device.key)"
        case .lookedUp(let detail, let source, _): "lookup:\(source.rawValue):\(detail.lookupID)"
        }
    }

    private var list: some View {
        PageScaffold(spacing: 14) {
            PageHeader(kicker: kicker, title: L("Devices")) { EmptyView() }
            if let line = exportError?.line(for: workspace.profile) {
                InlineBanner(icon: "exclamationmark.triangle", tone: .danger,
                             onDismiss: { self.exportError = nil }, announcement: line) {
                    Text(line).font(.footnote)
                }
            }
            unreadableBanners
            // An unreadable config.yaml lists every device; say the Macs could not be counted.
            ScopeFootnote(note: store.fleetScope.unreadableNote)
            content
        }
    }

    private var kicker: String {
        guard let total = computed?.result.total else { return L("Loading devices") }
        return total == 1 ? L("\(total) device") : L("\(total) devices")
    }

    @ViewBuilder private var content: some View {
        // A result from before the store's last load (another workspace) waits for the new one.
        if store.state != .loaded
            || (!store.devices.isEmpty && computed?.revision != store.revision) {
            ProgressView(L("Loading devices…"))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 40)
        } else if store.devices.isEmpty {
            if let refused = store.folderRefusal {
                ReadFailureCard(refusedFolder: refused,
                                doctorAvailable: workspace.hasHealthAudit) {
                    Task { await workspace.loadFleetDevices() }
                }
            } else if store.unreadable.isEmpty {
                Card(padding: 32) {
                    EmptyStateView(
                        systemImage: "desktopcomputer",
                        title: L("No devices yet"),
                        message: L("Collect data to list this workspace's devices"))
                    .frame(maxWidth: .infinity)
                }
            }
        } else if let computed {
            changeBanners(computed)
            noPrestageBanner(computed)
            filterBar(computed)
            if let shown = computed.query.shown, Self.isAsLinked(computed.query, linked),
               let line = DeviceListText.difference(
                shown, listed: computed.result.total, noBinary: computed.noBinary) {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            rows(computed)
        }
    }

    @ViewBuilder private func rows(_ computed: DeviceListComputed) -> some View {
        if computed.result.total > 0 {
            DeviceTable(
                result: computed.result, columns: computed.screenColumns,
                serialWidth: computed.serialWidth, field: computed.query.group,
                staleRule: workspace.configState.staleRule,
                fileVaultNoted: store.fileVaultNoted(), sort: $query.sort,
                onOpen: { page = .device($0) })
            // Every row up to a screenful, as the other page tables size (a fixed height
            // stopped a tall window at about 15 rows); group headers count as rows.
            .pageTableHeight(
                rows: computed.result.rows.count + (computed.result.groups?.count ?? 0),
                rowHeight: PageTableMetrics.deviceRowHeight)
        } else if Self.onlyNeedsAttention(computed.query) {
            Text(DeviceListText.nothingToDo(notChecked: DeviceListText.notChecked(
                notCollected: store.notCollected, unreadable: store.unreadable)))
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
        } else {
            Text(L("No device matches these filters"))
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
            let term = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
            if DevicePageView.isServerID(term), !workspace.environmentProducts.isSchool {
                ServerLookup(term: term) { page = $0 }
            }
        }
    }

    /// A "Since last collect" list: what it is and how it can differ from its count.
    @ViewBuilder private func changeBanners(_ computed: DeviceListComputed) -> some View {
        ForEach(Self.changeFilters(in: computed.query), id: \.self) { filter in
            DevicesChangeFilterBanner(
                filter: filter, result: computed.inputs.changeResults[filter],
                notInList: computed.inputs.notInList[filter],
                onClear: { query = Self.showingAll(query) })
        }
    }

    /// The No prestage list when its source could not be loaded: the empty list is not "none".
    @ViewBuilder private func noPrestageBanner(_ computed: DeviceListComputed) -> some View {
        if computed.inputs.noPrestageUnavailable {
            let note = Self.noPrestageNote
            InlineBanner(
                icon: "exclamationmark.triangle", tone: .warn,
                // With source problems above, their one announcement carries this note.
                announcement: problemLines.isEmpty ? note : nil
            ) {
                Text(note)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static var noPrestageNote: String {
        L("The No prestage list is not available: the enrollment snapshot is not collected, could not be read or is out of date")
    }

    private var problemLines: [String] {
        DeviceListText.problemLines(unreadable: store.unreadable, warnings: store.readWarnings)
    }

    /// An empty list means "nothing to do" only when Needs attention is all that narrows it.
    nonisolated static func onlyNeedsAttention(_ query: DeviceQuery) -> Bool {
        withoutScope(query).predicates == [.needsAttention] && query.platforms.isEmpty
            && query.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A link's figure is compared with the list only while the list is still the link's:
    /// a search, platform or filter added on top makes the gap the user's own.
    nonisolated static func isAsLinked(_ query: DeviceQuery, _ linked: DeviceQuery?) -> Bool {
        guard let linked else { return false }
        return query.platforms == linked.platforms
            && withoutScope(query).predicates == withoutScope(linked).predicates
            && query.search == linked.search
    }

    /// The query less the fleet scope's predicate: a link carries it or not by the count that
    /// opened it, and neither is a filter the user chose.
    nonisolated static func withoutScope(_ query: DeviceQuery) -> DeviceQuery {
        var query = query
        query.predicates.removeAll { $0 == FleetScope.keptPredicate }
        return query
    }

    /// The query the list runs. It leaves out what the count that opens it leaves out (the same
    /// call), or with unmanaged devices included, drops the scope a scoped link brought along.
    nonisolated static func effectiveQuery(
        _ chosen: DeviceQuery, includesUnmanaged: Bool, scope: FleetScope
    ) -> DeviceQuery {
        includesUnmanaged ? withoutScope(chosen) : scope.queryScope(chosen)
    }

    nonisolated static func changeFilters(in query: DeviceQuery) -> [ChangeFilter] {
        query.predicates.compactMap { if case .change(let filter) = $0 { filter } else { nil } }
    }

    /// Whether a link's filter is in force, which Show all devices clears. A platform counts:
    /// the Overview's mobile tile opens on one, and the button was missing only there.
    nonisolated static func hasLinkFilters(_ query: DeviceQuery) -> Bool {
        !query.platforms.isEmpty || query.predicates.contains { $0 != .needsAttention }
            || query.shown != nil
    }

    /// The whole fleet: no platform, filter, search or summary figure; the sort stays.
    nonisolated static func showingAll(_ query: DeviceQuery) -> DeviceQuery {
        var all = DeviceQuery(sort: query.sort)
        if all.sort.column == DeviceSort.reason { all.sort = DeviceQuery().sort }
        return all
    }

    /// A source whose snapshot could not be read, and what reading skipped: above the rows.
    @ViewBuilder private var unreadableBanners: some View {
        let lines = problemLines
        // Only while its own banner is drawn: an emptied list has none under these.
        let prestage = !store.devices.isEmpty && computed?.inputs.noPrestageUnavailable == true
            ? [Self.noPrestageNote] : []
        // One announcement for them all: several at once cut each other off.
        let spoken = (lines + prestage).joined(separator: " ")
        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
            InlineBanner(
                icon: "exclamationmark.triangle", tone: .warn,
                announcement: index == 0 ? spoken : nil
            ) {
                Text(line)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A Fleet link's Mac last-seen band, whose no-binary Macs the summary counted and the list
    /// holds under that reason; nil for any other link.
    static func fleetBand(_ query: DeviceQuery) -> DevicePredicate? {
        guard query.shown?.figure == .fleet, query.platforms == [.macOS] else { return nil }
        return query.predicates.first {
            switch $0 {
            case .ageBand, .neverSeen: true
            default: false
            }
        }
    }

    /// Resolves the query's device sets on the main actor, then applies it off it. A later
    /// query or load cancels this one before it lands.
    private func compute() async {
        guard store.state == .loaded else { return }
        let chosen = query
        let query = Self.effectiveQuery(
            chosen, includesUnmanaged: includesUnmanaged, scope: store.fleetScope)
        // Typing waits for a pause: a detached pass, once started, runs to its end.
        if let previous = computed, previous.query.search != query.search {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
        }
        let revision = store.revision
        let inputs = await store.resolve(query)
        let devices = store.devices
        let noBinary: Int = switch query.shown?.figure {
        case .staleMacs?: store.staleWithoutBinaryCount()
        case .fleet?: Self.fleetBand(query).map(store.noBinaryMacs(in:)) ?? 0
        default: 0
        }
        let result = await Task.detached(priority: .userInitiated) {
            DeviceListComputed(
                devices: devices, query: query, inputs: inputs, noBinary: noBinary,
                revision: revision)
        }.value
        guard !Task.isCancelled else { return }
        let sorted = Self.sortingOnShown(chosen, columns: result.screenColumns)
        guard sorted == chosen else {
            self.query = sorted
            return
        }
        computed = result
    }

    /// The query sorted by name when it sorts by a column the table does not draw (a platform
    /// change, the column cap or the name cell hid it), so the header's arrow and the rows' order
    /// agree. Pass `screenColumns`, not the export's `columns`.
    nonisolated static func sortingOnShown(
        _ query: DeviceQuery, columns: [DeviceColumn]
    ) -> DeviceQuery {
        guard query.sort.column != DeviceSort.name,
              !columns.contains(where: { DeviceColumns.sortColumn($0) == query.sort.column })
        else { return query }
        var query = query
        query.sort = DeviceSort(column: DeviceSort.name, ascending: true)
        return query
    }

    // MARK: - Reason

    /// The Reason menu's choice: every reason, one, or a link's `anyOf` of several.
    enum ReasonChoice: Hashable { case all, one(AttentionReason), several }

    /// A `.reason`, or an `anyOf` made only of reasons (a link's several reasons).
    nonisolated static func isReasonPredicate(_ predicate: DevicePredicate) -> Bool {
        switch predicate {
        case .reason: true
        case .anyOf(let options):
            !options.isEmpty && options.allSatisfy {
                if case .reason = $0 { true } else { false }
            }
        default: false
        }
    }

    /// The menu shows while Needs attention is on or any reason filter is, so a chosen reason is
    /// never a hidden filter.
    nonisolated static func showsReasonMenu(_ query: DeviceQuery) -> Bool {
        query.predicates.contains { $0 == .needsAttention || isReasonPredicate($0) }
    }

    nonisolated static func withoutReasons(_ query: DeviceQuery) -> DeviceQuery {
        var query = query
        query.predicates.removeAll(where: isReasonPredicate)
        return query
    }

    nonisolated static func chosenReason(_ query: DeviceQuery) -> ReasonChoice {
        let reasons = query.predicates.filter(isReasonPredicate)
        guard let only = reasons.first else { return .all }
        if reasons.count == 1, case .reason(let reason) = only { return .one(reason) }
        return .several
    }

    /// Replaces every reason filter with `reason`. All reasons (nil) clears them and turns Needs
    /// attention on, so a link's reason with it off does not widen to the whole fleet.
    nonisolated static func choosingReason(
        _ reason: AttentionReason?, in query: DeviceQuery
    ) -> DeviceQuery {
        var query = withoutReasons(query)
        guard let reason else {
            return query.predicates.contains(.needsAttention)
                ? query : needsAttention(true, in: query)
        }
        query.predicates.append(.reason(reason))
        return query
    }

    /// The menu's reasons: those present, plus a chosen one no listed device has (a search or a
    /// platform left it none), with 0, so the choice always shows checked.
    nonisolated static func menuReasons(
        _ options: [(reason: AttentionReason, count: Int)], chosen: ReasonChoice
    ) -> [(reason: AttentionReason, count: Int)] {
        guard case .one(let reason) = chosen, !options.contains(where: { $0.reason == reason })
        else { return options }
        return options + [(reason, 0)]
    }

    /// Each reason present, in severity order, with every device that has it: a device with two
    /// reasons counts under both.
    nonisolated static func reasonOptions(
        _ rows: [FleetDevice]
    ) -> [(reason: AttentionReason, count: Int)] {
        var counts: [AttentionReason: Int] = [:]
        for row in rows { for reason in Set(row.reasons) { counts[reason, default: 0] += 1 } }
        return AttentionReason.allInOrder.compactMap { reason in
            counts[reason].map { (reason, $0) }
        }
    }

    nonisolated static func reasonMenuTitle(_ choice: ReasonChoice) -> String {
        switch choice {
        case .all: L("All reasons")
        case .one(let reason): reason.screenTitle
        case .several: L("Several reasons")
        }
    }

    /// The query with Needs attention turned on or off. On, it groups and sorts by reason unless
    /// a field or another column is chosen; off, it drops that grouping and sort.
    nonisolated static func needsAttention(_ on: Bool, in query: DeviceQuery) -> DeviceQuery {
        var query = query
        query.predicates.removeAll { $0 == .needsAttention }
        if on {
            query.predicates.append(.needsAttention)
            if query.group == nil { query.group = .reason }
            if query.sort.column == DeviceSort.name {
                query.sort = DeviceSort(column: DeviceSort.reason, ascending: true)
            }
        } else {
            if query.group == .reason { query.group = nil }
            if query.sort.column == DeviceSort.reason {
                query.sort = DeviceSort(column: DeviceSort.name, ascending: true)
            }
        }
        return query
    }
}

/// One pass over the workspace's devices for a query: the rows, the columns, the fields Group
/// by offers and the platform counts. The last three scan the whole workspace, so they are
/// worked out here, off the main actor, and not in a view's body.
struct DeviceListComputed: Sendable {
    let query: DeviceQuery
    let inputs: DeviceQueryInputs
    let result: DeviceQueryResult
    let columns: [DeviceColumn]
    /// `columns` as the table draws them (`DeviceColumns.screenColumns`); the export and the
    /// not-collected line use `columns`.
    let screenColumns: [DeviceColumn]
    /// `DeviceColumns.serialWidth` over the listed rows, measured here and not in a body.
    let serialWidth: CGFloat
    let offered: [DeviceGroupField]
    let platformCounts: [(platform: DevicePlatform, count: Int)]
    /// The Reason menu's reasons, counted with every reason filter off; empty while it is hidden.
    let reasonOptions: [(reason: AttentionReason, count: Int)]
    /// The Security Cloud risk menu's categories over the whole workspace.
    let riskKeys: [String]
    /// The sources of the devices on the listed platforms, for the stale wording and the dates.
    let sources: Set<DeviceSource>
    let noBinary: Int
    /// Devices the fleet scope's chip keeps off the list that every other filter keeps; nil
    /// when the query has no chip.
    let leftOut: Int?
    /// Facts some listed device holds as not collected, when no column draws them.
    let deviceNotCollected: [DeviceFact: NotCollectedReason]
    /// The store's revision this was worked out from.
    let revision: Int

    init(devices: [FleetDevice], query: DeviceQuery, inputs: DeviceQueryInputs, noBinary: Int,
         revision: Int) {
        self.query = query
        self.revision = revision
        self.inputs = inputs
        self.noBinary = noBinary
        result = query.apply(to: devices, resolved: inputs)
        leftOut = query.predicates.contains(FleetScope.keptPredicate)
            ? DeviceListView.withoutScope(query).apply(to: devices, resolved: inputs).total
                - result.total
            : nil
        columns = DeviceColumns.shown(devices: devices, query: query)
        screenColumns = DeviceColumns.screenColumns(columns, query: query)
        serialWidth = screenColumns.contains(.serial) ? DeviceColumns.serialWidth(result.rows) : 96
        deviceNotCollected = DeviceListText.notCollected(in: result.rows, shown: columns)
        offered = DeviceQuery.offeredGroupFields(in: devices)
        // The menu counts what every filter but the platform keeps (the list itself when no
        // platform is chosen), so "All platforms" matches the list.
        var anyPlatform = query
        anyPlatform.platforms = []
        platformCounts = DeviceListText.platformCounts(
            devices, listed: query.platforms.isEmpty
                ? result.rows : anyPlatform.apply(to: devices, resolved: inputs).rows)
        reasonOptions = DeviceListView.showsReasonMenu(query)
            ? DeviceListView.reasonOptions(
                DeviceListView.withoutReasons(query).apply(to: devices, resolved: inputs).rows)
            : []
        riskKeys = DeviceListView.securityCloudRiskKeys(devices: devices)
        sources = Set(devices.lazy
            .filter { query.platforms.isEmpty || query.platforms.contains($0.platform) }
            .map(\.source))
    }
}

#if DEBUG
#Preview("Devices") { pagePreview(DeviceListView()) }

// Eight Macs: every row has to show, with no inner scroller (the name cell is two lines tall).
#Preview("Devices: Macs") {
    pagePreview(DeviceListView(query: DeviceQuery(platforms: [.macOS])))
}

// The demo has no prestage source, so the list shows the "not available" note.
#Preview("Devices: No prestage, not available") {
    pagePreview(DeviceListView(query: DeviceQuery(predicates: [
        .noPrestage(EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)),
    ])))
}

// The sentence under the filter line when a link's figure and the list's count differ, for an
// Active link from a day counted under the older definition and one from a dated day. The full
// screen waits on the demo store, which Xcode's preview agent does not load (every Devices
// preview above stays on "Loading devices"), so this draws the line alone as the list does.
#Preview("Devices: Active count note") {
    VStack(alignment: .leading, spacing: 16) {
        ForEach([ShownFigure.Figure.activeMacsNotStale, .activeMacs], id: \.self) { figure in
            if let line = DeviceListText.difference(
                ShownFigure(count: 524, figure: figure), listed: 507, noBinary: 0) {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .padding(.vertical, 16)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, alignment: .leading)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

// The Changed menu and, under the bar, the history line and the OS rollout of the demo log.
#Preview("Devices: Changed in the last 30 days") {
    pagePreview(DeviceListView(query: DeviceQuery(predicates: [.changed(.days30, nil)])))
}
#endif
