import Foundation

extension CoreDashboard {
    /// The server's SSO, check-in, re-enrollment and log retention settings and its restricted-
    /// software record count: a section per group with every saved value and its last change.
    /// Facts, never judged.
    func writeManagementSettings() throws {
        let settings = ManagementSettings.load(
            dataDir: dataDir, maxCacheAgeHours: ReportConfig.cacheAgeHours(config), now: now)
        for state in settings.groups where state.fact == .unreadable {
            let line = "[warn] Management Settings: the \(state.group.rawValue) snapshot could "
                + "not be read."
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: line))
            } else {
                print("  " + line)
            }
        }
        if settings.isEmpty {
            throw CoreDashboardError.noCachedData(
                names: ManagementSettings.Group.allCases.map(\.rawValue))
        }
        let ws = workbook.addSheet(SheetID.managementSettings.rawValue)
        var row = ws.writeSheetHeader(
            title: t("Management Settings"),
            subtitle: "Settings as Jamf Pro reports them; not judged | "
                + "Generated: \(ISO8601Time.string(now))",
            ncols: 3)
        ws.setColumnWidth(0, 0, 40)
        ws.setColumnWidth(1, 2, 28)
        // A mobile-only fleet collects no Mac-only group, so an old one is not shown as current.
        let mobileOnly = FleetState.load(dataDir: dataDir, now: now).skipped.contains(.mac)
        for state in settings.groups
        where state.fact != .notCollected && (!mobileOnly || state.group.isServerWide) {
            row = writeSettingsGroup(ws, state, row: row) + 1
        }
    }

    private func writeSettingsGroup(
        _ ws: Worksheet, _ state: ManagementSettings.GroupState, row start: Int
    ) -> Int {
        var row = start
        ws.write(state.group.name, row: row, col: 0, format: .header)
        if let stale = state.stale {
            ws.write("As of \(ISO8601Time.string(stale)), no longer current", row: row, col: 1,
                     format: .yellow)
        }
        row += 1
        guard let values = state.values else {
            ws.write(ServerHealth.text(for: state.fact), row: row, col: 0,
                     format: state.fact == .unreadable ? .yellow : .cell)
            return row + 1
        }
        for (col, header) in ["Setting", "Value", "Last changed"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for entry in values.rows {
            ws.write(entry.label, row: row, col: 0, format: .cell)
            ws.write(ManagementSettings.text(entry.value), row: row, col: 1, format: .cell)
            row += 1
        }
        ws.write("Last changed", row: row, col: 0, format: .cell)
        ws.write(ManagementSettings.historyText(state), row: row, col: 2, format: .cell)
        return row + 1
    }
}
