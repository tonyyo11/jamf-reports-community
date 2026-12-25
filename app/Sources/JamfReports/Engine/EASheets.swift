import Foundation

/// One Mac's value of a custom EA, from `ea-results`.
struct EAEntry: Sendable {
    let device: String
    let serial: String
    let value: String
}

/// The typed tab (boolean, percentage, version, text, date) of one `custom_eas` entry. Fed
/// `EAEntry`s from `ea-results`.
struct EASheetWriter: Sendable {
    let config: ReportConfig
    let workbook: Workbook
    let orgName: String
    let deviceHeader: String
    let serialHeader: String
    /// The run's one time, so Days Until agrees with the other tabs.
    let now: Date
    /// The unmanaged switch is on: `ea-results` rows carry a device name only, so a tab counts every
    /// device whatever the switch says (design Decision 4), and its sheet says so.
    let excludesUnmanaged: Bool

    func write(_ ea: CustomEAConfig, entries: [EAEntry]) {
        switch ea.type {
        case .boolean:    writeBoolean(ea, entries)
        case .percentage: writePercentage(ea, entries)
        case .version:    writeVersion(ea, entries)
        case .text:       writeText(ea, entries)
        case .date:       writeDate(ea, entries)
        }
    }

    func title(_ base: String) -> String {
        orgName.isEmpty ? base : "\(orgName) \u{2014} \(base)"
    }

    private func subtitle(_ ea: CustomEAConfig) -> String {
        BoundedFile.withPartialNote(ea.column, kind: "ea-results")
    }

    private func wholeFleetNote(_ ea: CustomEAConfig) -> String? {
        excludesUnmanaged ? FleetScopeNote.wholeFleet([ea.name]).englishText : nil
    }

    private func writeBoolean(_ ea: CustomEAConfig, _ entries: [EAEntry]) {
        let ws = workbook.addSheet(ea.name)
        var row = ws.writeSheetHeader(
            title: title(ea.name), subtitle: subtitle(ea), ncols: 4, scope: wholeFleetNote(ea))
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 12)

        let wanted = (ea.trueValue ?? "true").comparisonForm
        var trueCount = 0, falseCount = 0, unknownCount = 0
        for entry in entries {
            let val = entry.value.comparisonForm
            if val.isEmpty { unknownCount += 1 }
            else if val == wanted { trueCount += 1 }
            else { falseCount += 1 }
        }
        // A blank is no value: the share is of the Macs that reported one.
        let reported = trueCount + falseCount

        ws.write("Status", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        ws.write("Percent", row: row, col: 2, format: .header)
        row += 1
        ws.write("\(ea.trueValue ?? "True") (pass)", row: row, col: 0, format: .cell)
        ws.write(trueCount, row: row, col: 1, format: .green)
        if reported > 0 {
            let pct = Double(trueCount) / Double(reported)
            let pctFormat: CellFormat = pct >= 0.95 ? .pctGreen : pct >= 0.80 ? .pctYellow : .pctRed
            ws.write(pct, row: row, col: 2, format: pctFormat)
        }
        row += 1
        ws.write("Other", row: row, col: 0, format: .cell)
        ws.write(falseCount, row: row, col: 1, format: falseCount > 0 ? .red : .cell)
        if reported > 0 {
            ws.write(Double(falseCount) / Double(reported), row: row, col: 2, format: .pct)
        }
        row += 1
        writeBlankRow(unknownCount, on: ws, row: row)
    }

    static let unknownLabel = "Unknown/Blank"

    /// Blank values, counted apart: a blank is no value, so it gets no status.
    private func distribution(_ entries: [EAEntry]) -> (values: [String: Int], blank: Int) {
        var values: [String: Int] = [:]
        var blank = 0
        for entry in entries {
            let val = entry.value.trimmingCharacters(in: .whitespaces)
            if val.isEmpty { blank += 1 } else { values[val, default: 0] += 1 }
        }
        return (values, blank)
    }

    /// The last row: how many Macs reported a blank value, when any did.
    private func writeBlankRow(_ blank: Int, on ws: Worksheet, row: Int) {
        guard blank > 0 else { return }
        ws.write(Self.unknownLabel, row: row, col: 0, format: .cell)
        ws.write(blank, row: row, col: 1, format: .cell)
    }

    private func writePercentage(_ ea: CustomEAConfig, _ entries: [EAEntry]) {
        let ws = workbook.addSheet(ea.name)
        var row = ws.writeSheetHeader(
            title: title(ea.name), subtitle: subtitle(ea), ncols: 4, scope: wholeFleetNote(ea))
        ws.setColumnWidth(0, 0, 20)
        ws.setColumnWidth(1, 1, 12)

        let warn = ea.warningThreshold ?? config.thresholds?.resolvedWarningDisk ?? 80
        let crit = ea.criticalThreshold ?? config.thresholds?.resolvedCriticalDisk ?? 90

        let (distribution, blank) = distribution(entries)

        ws.write("Value", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        ws.write("Status", row: row, col: 2, format: .header)
        row += 1

        // A value that is not a number ("N/A") is listed with no status, after the numbers.
        func number(_ val: String) -> Double? {
            Double(val.hasSuffix("%") ? String(val.dropLast()) : val).flatMap {
                $0.isFinite ? $0 : nil
            }
        }
        let byNumber = distribution.sorted {
            switch (number($0.key), number($1.key)) {
            case let (lhs?, rhs?): return lhs < rhs
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return $0.key < $1.key
            }
        }
        for (val, count) in byNumber {
            guard let num = number(val) else {
                ws.write(val, row: row, col: 0, format: .cell)
                ws.write(count, row: row, col: 1, format: .cell)
                row += 1
                continue
            }
            let fmt: CellFormat = num >= Double(crit) ? .red : num >= Double(warn) ? .yellow : .cell
            let status = num >= Double(crit) ? "Critical" : num >= Double(warn) ? "Warning" : "OK"
            ws.write(val, row: row, col: 0, format: fmt)
            ws.write(count, row: row, col: 1, format: fmt)
            ws.write(status, row: row, col: 2, format: fmt)
            row += 1
        }
        writeBlankRow(blank, on: ws, row: row)
    }

    private func writeVersion(_ ea: CustomEAConfig, _ entries: [EAEntry]) {
        let ws = workbook.addSheet(ea.name)
        var row = ws.writeSheetHeader(
            title: title(ea.name), subtitle: subtitle(ea), ncols: 4, scope: wholeFleetNote(ea))
        ws.setColumnWidth(0, 0, 24)
        ws.setColumnWidth(1, 1, 12)
        ws.setColumnWidth(2, 2, 12)

        // An entry that is only spaces is none: every version starts with an empty text.
        let current = (ea.currentVersions ?? []).map(\.comparisonForm).filter { !$0.isEmpty }
        let (distribution, blank) = distribution(entries)

        ws.write("Version", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        ws.write("Status", row: row, col: 2, format: .header)
        row += 1

        for (ver, count) in distribution.sorted(by: { lhs, rhs in
            JamfCLIInstaller.compareVersions(lhs.key, rhs.key) == .orderedDescending
        }) {
            let isCurrent = current.contains { ver.comparisonForm.hasPrefix($0) }
            let fmt: CellFormat = isCurrent ? .green : current.isEmpty ? .cell : .yellow
            let status = current.isEmpty ? "" : (isCurrent ? "Current" : "Outdated")
            ws.write(ver, row: row, col: 0, format: fmt)
            ws.write(count, row: row, col: 1, format: fmt)
            ws.write(status, row: row, col: 2, format: fmt)
            row += 1
        }
        writeBlankRow(blank, on: ws, row: row)
    }

    private func writeText(_ ea: CustomEAConfig, _ entries: [EAEntry]) {
        let ws = workbook.addSheet(ea.name)
        var row = ws.writeSheetHeader(
            title: title(ea.name), subtitle: subtitle(ea), ncols: 3, scope: wholeFleetNote(ea))
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 12)

        var frequency: [String: Int] = [:]
        for entry in entries {
            let val = entry.value.trimmingCharacters(in: .whitespaces)
            frequency[val.isEmpty ? "(blank)" : val, default: 0] += 1
        }

        ws.write("Value", row: row, col: 0, format: .header)
        ws.write("Count", row: row, col: 1, format: .header)
        row += 1

        // Ties by value text: a dictionary has no order, so tied rows moved run to run.
        let ordered = frequency.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
        }
        for (val, count) in ordered {
            ws.write(val, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .cell)
            row += 1
        }
    }

    private func writeDate(_ ea: CustomEAConfig, _ entries: [EAEntry]) {
        let ws = workbook.addSheet(ea.name)
        var row = ws.writeSheetHeader(
            title: title(ea.name), subtitle: subtitle(ea), ncols: 5, scope: wholeFleetNote(ea))
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 16)
        ws.setColumnWidth(2, 2, 20)
        ws.setColumnWidth(3, 3, 14)

        let warnDays = ea.warningDays ?? config.thresholds?.resolvedCertWarningDays ?? 90

        ws.write(deviceHeader, row: row, col: 0, format: .header)
        ws.write(serialHeader, row: row, col: 1, format: .header)
        ws.write("Date Value", row: row, col: 2, format: .header)
        ws.write("Days Until", row: row, col: 3, format: .header)
        ws.write("Status", row: row, col: 4, format: .header)
        row += 1

        let dateParser = DateParser()
        for entry in entries {
            let rawDate = entry.value.trimmingCharacters(in: .whitespaces)
            guard !rawDate.isEmpty else { continue }
            let parsedDate = dateParser.parse(rawDate)
            // Floor, not truncation: a date that passed an hour ago is -1 days, not 0.
            let daysUntil = parsedDate.map {
                Int(($0.timeIntervalSince(now) / 86400).rounded(.down))
            }

            let fmt: CellFormat
            let status: String
            if let days = daysUntil {
                if days < 0 { fmt = .red; status = "Expired" }
                else if days <= warnDays { fmt = .yellow; status = "Expiring (\(days)d)" }
                else { fmt = .cell; status = "OK" }
            } else {
                // A short year is left blank, so a Status filter counts it as nothing.
                fmt = .cell
                status = DeviceInventoryService.hasShortYear(rawDate) ? "" : "Unknown"
            }
            ws.write(entry.device, row: row, col: 0, format: fmt)
            ws.write(entry.serial, row: row, col: 1, format: fmt)
            ws.write(rawDate, row: row, col: 2, format: fmt)
            ws.write(daysUntil.map { "\($0)" } ?? "", row: row, col: 3, format: fmt)
            ws.write(status, row: row, col: 4, format: fmt)
            row += 1
        }
    }
}

/// The custom EA tabs and the EA Warnings tab, read from the `ea-results` and
/// `computer-extension-attributes` snapshots, so a jamf-cli workbook needs no CSV for them.
struct EASheets: Sendable {
    let config: ReportConfig
    let workbook: Workbook
    let now: Date
    private let tabs: [(ea: CustomEAConfig, entries: [EAEntry])]
    private let warnings: [(ea: CustomEAConfig, reason: String)]

    /// Nil when this source has nothing to say: no custom EAs, or no collected data. A
    /// snapshot that exists but cannot be read is not "no data": it is logged and every EA
    /// without rows gets an EA Warnings row saying so.
    static func load(
        config: ReportConfig, workbook: Workbook, dataDir: URL,
        now: Date = Date(), onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> EASheets? {
        guard let eas = config.customEas, !eas.isEmpty else {
            AttentionLog.clear(.eaSnapshotUnreadable)
            return nil
        }
        var resultsProblem: String?
        var rows: [EAResultRow] = []
        switch read("ea-results", in: dataDir) {
        case .missing: AttentionLog.noteNone(["ea-results"], in: dataDir)
        case .unreadable(let why): resultsProblem = why
        case .data(let data):
            let decoded = EAResultRow.decodeNewest(data)
            rows = decoded.rows ?? []
            if decoded.rows == nil { resultsProblem = decoded.reason }
        }
        var definitionsProblem: String?
        var names: Set<String>?
        switch read("computer-extension-attributes", in: dataDir) {
        case .missing: AttentionLog.noteNone(["computer-extension-attributes"], in: dataDir)
        case .unreadable(let why): definitionsProblem = why
        case .data(let data):
            do {
                let defined = try JSONDecoder().decode(
                    [ExtensionAttribute].self, from: data.nullAsEmptyList)
                names = defined.isEmpty ? nil : Set(defined.map { key($0.name) })
                AttentionLog.noteReadable(["computer-extension-attributes"])
            } catch {
                BoundedFile.noteOtherRefusal(
                    kind: "computer-extension-attributes", reason: BoundedFile.notAListReason)
                definitionsProblem = reason(error)
            }
        }
        for (kind, problem) in [("ea-results", resultsProblem),
                                ("computer-extension-attributes", definitionsProblem)] {
            guard let problem else { continue }
            let msg = "[warn] \(kind): snapshot unreadable — \(problem)"
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
        }
        let unreadable = [("ea-results", resultsProblem),
                          ("computer-extension-attributes", definitionsProblem)]
            .filter { $0.1 != nil }.map(\.0)
        if unreadable.isEmpty {
            AttentionLog.clear(.eaSnapshotUnreadable)
        } else {
            AttentionLog.raise(.eaSnapshotUnreadable,
                               "\(unreadable.joined(separator: " and ")) snapshot unreadable")
        }
        guard !rows.isEmpty || names != nil || resultsProblem != nil || definitionsProblem != nil
        else { return nil }
        // Only the date tab has a Serial column, and the rows carry no serial of their own.
        let serials = eas.contains { $0.type == .date }
            ? snapshot("computers", in: dataDir).map(serialsByName) ?? [:] : [:]

        var tabs: [(ea: CustomEAConfig, entries: [EAEntry])] = []
        var warnings: [(ea: CustomEAConfig, reason: String)] = []
        for ea in eas {
            let column = key(ea.column)
            let entries = rows.filter { key($0.eaName) == column && !column.isEmpty }.map { row in
                let device = (row.device ?? row.computerName ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let serial = row.serial.flatMap { key($0).isEmpty ? nil : $0 }
                    ?? serials[key(device)] ?? ""
                return EAEntry(device: device, serial: serial, value: row.value?.stringValue ?? "")
            }
            if !entries.isEmpty { tabs.append((ea, entries)); continue }
            let why = column.isEmpty ? "No column configured"
                : resultsProblem.map { "snapshot unreadable: ea-results — \($0)" }
                ?? definitionsProblem.map {
                    "snapshot unreadable: computer-extension-attributes — \($0)" }
                ?? (names == nil ? "No values collected"
                : names?.contains(column) == true ? "Defined in Jamf Pro, no values collected"
                : "Not defined in Jamf Pro")
            warnings.append((ea, BoundedFile.withPartialNote(why, kind: "ea-results")))
        }
        for (ea, entries) in tabs where ea.type == .date {
            // The name never sits before a colon: a log line holding "error:" reads as a failed run.
            let name = ConfigSchema.displayText(ea.name)
            var messages: [String] = []
            let short = entries.filter { DeviceInventoryService.hasShortYear($0.value) }.count
            if short > 0 {
                messages.append(short == 1
                    ? "[warn] 1 date in '\(name)' has a two-digit year and was not read"
                    : "[warn] \(short) dates in '\(name)' have a two-digit year and were not read")
            }
            let dayFirst = dayFirstSlashCount(entries)
            if dayFirst > 0 {
                messages.append("[warn] date field '\(name)' has \(dayFirst) "
                    + "value(s) that look day-first (a first number over 12), but slash dates are "
                    + "read month-first, so dates in this field that did read may be a different "
                    + "day than the Mac means")
            }
            for msg in messages {
                AppLogger.report.warning("\(msg, privacy: .private)")
                onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            }
        }
        return EASheets(config: config, workbook: workbook, now: now,
                        tabs: tabs, warnings: warnings)
    }

    /// Values that are slash dates a month-first reader drops: a first number over 12 cannot be
    /// a month. A short year has its own warning. Counts only; the values are read as before.
    static func dayFirstSlashCount(_ entries: [EAEntry]) -> Int {
        let parser = DateParser()
        return entries.reduce(0) { total, entry in
            let text = entry.value.trimmingCharacters(in: .whitespaces)
            guard let match = text.firstMatch(of: #/^(\d{1,2})/\d{1,2}/\d{4}([ T].*)?$/#),
                  let first = Int(match.1), first > 12, parser.parse(text) == nil
            else { return total }
            return total + 1
        }
    }

    /// Tab names and writers: one per EA, then EA Warnings.
    var sheetPlan: [(name: String, write: () -> Void)] {
        var plan = tabs.map { tab in
            (name: tab.ea.name, write: { writer.write(tab.ea, entries: tab.entries) })
        }
        if !warnings.isEmpty { plan.append((name: "EA Warnings", write: writeWarnings)) }
        return plan
    }

    @discardableResult
    func writeAll(sheets: SheetsConfig) -> [String] {
        let kept = sheets.applyTo(sheetPlan)
        kept.forEach { $0.write() }
        return kept.map(\.name)
    }

    private var writer: EASheetWriter {
        EASheetWriter(config: config, workbook: workbook,
                      orgName: config.branding?.resolvedOrgName ?? "",
                      deviceHeader: "Computer Name", serialHeader: "Serial Number", now: now,
                      excludesUnmanaged: FleetScope(config: config).excludesUnmanaged)
    }

    private func writeWarnings() {
        let ws = workbook.addSheet("EA Warnings")
        var row = ws.writeSheetHeader(
            title: writer.title("Custom EA Warnings"),
            subtitle: "These Custom EAs have no tab: nothing was collected for them",
            ncols: 3)
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 40)
        ws.setColumnWidth(2, 2, 40)
        ws.write("EA Name", row: row, col: 0, format: .header)
        ws.write("Expected EA", row: row, col: 1, format: .header)
        ws.write("Reason", row: row, col: 2, format: .header)
        row += 1
        for (ea, reason) in warnings {
            ws.write(ea.name, row: row, col: 0, format: .yellow)
            ws.write(ea.column, row: row, col: 1, format: .yellow)
            ws.write(reason, row: row, col: 2, format: .yellow)
            row += 1
        }
    }

    static func key(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func snapshot(_ kind: String, in dataDir: URL) -> Data? {
        try? ReportEngine.loadLatestSnapshotData(kind: kind, dataDir: dataDir)
    }

    private enum SnapshotRead {
        case missing
        case unreadable(String)
        case data(Data)
    }

    /// `missing` is a kind never collected; a file that exists but cannot be read is not, and
    /// neither is a kind folder that is a link, a plain file or cannot be listed.
    private static func read(_ kind: String, in dataDir: URL) -> SnapshotRead {
        do {
            return .data(try ReportEngine.loadLatestSnapshotData(kind: kind, dataDir: dataDir))
        } catch ReportEngineError.snapshotParseError {
            return CoreDashboard.hasUnusableSnapshotFolder(
                names: CoreDashboard.spellings(of: kind), dataDir: dataDir)
                ? .unreadable("its folder is a link, a plain file or cannot be listed")
                : .missing
        } catch {
            return .unreadable(reason(error))
        }
    }

    /// The decoder's own wording names the shape that was wrong, never a value from the file.
    private static func reason(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.englishDescription }
        switch decoding {
        case .typeMismatch(_, let context), .valueNotFound(_, let context),
             .keyNotFound(_, let context), .dataCorrupted(let context):
            return context.debugDescription
        @unknown default:
            return "not the expected shape"
        }
    }

    /// Serial by computer name, only for a name one Mac has: two Macs can share a name, and a
    /// guess would put one Mac's serial on the other's row.
    static func serialsByName(_ data: Data) -> [String: String] {
        let object = try? JSONSerialization.jsonObject(with: data)
        let items = (object as? [[String: Any]])
            ?? (object as? [String: Any])
                .flatMap { ReportEngine.wholeResults($0) as? [[String: Any]] } ?? []
        var counts: [String: Int] = [:]
        var serials: [String: String] = [:]
        for item in items {
            let general = item["general"] as? [String: Any]
            let name = key((general?["name"] as? String) ?? (item["name"] as? String))
            guard !name.isEmpty else { continue }
            counts[name, default: 0] += 1
            if let serial = ComputerDates(item: item).serial { serials[name] = serial }
        }
        return serials.filter { counts[$0.key] == 1 }
    }
}
