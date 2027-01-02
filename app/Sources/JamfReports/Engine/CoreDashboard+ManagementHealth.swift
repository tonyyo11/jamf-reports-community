import Foundation

extension CoreDashboard {

    // MARK: - Management Health
    // Source: the `computers` and per-Mac section snapshots through `ManagementHealth`, and the
    // newest `device-enrollment-instances` snapshot through `EnrollmentTokenSnapshot`.

    func writeManagementHealth() throws {
        let names = ["computers", "computers-list", "computers_list"]
        let now = self.now
        let warningDays = config.thresholds?.resolvedCertWarningDays
            ?? ManagementHealth.defaultWarningDays
        var computers: [[String: Any]] = []
        var unreadable = false
        let health: ManagementHealth?
        do {
            computers = try loadManagementComputers(names, unreadable: &unreadable)
            health = ManagementReport.health(
                computers: computers, compliance: managementCompliance(),
                complianceDate: managementComplianceDate(), rule: config.staleRule,
                warningDays: warningDays, checkInsAsOf: macJudging, now: now,
                serverVersion: ManagementHealth.serverVersion(dataDir: dataDir),
                sections: MacSectionFacts.load(dataDir: dataDir, now: now),
                diskLevels: config.thresholds?.resolvedDiskLevels ?? .defaults, onLine: onLine)
            if health == nil { throw CoreDashboardError.noCachedData(names: names) }
        } catch {
            // The safety net has rows of its own, so a fleet with no computers still gets them.
            // A file a read refused, or a folder that cannot be used, is no empty fleet: the net
            // is not judged on it.
            let unread = unreadable || newestSnapshotUnreadable(names: names)
            let net = enrollmentSafetyNet(
                computers: unread ? nil : computers, day: newestSnapshotDay(names: names))
            if unreadable { warnManagementUnreadable(names, writtenFromSafetyNet: net != nil) }
            guard let net else { throw error }
            let ws = workbook.addSheet("Management Health")
            let row = writeManagementHeader(ws, warningDays: warningDays, now: now)
            writeSafetyNet(ws, net, row: row)
            return
        }
        guard let health else { return }

        let ws = workbook.addSheet("Management Health")
        var row = writeManagementHeader(
            ws, warningDays: warningDays, now: now, counted: Self.agesCounted(macJudging))
        row = writeManagementSummary(ws, health, row: row)
        row = writeManagementToggles(ws, health, row: row + 1)
        row = writeManagementValues(ws, health, row: row + 1)
        row = writeEnrollmentTokens(ws, dataDir: dataDir, warningDays: warningDays, now: now,
                                    row: row + 1)
        row = writeManagementDetail(ws, ManagementReport.detailRows(health, now: now),
                                    judgedGapsOrWarnings: health.judgedGapsOrWarnings,
                                    row: row + 1)
        if let net = enrollmentSafetyNet(
            computers: computers, day: newestSnapshotDay(names: names)) {
            writeSafetyNet(ws, net, row: row + 1)
        }
    }

    /// The newest `device-compliance` rows, which complete the Macs' dates and flags as on the
    /// card. None when the report was not collected; none, with a line in the run's log, when it
    /// is there and does not read as a list.
    func managementCompliance() -> [[String: Any]] {
        do {
            if let rows = ReportEngine.snapshotRows(
                object: try loadLatestJSON(names: Self.complianceKinds),
                kinds: Self.complianceKinds) { return rows }
        } catch CoreDashboardError.noCachedData {
            // Not collected is quiet; a newest file a read refused (too large, a link, a read
            // error) is not "no cached data", as the HTML report and the summary say it.
            guard newestSnapshotUnreadable(names: Self.complianceKinds) else { return [] }
        } catch {}
        ManagementReport.noteComplianceUnreadable(onLine: onLine)
        return []
    }

    /// The newest computers list; throws what skips the sheet.
    private func loadManagementComputers(
        _ names: [String], unreadable: inout Bool
    ) throws -> [[String: Any]] {
        let loaded: Any
        do {
            loaded = try loadLatestJSON(names: names)
        } catch let error as CoreDashboardError {
            throw error
        } catch {
            unreadable = true
            throw CoreDashboardError.noCachedData(names: names)
        }
        // A snapshot that is not a list of computers is unreadable, not an empty fleet.
        guard let rows = loaded as? [[String: Any]] else {
            unreadable = true
            throw CoreDashboardError.noCachedData(names: names)
        }
        guard !rows.isEmpty else { throw CoreDashboardError.noCachedData(names: names) }
        return rows
    }

    /// The safety net over the same computers rows the tab read (nil: they could not be read);
    /// nil when the ADE list was never attempted.
    private func enrollmentSafetyNet(
        computers: [[String: Any]]?, day: Date?
    ) -> EnrollmentSafetyNet? {
        EnrollmentSafetyNet.load(
            dataDir: dataDir,
            inventory: computers.map { rows in .init(
                records: rows.map {
                    DeviceInventoryService.recordFromComputer($0, source: "computers", now: now)
                },
                day: day) },
            maxCacheAgeHours: ReportConfig.cacheAgeHours(config), now: now)
    }

    /// `counted` names the day the profile expiry split counts check-ins to; the safety net
    /// written alone counts nothing to it.
    private func writeManagementHeader(
        _ ws: Worksheet, warningDays: Int, now: Date, counted: String? = nil
    ) -> Int {
        let row = ws.writeSheetHeader(
            title: t("Management Health"),
            subtitle: Self.subtitleText(
                "Profile warning window: \(warningDays) days", counted,
                "Generated: \(ISO8601Time.string(now))"),
            ncols: 5)
        ws.setColumnWidth(0, 0, 46)
        ws.setColumnWidth(1, 1, 22)
        ws.setColumnWidth(2, 2, 30)
        ws.setColumnWidth(3, 3, 26)
        ws.setColumnWidth(4, 4, 12)
        return row
    }

    /// The enrollment safety net: finding A's Macs, then the facts as counts.
    private func writeSafetyNet(_ ws: Worksheet, _ net: EnrollmentSafetyNet, row start: Int) {
        var row = start
        ws.write("Enrollment safety net", row: row, col: 0, format: .header)
        row += 1
        if let note = net.sectionNote {
            ws.write(note, row: row, col: 0, format: .cell)
            return
        }
        // Finding B rows carry the push date; finding A rows have none.
        var findings: [(EnrollmentSafetyNet.Device, String, Date?)] =
            net.setupStartedDevices.map { ($0, EnrollmentSafetyNet.setupStartedTitle, $0.pushTime) }
        if case .notJudged(let reason) = net.noPrestage {
            ws.write("Enrolled, in no prestage: " + reason, row: row, col: 0, format: .cell)
            row += 1
        } else {
            findings = net.noPrestageDevices.map { ($0, EnrollmentSafetyNet.noPrestageTitle, nil) }
                + findings
        }
        if findings.isEmpty {
            // An all-clear needs both findings judged.
            let noneFound = "Macs that started setup in the last 30 days and have no Jamf Pro "
                + "record: none found"
            let text = net.noPrestage == .judged
                ? "No Mac shows an enrollment safety net finding." : noneFound
            ws.write(text, row: row, col: 0, format: .cell)
            row += 1
        } else {
            row = writeSafetyNetFindings(ws, findings, row: row)
        }
        let facts: [(String, Int?)] = [
            ("Assigned, never enrolled (Macs)", net.neverEnrolled),
            ("Enrolled, not on this server's ADE list (Macs)", net.notOnADEList),
            ("Not Macs, not judged (devices)", net.notMacs),
        ]
        for (label, count) in facts {
            guard let count else { continue }
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    /// One row per finding Mac: serial, model, profile status as Jamf names it, the finding,
    /// and for finding B the push date.
    private func writeSafetyNetFindings(
        _ ws: Worksheet, _ findings: [(EnrollmentSafetyNet.Device, String, Date?)], row start: Int
    ) -> Int {
        var row = start
        let headers = ["Serial", "Model", "Profile status", "Finding", "Push date"]
        for (col, header) in headers.enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for (device, finding, push) in findings {
            ws.write(device.serial, row: row, col: 0, format: .red)
            ws.write(device.model, row: row, col: 1, format: .red)
            ws.write(device.profileStatus, row: row, col: 2, format: .red)
            ws.write(finding, row: row, col: 3, format: .red)
            if let push { ws.write(ServerHealth.day(push), row: row, col: 4, format: .red) }
            row += 1
        }
        return row
    }

    /// Logs one `[warn]` naming the kind and what the sheet is now: written from the enrollment
    /// safety net alone (no Mac figures), or skipped.
    private func warnManagementUnreadable(_ names: [String], writtenFromSafetyNet: Bool) {
        let outcome = writtenFromSafetyNet
            ? "the sheet holds the enrollment safety net only, with no Mac figures."
            : "the sheet was skipped."
        let line = "[warn] Management Health: the \(names[0]) snapshot could not be read; "
            + outcome
        if let onLine {
            onLine(.init(timestamp: Date(), level: .warn, text: line))
        } else {
            print("  " + line)
        }
    }

    private func writeManagementSummary(
        _ ws: Worksheet, _ health: ManagementHealth, row start: Int
    ) -> Int {
        var row = start
        for (col, header) in ["Finding", "Macs", "Evaluated", "Kind"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for finding in ManagementHealth.Finding.allCases {
            guard let figure = health.figures[finding] else { continue }
            var title = finding.title
            if finding == .binaryBehind, let baseline = health.binaryBaseline {
                title = baseline.title
            }
            let fmt: CellFormat = figure.count == 0 ? .cell
                : finding.kind == .gap ? .red : finding.kind == .warning ? .yellow : .cell
            ws.write(title, row: row, col: 0, format: fmt)
            ws.write(figure.count, row: row, col: 1, format: fmt)
            ws.write(figure.evaluated, row: row, col: 2, format: fmt)
            ws.write(ManagementReport.kindText(finding.kind), row: row, col: 3, format: fmt)
            row += 1
        }
        return row
    }

    /// On, off and not-reported counts of the neutral settings; never graded.
    private func writeManagementToggles(
        _ ws: Worksheet, _ health: ManagementHealth, row start: Int
    ) -> Int {
        var row = start
        for (col, header) in ["Setting", "On", "Off", "Not reported"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for toggle in ManagementHealth.Toggle.allCases {
            guard let counts = health.toggles[toggle] else { continue }
            ws.write(ManagementReport.title(toggle), row: row, col: 0, format: .cell)
            ws.write(counts.on.count, row: row, col: 1, format: .cell)
            ws.write(counts.off.count, row: row, col: 2, format: .cell)
            ws.write(health.managedCount - counts.evaluated, row: row, col: 3, format: .cell)
            row += 1
        }
        return row
    }

    /// Macs per value, as Jamf gives the value.
    private func writeManagementValues(
        _ ws: Worksheet, _ health: ManagementHealth, row start: Int
    ) -> Int {
        var row = start
        let breakdowns: [ManagementHealth.Breakdown] = [
            .attestationProblem, .batteryHealth, .externalBootLevel, .appleEnrollmentType,
        ]
        for (col, header) in ["Field", "Value", "Macs"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for breakdown in breakdowns {
            let capped = health.cappedValues(breakdown)
            for entry in capped.shown {
                ws.write(ManagementReport.title(breakdown), row: row, col: 0, format: .cell)
                ws.write(entry.value, row: row, col: 1, format: .cell)
                ws.write(entry.count, row: row, col: 2, format: .cell)
                row += 1
            }
            if capped.distinct > capped.shown.count {
                ws.write(ManagementReport.title(breakdown), row: row, col: 0, format: .cell)
                ws.write("… and \(capped.distinct - capped.shown.count) more values",
                         row: row, col: 1, format: .cell)
                row += 1
            }
        }
        return row
    }

    private func writeEnrollmentTokens(
        _ ws: Worksheet, dataDir: URL, warningDays: Int, now: Date, row start: Int
    ) -> Int {
        var row = start
        ws.write("Automated Device Enrollment", row: row, col: 0, format: .header)
        row += 1
        let snapshot = EnrollmentTokenSnapshot.load(
            dataDir: dataDir, warningDays: warningDays, now: now)
        if snapshot.readFailed {
            ws.write("The enrollment instances snapshot could not be read.",
                     row: row, col: 0, format: .yellow)
            return row + 1
        }
        guard snapshot.isDetected else {
            ws.write("Enrollment instances not collected.", row: row, col: 0, format: .cell)
            return row + 1
        }
        guard !snapshot.tokens.isEmpty else {
            ws.write("No Automated Device Enrollment instances.", row: row, col: 0, format: .cell)
            return row + 1
        }
        for (col, header) in ["Name", "Token expires", "Days left", "State"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for token in snapshot.tokens {
            let fmt: CellFormat = token.state == .expired ? .red
                : token.state == .expiring ? .yellow : .cell
            ws.write(token.name ?? "", row: row, col: 0, format: fmt)
            ws.write(Self.dayText(ManagementReport.expiryDay(token, now: now)),
                     row: row, col: 1, format: fmt)
            if let left = token.daysLeft {
                ws.write(left, row: row, col: 2, format: fmt)
            } else {
                ws.write("", row: row, col: 2, format: fmt)
            }
            ws.write(ManagementReport.stateText(token.state), row: row, col: 3, format: fmt)
            row += 1
        }
        return row
    }

    @discardableResult
    private func writeManagementDetail(
        _ ws: Worksheet, _ rows: [ManagementReport.DetailRow], judgedGapsOrWarnings: Bool,
        row start: Int
    ) -> Int {
        var row = start
        guard !rows.isEmpty || judgedGapsOrWarnings else { return row }
        ws.write("Macs with a gap or warning", row: row, col: 0, format: .header)
        row += 1
        guard !rows.isEmpty else {
            ws.write("No Mac has a management gap or warning.", row: row, col: 0, format: .cell)
            return row + 1
        }
        for (col, header) in ["Computer", "Serial", "Finding", "Value", "Days"].enumerated() {
            ws.write(header, row: row, col: col, format: .header)
        }
        row += 1
        for entry in rows {
            let fmt: CellFormat = entry.finding.kind == .gap ? .red : .yellow
            ws.write(entry.record.name, row: row, col: 0, format: fmt)
            ws.write(entry.record.serial, row: row, col: 1, format: fmt)
            ws.write(entry.finding.title, row: row, col: 2, format: fmt)
            ws.write(entry.value, row: row, col: 3, format: fmt)
            if let days = entry.days {
                ws.write(days, row: row, col: 4, format: fmt)
            } else {
                ws.write("", row: row, col: 4, format: fmt)
            }
            row += 1
        }
        return row
    }
}
