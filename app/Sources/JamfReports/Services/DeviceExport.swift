import Foundation

/// The device list as CSV: the rows the query matched, in the order shown, with the shown
/// columns, then Department (when a listed device has one), Group (when grouped), Reason (when
/// Needs attention is on) and Collected.
/// Always English, like every other export.
enum DeviceExport {
    /// `devices` is the workspace's whole list; the query picks the rows and the columns.
    /// `fileVaultNoted` is `FleetDeviceStore.fileVaultNoted()`.
    static func csv(
        devices: [FleetDevice], query: DeviceQuery, resolved: DeviceQueryInputs,
        fileVaultNoted: Set<String> = []
    ) -> String {
        Localization.english {
            let result = query.apply(to: devices, resolved: resolved)
            let shown = DeviceColumns.shown(devices: devices, query: query)
            let columns = shown.filter { $0 != .reason }
            let reason = shown.contains(.reason)
            let department = result.rows.contains { $0.groups.department != nil }
            var header = columns.map(DeviceColumns.title)
            if department { header.append(L("Department")) }
            if query.group != nil { header.append(L("Group")) }
            if reason { header.append(DeviceColumns.title(.reason)) }
            header.append(L("Collected"))

            // Grouped: group by group, as the table lists them.
            let rows: [(group: String?, device: FleetDevice)] = result.groups.map { groups in
                groups.flatMap { group in
                    let title = DeviceColumns.groupTitle(group.name, field: query.group)
                    return group.rows.map { (title, $0) }
                }
            } ?? result.rows.map { (nil, $0) }
            let lines = rows.map { row -> String in
                let noted = fileVaultNoted.contains(row.device.key)
                var cells = columns.map {
                    DeviceColumns.text($0, of: row.device, export: true, fileVaultNoted: noted)
                }
                if department { cells.append(row.device.groups.department ?? "") }
                if let group = row.group { cells.append(group) }
                if reason { cells.append(DeviceColumns.text(.reason, of: row.device)) }
                cells.append(DeviceColumns.day(row.device.collected))
                return cells.map(CSVFields.csvField).joined(separator: ",")
            }
            return ([header.map(CSVFields.csvField).joined(separator: ",")] + lines)
                .joined(separator: "\r\n") + "\r\n"
        }
    }
}
