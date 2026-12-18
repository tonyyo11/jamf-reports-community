import SwiftUI

/// Jamf School's Automated Device Enrollment devices, one row each, on the School overview
/// beside the device health card.
struct SchoolADECard: View {
    let devices: [SchoolFleetService.DEPDevice]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Automated Device Enrollment"),
                              trailing: "\(devices.count)")
                Table(devices) {
                    TableColumn("Serial") { Text($0.serial).font(Theme.Fonts.mono(11)) }
                        .width(min: 110, ideal: 110)
                    TableColumn("Name") { Text(Self.cell($0.name)) }
                        .width(min: 120, ideal: 120)
                    TableColumn("Model") { Text(Self.cell($0.model)) }
                        .width(min: 90, ideal: 90)
                    TableColumn("Status") { Text(Self.statusText($0.status)) }
                        .width(min: 80, ideal: 80)
                    TableColumn("Profile") { Text(Self.cell($0.profile)) }
                        .width(min: 100, ideal: 100)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let device = devices.first(where: { $0.id == ids.first }) {
                        SchoolCopyItems(serial: device.serial, name: device.name)
                    }
                }
                .font(.callout)
                .pageTableHeight(rows: devices.count, columns: [110, 120, 90, 80, 100])
            }
        }
    }

    /// A blank School value reads as a dash, not an empty cell.
    nonisolated static func cell(_ value: String) -> String { value.isEmpty ? "—" : value }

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
