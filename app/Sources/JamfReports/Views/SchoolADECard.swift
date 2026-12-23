import SwiftUI

/// Jamf School's Automated Device Enrollment devices, one row each, on the School overview
/// beside the device health card.
struct SchoolADECard: View {
    let devices: [SchoolFleetService.DEPDevice]

    /// The table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is unsorted.
    @AppStorage("tableSort.school.ade") private var sortRaw = ""

    private typealias Sort = TableSort<SchoolFleetService.DEPDevice>

    enum Column: String, CaseIterable { case serial, name, model, status, profile }

    static let sortColumns = Column.allCases.map(\.rawValue)

    private var sort: Binding<[Sort]> {
        TableSort.binding(raw: $sortRaw, default: nil, columns: Self.sortColumns)
    }

    /// A district's list can run to thousands (sorting 2,000 by serial took about 30 ms), so it
    /// sorts off the main actor and the table shows the rows as they come until that lands.
    @State private var sortedDevices = SortedRows<SchoolFleetService.DEPDevice>()

    private var sortStored: String { sort.wrappedValue.first?.stored ?? "" }

    /// What the sorted rows were, or are to be, built from: either changing re-sorts.
    private struct SortInput: Equatable {
        let rows: [SchoolFleetService.DEPDevice]
        let stored: String
    }

    private func resort(_ input: SortInput) async {
        guard let built = await SortedRows.built(
            source: input.rows, by: sort.wrappedValue.first, value: Self.sortValue)
        else { return }
        sortedDevices = built
    }

    private func token(_ column: Column) -> Sort { TableSort(column: column.rawValue) }

    /// A blank School value is a dash in the cell, so it is absent here. Status sorts by the
    /// words it shows, not Apple's raw lowercase value.
    nonisolated static func sortValue(
        _ device: SchoolFleetService.DEPDevice, _ column: String
    ) -> SortValue? {
        switch Column(rawValue: column) {
        case .serial: SortValue.nonEmpty(device.serial)
        case .name: SortValue.nonEmpty(device.name)
        case .model: SortValue.nonEmpty(device.model)
        case .status: device.status.isEmpty ? nil : SortValue.nonEmpty(statusText(device.status))
        case .profile: SortValue.nonEmpty(device.profile)
        case nil: nil
        }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Automated Device Enrollment"),
                              trailing: "\(devices.count)")
                // Headers keep room for the sort chevron beside their title.
                let status = PageTableMetrics.headerFit(
                    L("Status"), min: 80, ideal: 80, sortable: true)
                let serial = PageTableMetrics.headerFit(
                    L("Serial"), min: 110, ideal: 110, sortable: true)
                Table(sortedDevices.shown(for: devices, sort: sortStored), sortOrder: sort) {
                    TableColumn("Serial", sortUsing: token(.serial)) {
                        let serial = Self.cell($0.serial)
                        Text(serial).font(Theme.Fonts.mono(11)).tableCellText(serial)
                    }
                    .width(min: serial.min, ideal: serial.ideal)
                    TableColumn("Name", sortUsing: token(.name)) { dashedText(Self.cell($0.name)) }
                        .width(min: 120, ideal: 120)
                    TableColumn("Model", sortUsing: token(.model)) {
                        dashedText(Self.cell($0.model))
                    }
                    .width(min: 90, ideal: 90)
                    TableColumn("Status", sortUsing: token(.status)) {
                        dashedText(Self.statusText($0.status))
                    }
                    .width(min: status.min, ideal: status.ideal)
                    TableColumn("Profile", sortUsing: token(.profile)) {
                        dashedText(Self.cell($0.profile))
                    }
                    .width(min: 100, ideal: 100)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let device = devices.first(where: { $0.id == ids.first }) {
                        SchoolCopyItems(serial: device.serial, name: device.name)
                    }
                }
                .font(.callout)
                .pageTableHeight(
                    rows: devices.count, columns: [serial.ideal, 120, 90, status.ideal, 100])
            }
        }
        .task(id: SortInput(rows: devices, stored: sortStored)) {
            await resort(SortInput(rows: devices, stored: sortStored))
        }
    }

    /// A blank School value reads as a dash, not an empty cell.
    nonisolated static func cell(_ value: String) -> String { value.isEmpty ? "—" : value }

    /// A cell's text with its dash spoken, and the whole value on hover where the narrowest
    /// window cuts it ("Profile assig…", "iPad (10th ge…").
    private func dashedText(_ shown: String) -> some View {
        Text(shown).tableCellText(shown)
    }

    /// Apple's ADE profile status as Jamf School passes it through (lowercase); any other
    /// value is shown as reported.
    nonisolated static func statusText(_ status: String) -> String {
        switch status.lowercased() {
        case "empty": L("No profile")
        case "assigned": L("Profile assigned")
        case "pushed": L("Profile pushed")
        case "removed": L("Profile removed")
        default: cell(status)
        }
    }
}

/// Copy serial and name for a School device row; an empty value has no item.
struct SchoolCopyItems: View {
    let serial: String
    let name: String

    var body: some View {
        ForEach(Self.items(serial: serial, name: name), id: \.label) { item in
            Button(item.label) { SystemActions.copyToClipboard(item.value) }
        }
    }

    nonisolated static func items(
        serial: String, name: String
    ) -> [(label: String, value: String)] {
        [(L("Copy Serial Number"), serial), (L("Copy Name"), name)].filter { !$0.value.isEmpty }
    }
}

#if DEBUG
@MainActor private func adePreview(sorts: [String: String] = [:]) -> some View {
    let defaults = previewDefaults(suite: previewSuite("JRCPreview.ade", sorts), sorts: sorts)
    return SchoolADECard(devices: DemoData.schoolSnapshot.depDevices)
        .defaultAppStorage(defaults)
        .padding(.horizontal, Theme.Metrics.pagePadH)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .padding(.vertical)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("School ADE") { adePreview() }
#Preview("School ADE, sorted by status") {
    adePreview(sorts: ["tableSort.school.ade": "status:asc"])
}
#endif
