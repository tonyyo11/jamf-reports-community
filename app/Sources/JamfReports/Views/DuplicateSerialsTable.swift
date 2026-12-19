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
        Table(sortedGroups, sortOrder: sort) {
            TableColumn("Serial", sortUsing: token(.serial)) { group in
                Mono(text: group.serial)
            }
            .width(min: 110, ideal: 140)
            TableColumn("Record IDs") { group in
                Text(group.records.map(\.recordId).joined(separator: ", "))
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg)
            }
            .width(min: 90, ideal: 120)
            TableColumn("Names", sortUsing: token(.names)) { group in
                let names = group.records.map(\.name).joined(separator: ", ")
                Text(names)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg)
                    .lineLimit(1)
                    .help(names)
            }
            TableColumn("Last Contact", sortUsing: token(.lastContact, order: .reverse)) { group in
                Text(Self.newestContactDisplay(group))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .lineLimit(1)
                    .help(Self.lastContactDisplay(group))
                    .spokenDash(Self.newestContactDisplay(group))
            }
        }
        .pageTableHeight(
            rows: groups.count, rowHeight: PageTableMetrics.textRowHeight,
            columns: [140, 120, 160, 120])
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
