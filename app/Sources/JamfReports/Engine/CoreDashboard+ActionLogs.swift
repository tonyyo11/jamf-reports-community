import Foundation

extension CoreDashboard {
    /// The mass-action log as counts of action type by status for the last 30 days, waiting
    /// actions of any age. Written whenever the source is switched on, so a reader sees why it has
    /// no counts: a state is one sentence, never a grid of zeros. Not switched on: the sheet is skipped
    /// (a return would count as written and keep an empty workbook from throwing `noCachedData`).
    func writeActionLogs() throws {
        guard optInKinds.contains(ServerHealth.actionLogsKind) else {
            throw CoreDashboardError.nothingToShow(
                "action-logs is not switched on in jamf_cli.collect_opt_in")
        }
        let (state, asOf) = ServerHealth.loadActionLogs(
            dataDir: dataDir, now: now, maxAgeHours: ReportConfig.cacheAgeHours(config))
        if state == .unreadable {
            let line = "[warn] Action Logs: the action-logs snapshot could not be read."
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: line))
            } else {
                print("  " + line)
            }
        }
        let window = "last \(ServerHealth.ActionLogs.windowDays) days; "
            + "waiting actions of any age"
        let figure: ServerHealth.ActionLogs?
        var stale: Date?
        if case .value(.actionLogs(let counts), let since) = state {
            figure = counts
            stale = since
        } else {
            figure = nil
        }
        let subtitle = (asOf.map { "As of \(ServerHealth.day($0)), \(window)" }
            ?? "Last \(window)") + " | Generated: \(ISO8601Time.string(now))"
        let ws = workbook.addSheet(SheetID.actionLogs.rawValue)
        var row = ws.writeSheetHeader(title: t("Action Logs"), subtitle: subtitle, ncols: 10)
        ws.setColumnWidth(0, 0, 22)
        ws.setColumnWidth(1, 9, 16)
        // A figure that is no longer measured is dated on every path, a zero included.
        let dated = stale.map { "As of \(ServerHealth.day($0)), no longer measured" }
        guard let figure, figure.total > 0 else {
            let sentence = figure.map(ServerHealth.actionLogsText)
                ?? ServerHealth.actionLogsStateText(
                    state, siteScope: SiteScope.persisted(dataDir: dataDir))
            ws.write(dated.map { "\(sentence) (\($0))" } ?? sentence, row: row, col: 0,
                     format: state == .unreadable || dated != nil ? .yellow : .cell)
            return
        }
        if let dated {
            ws.write(dated, row: row, col: 0, format: .yellow)
            row += 1
        }
        let statuses = ServerHealth.ActionLogs.statuses
        ws.write("Action", row: row, col: 0, format: .header)
        for (col, status) in statuses.enumerated() {
            ws.write(Self.actionLogsStatusName(status), row: row, col: col + 1, format: .header)
        }
        ws.write("Total", row: row, col: statuses.count + 1, format: .header)
        row += 1
        for type in ServerHealth.ActionLogs.types {
            ws.write(type.prefix(1) + type.dropFirst().lowercased(), row: row, col: 0, format: .cell)
            for (col, status) in statuses.enumerated() {
                ws.write(figure.count(type: type, status: status), row: row, col: col + 1,
                         format: .cell)
            }
            ws.write(figure.total(type: type), row: row, col: statuses.count + 1, format: .cell)
            row += 1
        }
        ws.write(ServerHealth.ActionLogs.notRecognisedLabel, row: row, col: 0, format: .cell)
        ws.write(figure.notRecognised, row: row, col: statuses.count + 1, format: .cell)
    }

    /// "AWAITING_APPROVAL" as "Awaiting approval".
    private static func actionLogsStatusName(_ status: String) -> String {
        let words = status.lowercased().split(separator: "_").joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}
