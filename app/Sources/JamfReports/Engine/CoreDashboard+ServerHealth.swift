import Foundation

extension CoreDashboard {

    // MARK: - Server and Admin Health
    // Source: the server-health snapshots through `ServerHealth`.

    func writeServerAdminHealth() throws {
        let warningDays = config.thresholds?.resolvedCertWarningDays
            ?? ManagementHealth.defaultWarningDays
        let health = ServerHealth.load(
            dataDir: dataDir, warningDays: warningDays, now: now, optIn: optInKinds,
            maxAgeHours: config.jamfCli?.resolvedMaxCacheAgeHours)
        try requireServerHealthData(health)

        let ws = workbook.addSheet(SheetID.serverAdminHealth.rawValue)
        var row = ws.writeSheetHeader(
            title: t("Server and Admin Health"),
            subtitle: "Warning window: \(warningDays) days | Generated: \(ISO8601Time.string(now))",
            ncols: 5)
        ws.setColumnWidth(0, 0, 28)
        ws.setColumnWidth(1, 1, 22)
        ws.setColumnWidth(2, 2, 12)
        ws.setColumnWidth(3, 3, 44)
        ws.setColumnWidth(4, 4, 22)
        ws.setColumnWidth(5, 5, 20)

        ws.write("Credentials", row: row, col: 0, format: .header)
        row += 1
        let headers = ["Credential", "Expires", "Days left", "State", "As of"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        // Volume purchasing tokens have their own section, beside their licences.
        for credential in health.credentials
        where credential.fact != .notCollected && !Self.isVolumePurchasing(credential) {
            writeCredentialRow(ws, credential, row: row)
            row += 1
        }
        if health.adeSyncs != .notCollected {
            row += 1
            row = writeADESyncs(ws, health, row: row)
        }
        if health.notifications != .notCollected {
            row += 1
            row = writeNotifications(ws, health, row: row)
        }
        if health.volumePurchasing != .notCollected {
            row += 1
            row = writeVolumePurchasing(ws, health, row: row)
        }
        let hygiene = health.adminHygiene.filter { $0.fact != .notCollected }
        if !hygiene.isEmpty {
            row += 1
            writeAdminHygiene(ws, hygiene, row: row)
        }
    }

    /// A tab of refusals would say nothing (the Audit card carries those), so it is skipped,
    /// saying which of three things happened.
    private func requireServerHealthData(_ health: ServerHealth) throws {
        let facts = health.credentials.map { (Self.kind(ofCredentialKey: $0.key), $0.fact) }
            + [(ServerHealth.notificationsKind, health.notifications),
               (ServerHealth.vppKind, health.volumePurchasing),
               (ServerHealth.adeSyncsKind, health.adeSyncs)]
            + health.adminHygiene.map { ($0.kind, $0.fact) }
        let attempted = facts.filter { $0.1 != .notCollected }
        if attempted.contains(where: { if case .value = $0.1 { return true } else { return false } }) {
            return
        }
        if let unreadable = attempted.first(where: { $0.1 == .unreadable }) {
            let line = "[warn] Server and Admin Health: the \(unreadable.0) snapshot could not "
                + "be read; the sheet was skipped."
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: line))
            } else {
                print("  " + line)
            }
            throw CoreDashboardError.nothingToShow(
                "The \(unreadable.0) snapshot could not be read")
        }
        guard !attempted.isEmpty else { throw CoreDashboardError.noServerHealthData }
        throw CoreDashboardError.nothingToShow(
            "Every server-health source is not permitted or not set up on this server")
    }

    /// Counts only, as the opt-in reductions save them: never a name, email or client ID.
    private func writeAdminHygiene(
        _ ws: Worksheet, _ rows: [ServerHealth.HygieneRow], row start: Int
    ) {
        var row = start
        ws.write("Admin hygiene", row: row, col: 0, format: .header)
        row += 1
        for (col, header) in ["Source", "Figure", "Count"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for entry in rows {
            guard case .value(let fact, _) = entry.fact else {
                ws.write(entry.label, row: row, col: 0, format: .cell)
                ws.write(ServerHealth.text(for: entry.fact), row: row, col: 1, format: .yellow)
                row += 1
                continue
            }
            for figure in ServerHealth.figures(of: fact) {
                ws.write(entry.label, row: row, col: 0, format: .cell)
                ws.write(figure.label, row: row, col: 1, format: .cell)
                ws.write(figure.count, row: row, col: 2, format: .cell)
                row += 1
            }
        }
    }

    /// Notifications by type as Jamf names them; Jamf filters them by user and site, so zero
    /// is what this login sees.
    @discardableResult
    private func writeNotifications(
        _ ws: Worksheet, _ health: ServerHealth, row start: Int
    ) -> Int {
        var row = start
        ws.write("Notifications", row: row, col: 0, format: .header)
        if let asOf = health.notificationsAsOf {
            ws.write("As of \(ISO8601Time.string(asOf))", row: row, col: 1, format: .cell)
        }
        row += 1
        guard let (figure, stale) = health.notificationFigure else {
            ws.write(ServerHealth.text(for: health.notifications), row: row, col: 0, format: .yellow)
            return row + 1
        }
        // A kind that has failed since: the figure is the last one landed, not today's.
        if let stale {
            ws.write(
                "As of \(ServerHealth.day(stale)), no longer measured", row: row, col: 0,
                format: .yellow)
            row += 1
        }
        for (col, header) in ["Type", "Count"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        if figure.total == 0 {
            ws.write(ServerHealth.text(for: health.notifications), row: row, col: 0, format: .cell)
            return row + 1
        }
        for entry in figure.shown {
            ws.write(entry.name, row: row, col: 0, format: .cell)
            ws.write(entry.count, row: row, col: 1, format: .cell)
            row += 1
        }
        if figure.types.count > figure.shown.count {
            ws.write(
                "\(figure.shown.count) of \(figure.types.count) types", row: row, col: 0,
                format: .cell)
            row += 1
        }
        return row
    }

    /// The newest sync of each ADE instance; a failing one is red. Names are the instances'
    /// own labels from Jamf Pro.
    private func writeADESyncs(_ ws: Worksheet, _ health: ServerHealth, row start: Int) -> Int {
        var row = start
        ws.write("ADE syncs", row: row, col: 0, format: .header)
        if let asOf = health.adeSyncsAsOf {
            ws.write("As of \(ISO8601Time.string(asOf))", row: row, col: 1, format: .cell)
        }
        row += 1
        guard case .value(.adeSyncs(let syncs), let stale) = health.adeSyncs else {
            ws.write(ServerHealth.text(for: health.adeSyncs), row: row, col: 0, format: .yellow)
            return row + 1
        }
        if let stale {
            ws.write("As of \(ServerHealth.day(stale)), no longer measured", row: row, col: 0,
                     format: .yellow)
            row += 1
        }
        for (col, header) in ["Instance", "Newest sync", "State"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        guard !syncs.isEmpty else {
            ws.write("No ADE instances", row: row, col: 0, format: .cell)
            return row + 1
        }
        for sync in syncs {
            let format: CellFormat = sync.isFailing ? .red : .cell
            ws.write(sync.name ?? "Unknown instance", row: row, col: 0, format: format)
            ws.write(sync.newest.map(ISO8601Time.string) ?? "Not reported", row: row, col: 1,
                     format: format)
            ws.write(sync.state ?? "Not reported", row: row, col: 2, format: format)
            row += 1
        }
        return row
    }

    private static func kind(ofCredentialKey key: String) -> String {
        key == "ca" ? ServerHealth.caKind : key == "sso" ? ServerHealth.ssoKind : key
    }

    private static func isVolumePurchasing(_ row: ServerHealth.CredentialRow) -> Bool {
        ServerHealth.isVolumePurchasingKey(row.key)
    }

    /// One row per location: its token's expiry beside its licences (used of purchased). A
    /// count Jamf did not report stays blank, never 0.
    private func writeVolumePurchasing(
        _ ws: Worksheet, _ health: ServerHealth, row start: Int
    ) -> Int {
        var row = start
        ws.write("Volume purchasing licences", row: row, col: 0, format: .header)
        if let asOf = health.volumePurchasingAsOf {
            ws.write("As of \(ISO8601Time.string(asOf))", row: row, col: 1, format: .cell)
        }
        row += 1
        guard case .value(.licences(let figures), let stale) = health.volumePurchasing else {
            ws.write(ServerHealth.text(for: health.volumePurchasing), row: row, col: 0,
                     format: .yellow)
            return row + 1
        }
        if let stale {
            ws.write("As of \(ServerHealth.day(stale)), no longer measured", row: row, col: 0,
                     format: .yellow)
            row += 1
        }
        let headers = ["Location", "Token expires", "Days left", "State", "Licences used",
                       "Licences purchased"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        guard !figures.isEmpty else {
            ws.write("No volume purchasing locations", row: row, col: 0, format: .cell)
            return row + 1
        }
        let tokens = health.credentials.filter(Self.isVolumePurchasing)
        for (index, figure) in figures.enumerated() {
            ws.write(figure.name ?? "Unknown location", row: row, col: 0, format: .cell)
            if index < tokens.count,
               case .value(.credential(let credential), _) = tokens[index].fact {
                let format: CellFormat = credential.state == .expired ? .red
                    : credential.state == .expiring ? .yellow : .cell
                ws.write(ServerHealth.expiryDay(credential) ?? "", row: row, col: 1, format: format)
                if let left = credential.daysLeft {
                    ws.write(left, row: row, col: 2, format: format)
                }
                ws.write(ManagementReport.stateText(credential.state), row: row, col: 3,
                         format: format)
            }
            if let used = figure.used { ws.write(used, row: row, col: 4, format: .cell) }
            if let purchased = figure.purchased {
                ws.write(purchased, row: row, col: 5, format: .cell)
            }
            row += 1
        }
        return row
    }

    private func writeCredentialRow(
        _ ws: Worksheet, _ row: ServerHealth.CredentialRow, row line: Int
    ) {
        guard case .value(.credential(let credential), let stale) = row.fact else {
            ws.write(row.reportTitle, row: line, col: 0, format: .cell)
            ws.write(ServerHealth.text(for: row.fact), row: line, col: 3, format: .yellow)
            return
        }
        let format: CellFormat = credential.state == .expired ? .red
            : credential.state == .expiring ? .yellow : .cell
        ws.write(row.reportTitle, row: line, col: 0, format: format)
        ws.write(ServerHealth.expiryDay(credential) ?? "", row: line, col: 1, format: format)
        if let left = credential.daysLeft { ws.write(left, row: line, col: 2, format: format) }
        let state = ServerHealth.noSSOCertificate(credential)
            ? "No certificate uploaded" : ManagementReport.stateText(credential.state)
        let note = stale.map { " (as of \(ServerHealth.day($0)), no longer measured)" } ?? ""
        ws.write(state + note, row: line, col: 3, format: format)
        if let asOf = row.asOf {
            ws.write(ISO8601Time.string(asOf), row: line, col: 4, format: .cell)
        }
    }
}
