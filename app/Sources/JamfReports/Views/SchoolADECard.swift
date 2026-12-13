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
                    if let device = devices.first(where: { $0.id == ids.first }) {
                        SchoolCopyItems(serial: device.serial, name: device.name)
                    }
                }
                .font(.callout)
                .pageTableHeight(rows: devices.count)
            }
        }
    }
}

/// Copy serial and name for a School device row; an empty value has no item.
struct SchoolCopyItems: View {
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
