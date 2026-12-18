import SwiftUI

/// A row of the device list: a group header or a device. `DisclosureTableRow` needs its header
/// and its content rows to be one type.
enum DeviceTableRow: Identifiable, Sendable {
    case header(DeviceGroup)
    case device(FleetDevice)

    /// The "Not set" group's id; it has no "group:" prefix, so no group name can produce it.
    static let notSetID = "notset"

    var id: String {
        switch self {
        case .header(let group): group.name.isEmpty ? Self.notSetID : "group:\(group.name)"
        case .device(let device): "device:\(device.key)"
        }
    }
}

/// The table's sort token. The table never sorts: `DeviceQuery.apply` does, by the
/// `DeviceSort` this stands for, so a count and its list stay the same function.
struct DeviceColumnSort: SortComparator {
    var column: DeviceColumn
    var order: SortOrder = .forward

    func compare(_ lhs: DeviceTableRow, _ rhs: DeviceTableRow) -> ComparisonResult { .orderedSame }

    var deviceSort: DeviceSort {
        DeviceSort(column: DeviceColumns.sortColumn(column), ascending: order == .forward)
    }

    /// The token for `sort` among `columns`; name when its column is not shown.
    static func token(for sort: DeviceSort, in columns: [DeviceColumn]) -> DeviceColumnSort {
        let column = columns.first { DeviceColumns.sortColumn($0) == sort.column } ?? .name
        return DeviceColumnSort(column: column, order: sort.ascending ? .forward : .reverse)
    }
}

/// The device list's table: one row per device, or collapsible groups with "n of N" headers.
struct DeviceTable: View {
    let result: DeviceQueryResult
    let columns: [DeviceColumn]
    /// `DeviceColumns.serialWidth` over the listed devices.
    var serialWidth: CGFloat = 96
    let field: DeviceGroupField?
    let staleRule: StaleRule
    /// `FleetDeviceStore.fileVaultNoted()`.
    var fileVaultNoted: Set<String> = []
    @Binding var sort: DeviceSort
    /// A double-click or Return on a device row; a group header opens nothing.
    var onOpen: (FleetDevice) -> Void = { _ in }

    /// A group holding more devices than this starts collapsed.
    static let collapseOver = 25

    @State private var expanded: [String: Bool] = [:]
    @State private var selected: DeviceTableRow.ID?

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        let riskWidth = DeviceColumns.riskWidth(differentiate: differentiate)
        Table(of: DeviceTableRow.self, selection: $selected, sortOrder: sortOrder) {
            TableColumnForEach(columns, id: \.self) { column in
                TableColumn(DeviceColumns.title(column), sortUsing: DeviceColumnSort(column: column)) {
                    DeviceTableCell(
                        row: $0, column: column, isFirst: column == columns.first, field: field,
                        staleRule: staleRule, fileVaultNoted: fileVaultNoted)
                }
                // The first column also carries each group's name and count. The last column
                // takes the width the others leave, so the table reaches the page edge.
                .width(min: width(column, riskWidth).min, ideal: width(column, riskWidth).ideal,
                       max: column == columns.last ? nil : width(column, riskWidth).ideal + 24)
            }
        } rows: {
            if let groups = result.groups {
                ForEach(groups, id: \.name) { group in
                    DisclosureTableRow(DeviceTableRow.header(group), isExpanded: expansion(group)) {
                        ForEach(group.rows) { TableRow(DeviceTableRow.device($0)) }
                    }
                }
            } else {
                ForEach(result.rows) { TableRow(DeviceTableRow.device($0)) }
            }
        }
        // Group names repeat across fields (a Department and a Building both "North").
        .onChange(of: field) { expanded = [:] }
        // Double-click or Return opens a device; arrow keys only move the selection.
        .contextMenu(forSelectionType: DeviceTableRow.ID.self, menu: { ids in
            if let device = ids.first.flatMap({ Self.device($0, in: result) }) {
                ForEach(Self.copyItems(device), id: \.label) { item in
                    Button(item.label) { SystemActions.copyToClipboard(item.value) }
                }
            }
        }, primaryAction: { ids in
            if let device = ids.first.flatMap({ Self.device($0, in: result) }) { onOpen(device) }
        })
    }

    private func width(
        _ column: DeviceColumn, _ riskWidth: CGFloat
    ) -> (min: CGFloat, ideal: CGFloat) {
        DeviceColumns.screenWidth(
            column, among: columns, riskWidth: riskWidth, serialWidth: serialWidth)
    }

    private var sortOrder: Binding<[DeviceColumnSort]> {
        Binding(
            get: { [DeviceColumnSort.token(for: sort, in: columns)] },
            set: { if let first = $0.first { sort = first.deviceSort } })
    }

    /// A row's Copy commands: its name and serial, where the device has them.
    nonisolated static func copyItems(_ device: FleetDevice) -> [(label: String, value: String)] {
        [(L("Copy Name"), device.name), (L("Copy Serial Number"), device.serial)]
            .compactMap { label, value in
                value.flatMap { $0.isEmpty ? nil : (label, $0) }
            }
    }

    /// The device a row id names; nil for a group header.
    nonisolated static func device(
        _ id: DeviceTableRow.ID, in result: DeviceQueryResult
    ) -> FleetDevice? {
        result.rows.first { DeviceTableRow.device($0).id == id }
    }

    private func expansion(_ group: DeviceGroup) -> Binding<Bool> {
        let id = DeviceTableRow.header(group).id
        return Binding(
            get: { expanded[id] ?? Self.startsExpanded(group) },
            set: { expanded[id] = $0 })
    }

    static func startsExpanded(_ group: DeviceGroup) -> Bool { group.rows.count <= collapseOver }
}

/// One cell: a device's value, or on a header row the group's name and count in the first column.
private struct DeviceTableCell: View {
    let row: DeviceTableRow
    let column: DeviceColumn
    let isFirst: Bool
    let field: DeviceGroupField?
    let staleRule: StaleRule
    let fileVaultNoted: Set<String>

    var body: some View {
        switch row {
        case .device(let device):
            DeviceCell(column: column, device: device, staleRule: staleRule,
                       fileVaultNoted: fileVaultNoted.contains(device.key))
        case .header(let group):
            if isFirst {
                Text(DeviceListText.groupHeader(group, field: field))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                    .lineLimit(1)
                    .frame(minHeight: PageTableMetrics.deviceNameMinHeight, alignment: .leading)
            }
        }
    }
}
