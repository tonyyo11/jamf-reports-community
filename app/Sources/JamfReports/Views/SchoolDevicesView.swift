import SwiftUI

/// The devices a Jamf School workspace manages, from the newest `school-devices` snapshot, and
/// the devices waiting in Automated Device Enrollment (`school-dep-devices`). Shown only on a
/// School workspace (`Tab.schoolDevices`).
struct SchoolDevicesView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: SchoolFleetService.Snapshot = .empty
    @State private var filter: Filter = .all
    @State private var search = ""
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    @State private var rowCache = RowCache()

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", managed = "Managed", supervised = "Supervised", unmanaged = "Unmanaged",
             stale = "Stale"
        var id: String { rawValue }
    }

    private var staleDays: Int { workspace.configState.staleRule.days }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Jamf School"),
                title: L("Devices"),
                subtitle: subtitle,
                // The demo dataset is fixed; an age measured from today would keep growing.
                lastModified: workspace.demoMode ? nil : snapshot.collectedAt
            )
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("devices"))
            } else {
                if snapshot.devicesDate == nil {
                    emptyState
                } else {
                    SchoolDeviceTiles(
                        snapshot: snapshot, staleDays: staleDays, now: now,
                        opens: { filter = $0; search = "" })
                    devicesCard
                }
                if !snapshot.depDevices.isEmpty { depCard }
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    private var subtitle: String? {
        guard snapshot.devicesDate != nil else { return nil }
        let count = snapshot.devices.count
        return (count == 1 ? L("\(count) device in Jamf School.") : L("\(count) devices in Jamf School."))
    }

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source { loadedSource = nil; snapshot = .empty }
        guard !workspace.demoMode else {
            snapshot = DemoData.schoolSnapshot
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { SchoolFleetService.load(profile: profile) }
        ) else { return }
        snapshot = loaded
        loadedSource = source
    }

    // MARK: - Sections

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "ipad.and.iphone",
                title: L("No devices collected yet"),
                message: L("Collect from Jamf School (Data Sources › Collect now) to list its devices."),
                primaryAction: workspace.firstCollectEmptyAction()
            )
        }
    }

    /// The filtered list, kept in `rowCache`: the name sort reruns only when the data changes and
    /// the filter only when a filter input does, so a search keystroke does not re-sort the fleet.
    /// The demo's check-in ages are measured from its reference date, never the clock.
    private var now: Date { workspace.demoMode ? DemoData.referenceDate : Date() }

    private var rows: [SchoolFleetService.Device] {
        let now = self.now
        let key = RowCache.Key(
            data: RowCache.DataKey(
                source: dataSource, reloads: reloads, collectedAt: snapshot.devicesDate,
                count: snapshot.devices.count),
            filter: filter, query: search.trimmingCharacters(in: .whitespaces),
            staleDays: staleDays, hourBucket: Int(now.timeIntervalSince1970 / 3600))
        return rowCache.rows(for: key, devices: snapshot.devices, now: now)
    }

    private var devicesCard: some View {
        let shown = rows
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(
                    title: L("Devices"),
                    trailing: shown.count == snapshot.devices.count
                        ? nil : L("\(shown.count) of \(snapshot.devices.count) shown"))
                // In a language whose five labels do not fit beside the search field, the
                // filter becomes a menu instead of widening the page.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { segmentedFilter; searchField }
                    HStack(spacing: 12) { menuFilter; searchField }
                }
                SchoolDevicesTable(rows: shown, staleDays: staleDays, now: now)
                    .pageTableHeight(rows: shown.count)
            }
        }
    }

    private var filterPicker: some View {
        Picker("Show", selection: $filter) {
            ForEach(Filter.allCases) { Text(LShown($0.rawValue)).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private var segmentedFilter: some View { filterPicker.pickerStyle(.segmented) }
    private var menuFilter: some View { filterPicker.pickerStyle(.menu) }

    private var searchField: some View {
        TextField("Search name, serial, model or OS", text: $search)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 200)
    }

    private var depCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Automated Device Enrollment"),
                              trailing: "\(snapshot.depDevices.count)")
                Table(snapshot.depDevices) {
                    TableColumn("Serial") { Text($0.serial).font(Theme.Fonts.mono(11)) }
                        .width(min: 110, ideal: 110)
                    TableColumn("Name") { Text($0.name.isEmpty ? "—" : $0.name) }
                        .width(min: 120, ideal: 120)
                    TableColumn("Model") { Text($0.model.isEmpty ? "—" : $0.model) }
                        .width(min: 90, ideal: 90)
                    TableColumn("Status") { Text($0.status.isEmpty ? "—" : $0.status) }
                        .width(min: 80, ideal: 80)
                    TableColumn("Profile") { Text($0.profile.isEmpty ? "—" : $0.profile) }
                        .width(min: 100, ideal: 100)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let device = snapshot.depDevices.first(where: { $0.id == ids.first }) {
                        SchoolCopyItems(serial: device.serial, name: device.name)
                    }
                }
                .font(.callout)
                .pageTableHeight(rows: snapshot.depDevices.count)
            }
        }
    }
}

extension SchoolDevicesView {
    nonisolated static func sortedByName(
        _ devices: [SchoolFleetService.Device]
    ) -> [SchoolFleetService.Device] {
        devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func filtered(
        _ devices: [SchoolFleetService.Device], filter: Filter, query: String, staleDays: Int,
        now: Date
    ) -> [SchoolFleetService.Device] {
        devices.filter { device in
            switch filter {
            case .all: break
            case .managed: guard device.isManaged == true else { return false }
            // The Supervised tile's rule: supervised over managed devices.
            case .supervised:
                guard device.isManaged == true, device.isSupervised == true else { return false }
            case .unmanaged: guard device.isManaged == false else { return false }
            case .stale: guard device.isStale(atDays: staleDays, now: now) else { return false }
            }
            guard !query.isEmpty else { return true }
            return [device.name, device.serial, device.model, device.os]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    /// Holds the name-sorted fleet and the last filtered list, each rebuilt only when its key
    /// changes. `sortBuilds` and `filterBuilds` are the seam tests count through.
    @MainActor
    final class RowCache {
        struct DataKey: Equatable {
            let source: String
            let reloads: Int
            let collectedAt: Date?
            let count: Int
        }

        struct Key: Equatable {
            let data: DataKey
            let filter: Filter
            let query: String
            let staleDays: Int
            /// Staleness moves with the clock; an hour is coarse enough for day counts.
            let hourBucket: Int
        }

        private(set) var sortBuilds = 0
        private(set) var filterBuilds = 0
        private var dataKey: DataKey?
        private var sorted: [SchoolFleetService.Device] = []
        private var listKey: Key?
        private var list: [SchoolFleetService.Device] = []

        func rows(
            for key: Key, devices: [SchoolFleetService.Device], now: Date
        ) -> [SchoolFleetService.Device] {
            if dataKey != key.data {
                dataKey = key.data
                sorted = SchoolDevicesView.sortedByName(devices)
                sortBuilds += 1
                listKey = nil
            }
            if listKey == key { return list }
            list = SchoolDevicesView.filtered(
                sorted, filter: key.filter, query: key.query, staleDays: key.staleDays, now: now)
            filterBuilds += 1
            listKey = key
            return list
        }
    }
}

/// The School device counts, shared by the Devices screen and the School Overview.
struct SchoolDeviceTiles: View {
    let snapshot: SchoolFleetService.Snapshot
    let staleDays: Int
    var now = Date()
    /// The filters a tile may open; a screen that cannot apply one leaves its tile inert.
    var filters: Set<SchoolDevicesView.Filter> = Set(SchoolDevicesView.Filter.allCases)
    var opens: ((SchoolDevicesView.Filter) -> Void)? = nil

    var body: some View {
        let total = snapshot.devices.count
        EqualHeightTileGrid(minTileWidth: 200) {
            StatTile(label: L("Devices"), value: "\(total)", sub: platformLine, fillsHeight: true,
                     action: action(.all, available: true),
                     actionHint: hint(.all, L("all devices")))
            StatTile(label: L("Managed"), value: snapshot.managed.map { "\($0.met)" } ?? "—",
                     sub: snapshot.managed.map { L("\(percent($0)) of devices reporting") }
                         ?? L("Not reported"),
                     fillsHeight: true,
                     action: action(.managed, available: snapshot.managed != nil),
                     actionHint: hint(.managed, L("managed devices")))
            StatTile(label: L("Supervised"), value: snapshot.supervised.map { "\($0.met)" } ?? "—",
                     sub: snapshot.supervised.map { L("\(percent($0)) of managed devices reporting") }
                         ?? L("Not reported"),
                     fillsHeight: true,
                     action: action(.supervised, available: snapshot.supervised != nil),
                     actionHint: hint(.supervised, L("supervised devices")))
            StatTile(label: L("Stale"),
                     value: "\(snapshot.staleCount(atDays: staleDays, now: now))",
                     sub: L("No check-in for more than \(staleDays) days"), fillsHeight: true,
                     action: action(.stale, available: true),
                     actionHint: hint(.stale, L("stale devices")))
        }
    }

    private func action(_ filter: SchoolDevicesView.Filter, available: Bool) -> (() -> Void)? {
        guard available, filters.contains(filter), let opens else { return nil }
        return { opens(filter) }
    }

    private func hint(_ filter: SchoolDevicesView.Filter, _ what: String) -> String? {
        opens != nil && filters.contains(filter) ? L("Opens Devices, showing \(what)") : nil
    }

    private var platformLine: String {
        let parts = snapshot.platformCounts.map { "\($0.count) \(LShown($0.platform))" }
        return parts.isEmpty ? L("None collected") : parts.joined(separator: " · ")
    }

    private func percent(_ share: MobileSummary.Share) -> String {
        PercentFormat.whole.text(share.met, of: share.of)
    }
}

struct SchoolDevicesTable: View {
    let rows: [SchoolFleetService.Device]
    let staleDays: Int
    var now = Date()
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Table(rows) {
            TableColumn("Name") {
                Text($0.name.isEmpty ? "—" : $0.name).font(.callout.weight(.medium))
            }
                .width(min: 140, ideal: 140)
            TableColumn("Serial") {
                Text($0.serial.isEmpty ? "—" : $0.serial)
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            .width(min: 110, ideal: 110)
            TableColumn("Model") { Text($0.model.isEmpty ? "—" : $0.model) }
                .width(min: 90, ideal: 90)
            TableColumn("OS") { Text($0.os.isEmpty ? "—" : $0.os).font(Theme.Fonts.mono(11)) }
                .width(min: 90, ideal: 90)
            TableColumn("Managed") { Text(Self.yesNo($0.isManaged)) }
                .width(min: 60, ideal: 60)
            TableColumn("Supervised") { Text(Self.yesNo($0.isSupervised)) }
                .width(min: 70, ideal: 70)
            TableColumn("Last Check-in") { device in
                let stale = device.isStale(atDays: staleDays, now: now)
                // Same icon as the Computers table's stale state.
                HStack(spacing: 4) {
                    if stale {
                        Image(systemName: "clock.badge.exclamationmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Colors.warn)
                            .accessibilityHidden(true)
                    }
                    Text(Self.checkinText(device, now: now))
                        .foregroundStyle(stale ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Last Check-in")
                .accessibilityValue(Self.checkinAccessibilityValue(device, stale: stale, now: now))
            }
            .width(min: 100, ideal: 100)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let device = rows.first(where: { $0.id == ids.first }) {
                SchoolCopyItems(serial: device.serial, name: device.name)
            }
        }
        .font(.callout)
    }

    static func yesNo(_ value: Bool?) -> String {
        value.map { $0 ? L("Yes") : L("No") } ?? "—"
    }

    /// The check-in text, led by "Stale" so the state is not carried by color alone.
    static func checkinAccessibilityValue(
        _ device: SchoolFleetService.Device, stale: Bool, now: Date
    ) -> String {
        let text = checkinText(device, now: now)
        return stale ? L("Stale, \(text)") : text
    }

    static func checkinText(_ device: SchoolFleetService.Device, now: Date) -> String {
        guard let days = device.daysSinceCheckin(now: now) else { return L("Unknown") }
        return days == 0 ? L("Today") : (days == 1 ? L("\(days) day ago") : L("\(days) days ago"))
    }
}

/// Copy serial and name for a School device row; an empty value has no item.
private struct SchoolCopyItems: View {
    let serial: String
    let name: String

    var body: some View {
        if !serial.isEmpty {
            Button(L("Copy Serial Number")) { SystemActions.copyToClipboard(serial) }
        }
        if !name.isEmpty {
            Button(L("Copy Name")) { SystemActions.copyToClipboard(name) }
        }
    }
}
