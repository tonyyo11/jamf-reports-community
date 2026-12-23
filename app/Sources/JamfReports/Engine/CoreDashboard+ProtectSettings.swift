import Foundation

extension CoreDashboard {
    private enum SettingsReading {
        case notCollected, unreadable
        case values([String: Any])
    }

    /// Jamf Protect's data forwarding, data retention and configuration freeze, as the reduced
    /// snapshots hold them. A kind that did not land reads "Not collected", never off or 0.
    func writeProtectSettings() throws {
        let kinds = [
            ReportEngine.protectDataForwardingKind, ReportEngine.protectDataRetentionKind,
            ReportEngine.protectConfigFreezeKind,
        ]
        let readings = kinds.map(readSettings)
        let landed = readings.contains { if case .notCollected = $0 { false } else { true } }
        guard landed else { throw CoreDashboardError.noCachedData(names: kinds) }
        let ws = workbook.addSheet(SheetID.protectSettings.rawValue)
        var row = ws.writeSheetHeader(
            title: t("Protect Settings"),
            subtitle: "Settings as Jamf Protect reports them; not judged | "
                + "Generated: \(ISO8601Time.string(now))",
            ncols: 2)
        ws.setColumnWidth(0, 0, 36)
        ws.setColumnWidth(1, 1, 28)
        let sections: [(title: String, rows: [(label: String, key: String, days: Bool)])] = [
            ("Data forwarding", [("Amazon S3", "s3", false), ("Microsoft Sentinel", "sentinel", false),
                                 ("Microsoft Sentinel v2", "sentinelV2", false)]),
            ("Data retention", [
                ("Database log retention", "databaseLogDays", true),
                ("Database log records", "databaseLogRecordCount", false),
                ("Database alert retention", "databaseAlertDays", true),
                ("Database alert records", "databaseAlertRecordCount", false),
                ("Cold alert retention", "coldAlertDays", true),
                ("Last updated", "updated", false),
            ]),
            ("Configuration freeze", [("Configuration freeze", "configFreeze", false)]),
        ]
        for (section, reading) in zip(sections, readings) {
            ws.write(section.title, row: row, col: 0, format: .header)
            row += 1
            guard case .values(let values) = reading else {
                var text = "Not collected"
                if case .unreadable = reading { text = ProtectConfiguration.unreadableNote }
                ws.write(text, row: row, col: 0, format: .cell)
                row += 2
                continue
            }
            for entry in section.rows {
                // A figure the payload left out is not shown as 0 or off.
                guard let value = values[entry.key] else {
                    if section.title == "Data retention" && entry.key == "updated" { continue }
                    ws.write(entry.label, row: row, col: 0, format: .cell)
                    ws.write("Not reported", row: row, col: 1, format: .cell)
                    row += 1
                    continue
                }
                ws.write(entry.label, row: row, col: 0, format: .cell)
                // A record count is a number cell, so it sorts and sums as one.
                if !entry.days, let count = value as? NSNumber,
                   CFGetTypeID(count) != CFBooleanGetTypeID() {
                    ws.write(count.intValue, row: row, col: 1, format: .cell)
                } else {
                    ws.write(settingText(value, days: entry.days), row: row, col: 1, format: .cell)
                }
                row += 1
            }
            row += 1
        }
    }

    private func readSettings(_ kind: String) -> SettingsReading {
        do {
            let object = try loadLatestJSON(names: [kind]) { $0 is [String: Any] }
            return (object as? [String: Any]).map(SettingsReading.values) ?? .unreadable
        } catch CoreDashboardError.noCachedData {
            return .notCollected
        } catch {
            return .unreadable
        }
    }

    private func settingText(_ value: Any, days: Bool) -> String {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "On" : "Off" }
            let n = number.intValue
            return "\(n) \(n == 1 ? "day" : "days")"
        }
        return value as? String ?? ProtectConfiguration.unreadableNote
    }
}
