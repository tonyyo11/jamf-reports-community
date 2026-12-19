import SwiftUI

/// Health Audit's duplicate-serials table: one row per serial shared by two or more records.
/// It opens in the CLI's own order (a stale record first) and sorts on a header click.
struct DuplicateSerialsTable: View {
    let groups: [DuplicateSerialService.SerialGroup]

    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("tableSort.audit.duplicateSerials") private var sortRaw = ""

    private typealias Sort = TableSort<DuplicateSerialService.SerialGroup>

    private var sort: Binding<[Sort]> {
        TableSort.binding(raw: $sortRaw, default: nil, columns: AuditView.duplicateColumns)
    }

    private var sortedGroups: [DuplicateSerialService.SerialGroup] {
        AppLogger.signpost("table-sort") {
            TableSort.sorted(
                groups, by: sort.wrappedValue.first, value: AuditView.duplicateSortValue)
        }
    }

    /// The first click sorts in `order`: Last Contact opens newest first.
    private func token(_ column: AuditView.DuplicateColumn, order: SortOrder = .forward) -> Sort {
        TableSort(column: column.rawValue, order: order)
    }

    var body: some View {
        // Each header keeps its title whole beside the sort chevron in every language (German
        // "Letzter Kontakt" is wider than the 120 pt the column was assumed to need).
        let serial = PageTableMetrics.headerFit(L("Serial"), min: 110, ideal: 140, sortable: true)
        let recordIDs = PageTableMetrics.headerFit(L("Record IDs"), min: 90, ideal: 120)
        let names = PageTableMetrics.headerFit(L("Names"), min: 0, ideal: 160, sortable: true)
        let lastContact = PageTableMetrics.headerFit(
            L("Last Contact"), min: 120, ideal: 120, sortable: true)
        Table(sortedGroups, sortOrder: sort) {
            TableColumn("Serial", sortUsing: token(.serial)) { group in
                Mono(text: group.serial)
            }
            .width(min: serial.min, ideal: serial.ideal)
            TableColumn("Record IDs") { group in
                let ids = group.records.map(\.recordId).joined(separator: ", ")
                Text(ids)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg)
                    .tableCellText(ids)
            }
            .width(min: recordIDs.min, ideal: recordIDs.ideal)
            TableColumn("Names", sortUsing: token(.names)) { group in
                let joined = group.records.map(\.name).joined(separator: ", ")
                Text(joined)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg)
                    .lineLimit(1)
                    .tableCellText(joined)
            }
            .width(min: names.min, ideal: names.ideal)
            TableColumn("Last Contact", sortUsing: token(.lastContact, order: .reverse)) { group in
                Text(Self.newestContactDisplay(group))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .lineLimit(1)
                    .tableCellText(
                        Self.newestContactDisplay(group), whole: Self.lastContactDisplay(group))
            }
            .width(min: lastContact.min, ideal: lastContact.ideal)
        }
        .pageTableHeight(
            rows: groups.count, rowHeight: PageTableMetrics.textRowHeight,
            columns: [serial.ideal, recordIDs.ideal, names.ideal, lastContact.ideal])
    }

    /// The newest record's contact day, which the column sorts by; "—" when none parses.
    static func newestContactDisplay(_ group: DuplicateSerialService.SerialGroup) -> String {
        AuditView.newestLastContact(group)
            .map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—"
    }

    /// Every record's last contact as the CLI printed it, for the cell's tooltip.
    static func lastContactDisplay(_ group: DuplicateSerialService.SerialGroup) -> String {
        group.records
            .map { $0.lastContact.isEmpty ? "—" : $0.lastContact }
            .joined(separator: ", ")
    }
}

#if DEBUG
#Preview("Duplicate serials") {
    func record(_ id: String, _ name: String, _ contact: String) -> DuplicateSerialService.Record {
        .init(recordId: id, name: name, lastContact: contact)
    }
    return Card(padding: 0) {
        DuplicateSerialsTable(groups: [
            .init(serial: "FXTR0001XX", records: [
                record("12", "Example Mac 12", "2025-01-01T00:00:00Z"),
                record("431", "Example Mac 431", "2025-03-01T00:00:00Z"),
            ]),
            .init(serial: "FXTR0002XX", records: [
                record("55", "Example Mac 55", "2025-02-01T00:00:00Z"),
                record("56", "Example Mac 56", ""),
            ]),
            .init(serial: "FXTR0003XX", records: [
                record("90", "Example Mac 90", "2024-11-05T08:30:00Z"),
                record("91", "Example Mac 91", "2024-11-06T08:30:00Z"),
            ]),
        ])
    }
    .padding()
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
