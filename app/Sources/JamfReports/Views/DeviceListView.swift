import AppKit
import SwiftUI

/// The Devices screen: every device of the workspace, on every platform, in one list (spec
/// section 4). Its state is one `DeviceQuery`; the store and the query are worked off the main
/// actor, and only the table runs on it.
struct DeviceListView: View {
    @Environment(WorkspaceStore.self) var workspace
    @State var query: DeviceQuery
    @State var computed: DeviceListComputed?
    @State var exportError: String?

    init(query: DeviceQuery = DeviceQuery()) {
        _query = State(initialValue: query)
    }

    var store: FleetDeviceStore { workspace.fleetDevices }

    private struct ComputeKey: Equatable {
        var query: DeviceQuery
        var revision: Int
        var loaded: Bool
    }

    var body: some View {
        PageScaffold(spacing: 14) {
            PageHeader(kicker: kicker, title: L("Devices")) { EmptyView() }
            if let exportError {
                InlineBanner(icon: "exclamationmark.triangle", tone: .danger,
                             onDismiss: { self.exportError = nil }) {
                    Text(exportError).font(.footnote)
                }
            }
            unreadableBanners
            content
        }
        .task(id: workspace.overviewHealthLoadKey) { await workspace.loadFleetDevices() }
        .task(id: ComputeKey(
            query: query, revision: store.revision, loaded: store.state == .loaded)) {
            await compute()
        }
    }

    private var kicker: String {
        guard let total = computed?.result.total else { return L("Loading devices") }
        return total == 1 ? L("\(total) device") : L("\(total) devices")
    }

    @ViewBuilder private var content: some View {
        if store.state != .loaded || (computed == nil && !store.devices.isEmpty) {
            ProgressView(L("Loading devices…"))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 40)
        } else if store.devices.isEmpty {
            if store.unreadable.isEmpty {
                Card(padding: 32) {
                    EmptyStateView(
                        systemImage: "desktopcomputer",
                        title: L("No devices yet"),
                        message: L("Collect data to list this workspace's devices"))
                    .frame(maxWidth: .infinity)
                }
            }
        } else if let computed {
            filterBar(computed)
            if let shown = computed.query.shown,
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
                result: computed.result, columns: computed.columns, field: computed.query.group,
                staleRule: workspace.configState.staleRule, sort: $query.sort)
            .frame(minHeight: 430)
        } else if computed.query.predicates.contains(.needsAttention) {
            Text(DeviceListText.nothingToDo(notChecked: DeviceListText.notChecked(
                notCollected: store.notCollected, unreadable: store.unreadable)))
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
        } else {
            Text(L("No device matches these filters"))
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
        }
    }

    /// A source whose snapshot could not be read: its refusal, above the other sources' rows.
    @ViewBuilder private var unreadableBanners: some View {
        let sources = DeviceSource.allCases.filter { store.unreadable[$0] != nil }
        ForEach(sources, id: \.self) { source in
            InlineBanner(icon: "exclamationmark.triangle", tone: .warn) {
                Text(L("\(DeviceListText.sourceName(source)) could not be read: \(store.unreadable[source] ?? "")"))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Resolves the query's device sets on the main actor, then applies it off it. A later
    /// query or load cancels this one before it lands.
    private func compute() async {
        guard store.state == .loaded else { return }
        let query = query
        let inputs = await store.resolve(query)
        let devices = store.devices
        let noBinary = query.shown?.figure == .staleMacs ? store.staleWithoutBinaryCount() : 0
        let result = await Task.detached(priority: .userInitiated) {
            DeviceListComputed(devices: devices, query: query, inputs: inputs, noBinary: noBinary)
        }.value
        guard !Task.isCancelled else { return }
        computed = result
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
    let offered: [DeviceGroupField]
    let platformCounts: [(platform: DevicePlatform, count: Int)]
    /// The sources of the devices on the listed platforms, for the stale wording and the dates.
    let sources: Set<DeviceSource>
    let noBinary: Int

    init(devices: [FleetDevice], query: DeviceQuery, inputs: DeviceQueryInputs, noBinary: Int) {
        self.query = query
        self.inputs = inputs
        self.noBinary = noBinary
        result = query.apply(to: devices, resolved: inputs)
        columns = DeviceColumns.shown(devices: devices, query: query)
        offered = DeviceQuery.offeredGroupFields(in: devices)
        platformCounts = DeviceListText.platformCounts(devices)
        sources = Set(devices.lazy
            .filter { query.platforms.isEmpty || query.platforms.contains($0.platform) }
            .map(\.source))
    }
}
