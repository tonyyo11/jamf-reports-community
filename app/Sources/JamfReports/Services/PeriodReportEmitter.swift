import Foundation

/// Renders a `PeriodReportModel` as an .xlsx. Thin by design: all aggregation
/// happened in the model, mirroring `FleetWorkbookEmitter`. Every cell goes
/// through `Worksheet.write` → `CellValue.safe`, so server-supplied EA values
/// and names cannot become formulas.
enum PeriodReportEmitter {

    static func emit(
        model: PeriodReportModel, to url: URL, percent: PercentFormat = .standard,
        siteScope: SiteScope = .unknown
    ) throws {
        try workbook(for: model, percent: percent, siteScope: siteScope).write(to: url)
    }

    /// `ExportNaming` kind carrying the period, so two quarters' reports are
    /// distinguishable by name rather than only by generation timestamp.
    static func reportKind(for model: PeriodReportModel) -> String {
        "period-report-\(stamp(model.period.start.resolved))-\(stamp(model.period.end.resolved))"
    }

    static func workbook(
        for model: PeriodReportModel, percent: PercentFormat = .standard,
        siteScope: SiteScope = .unknown
    ) -> Workbook {
        let wb = Workbook(percentFormat: percent)
        buildSummary(wb.addSheet("Summary"), model, percent)
        buildDaily(wb.addSheet("Daily detail"), model)
        let distributions = model.rows.filter { $0.unit == .distribution }
        if !distributions.isEmpty {
            buildDistributions(wb.addSheet("Value distributions"), distributions)
        }
        buildAbout(wb.addSheet("About"), model, siteScope: siteScope)
        return wb
    }

    /// The paste-ready block. Deliberately free of caveats and commentary so a
    /// rectangular selection copies straight into another document.
    private static func buildSummary(
        _ ws: Worksheet, _ m: PeriodReportModel, _ percent: PercentFormat
    ) {
        ws.write("Fleet metrics", row: 0, col: 0, format: .title)
        ws.write("\(dateLabel(m.period.start.resolved)) – \(dateLabel(m.period.end.resolved))"
                 + " · \(m.profile)", row: 1, col: 0, format: .subtitle)
        let headers = ["Metric", "Start", "End", "Change", "Start as of", "End as of"]
        for (c, h) in headers.enumerated() {
            ws.write(h, row: 3, col: c, format: .header)
        }
        for (i, row) in m.rows.enumerated() {
            let r = 4 + i
            ws.write(row.label, row: r, col: 0, format: .cell)
            ws.write(
                PeriodReportModel.formatValue(row.startValue, unit: row.unit, percent: percent),
                row: r, col: 1, format: .cell)
            ws.write(
                PeriodReportModel.formatValue(row.endValue, unit: row.unit, percent: percent),
                row: r, col: 2, format: .cell)
            ws.write(PeriodReportModel.formatChange(shownChange(row, percent), unit: row.unit,
                                                    percent: percent),
                     row: r, col: 3, format: .cell)
            ws.write(dateLabel(row.startDate), row: r, col: 4, format: .cell)
            ws.write(dateLabel(row.endDate), row: r, col: 5, format: .cell)
        }
        ws.setColumnWidth(0, 0, 34)
        ws.setColumnWidth(1, 5, 14)
        ws.freezePane(row: 4, col: 1)
    }

    /// A share's change between the figures as printed, so Start, End and Change agree.
    private static func shownChange(
        _ row: PeriodReportModel.Row, _ percent: PercentFormat
    ) -> Double? {
        guard row.unit == .percent, row.change != nil,
              let start = row.startValue, let end = row.endValue else { return row.change }
        return percent.roundedChange(percent.rounded(end) - percent.rounded(start))
    }

    private static func buildDaily(_ ws: Worksheet, _ m: PeriodReportModel) {
        let charted = m.rows.filter { $0.unit != .distribution }
        ws.write("Date", row: 0, col: 0, format: .header)
        for (c, row) in charted.enumerated() {
            ws.write(row.label, row: 0, col: c + 1, format: .header)
        }
        // A figure's value on a day is not comparable with the day before it where its
        // definition changed; the cell stays a number and this column says so.
        let noteCol = charted.count + 1
        let labels = Dictionary(
            m.rows.map { ($0.metricID, $0.label) }, uniquingKeysWith: { first, _ in first })
        if m.days.contains(where: { !$0.changes.isEmpty }) {
            ws.write("Measured differently", row: 0, col: noteCol, format: .header)
            ws.setColumnWidth(noteCol, noteCol, 70)
        }
        for (i, day) in m.days.enumerated() {
            let r = i + 1
            ws.write(dateLabel(day.date), row: r, col: 0, format: .cell)
            if let note = PeriodReportModel.dayChangeNote(day, labels: labels) {
                ws.write(note, row: r, col: noteCol, format: .cell)
            }
            for (c, row) in charted.enumerated() {
                if let v = day.values[row.metricID] {
                    ws.write(v, row: r, col: c + 1, format: .cell)
                } else {
                    ws.writeBlank(row: r, col: c + 1, format: .cell)
                }
            }
        }
        ws.setColumnWidth(0, 0, 14)
        ws.freezePane(row: 1, col: 1)
    }

    /// Blank, not 0, where the count is unknown: no reading that day, or a value the cap on
    /// distinct values may have dropped from that day.
    private static func shownCount(
        _ value: String, in side: [String: Int], of row: PeriodReportModel.Row
    ) -> Int? {
        if let count = side[value] { return count }
        let capped = row.omittedValueCount > 0
            && side.count >= PeriodReportModel.maxDistinctValues
        return side.isEmpty || capped ? nil : 0
    }

    private static func buildDistributions(_ ws: Worksheet, _ rows: [PeriodReportModel.Row]) {
        var r = 0
        for row in rows {
            ws.write(row.label, row: r, col: 0, format: .title); r += 1
            for (c, h) in ["Value", "Start", "End"].enumerated() {
                ws.write(h, row: r, col: c, format: .header)
            }
            r += 1
            let values = Set(row.startDistribution.keys).union(row.endDistribution.keys).sorted()
            for value in values {
                ws.write(value, row: r, col: 0, format: .cell)
                for (i, side) in [row.startDistribution, row.endDistribution].enumerated() {
                    if let count = shownCount(value, in: side, of: row) {
                        ws.write(count, row: r, col: i + 1, format: .int)
                    } else {
                        ws.writeBlank(row: r, col: i + 1, format: .cell)
                    }
                }
                r += 1
            }
            if row.omittedValueCount > 0 {
                ws.write("\(row.omittedValueCount) less common value(s) not shown — "
                    + "this attribute has more distinct values than a status normally does.",
                    row: r, col: 0, format: .cell)
                r += 1
            }
            r += 1
        }
        ws.setColumnWidth(0, 0, 46)
        ws.setColumnWidth(1, 2, 12)
    }

    /// Caveats live here, off the Summary sheet, precisely so Summary stays
    /// paste-ready.
    private static func buildAbout(
        _ ws: Worksheet, _ m: PeriodReportModel, siteScope: SiteScope
    ) {
        var r = 0
        func line(_ k: String, _ v: String) {
            ws.write(k, row: r, col: 0, format: .header)
            ws.write(v, row: r, col: 1, format: .cell)
            r += 1
        }
        ws.write("About this report", row: r, col: 0, format: .title); r += 2
        line("Profile", m.profile)
        line("Period requested",
             "\(dateLabel(m.period.requestedStart)) – \(dateLabel(m.period.requestedEnd))")
        line("Period reported",
             "\(dateLabel(m.period.start.resolved)) – \(dateLabel(m.period.end.resolved))")
        line("Generated", dateLabel(m.generatedAt))
        line("App version", AppVersionState.currentVersion)
        line("Days with data", String(m.days.count))
        r += 1
        ws.write("Coverage", row: r, col: 0, format: .title); r += 1
        if m.period.start.isAdrift {
            ws.write("Start is \(m.period.start.driftDays) day(s) after the date requested — "
                + "no collection ran closer to it.", row: r, col: 0, format: .cell)
            r += 1
        }
        if m.period.end.isAdrift {
            ws.write("End is \(m.period.end.driftDays) day(s) from the date requested.",
                     row: r, col: 0, format: .cell)
            r += 1
        }
        let truncated = m.rows.filter { $0.omittedValueCount > 0 }
        for row in truncated {
            ws.write("\(row.label): \(row.omittedValueCount) value(s) not shown.",
                     row: r, col: 0, format: .cell)
            r += 1
        }
        if !m.period.start.isAdrift && !m.period.end.isAdrift && truncated.isEmpty {
            ws.write("Both period boundaries landed on days with collected data.",
                     row: r, col: 0, format: .cell)
            r += 1
        }
        for day in Set(m.unreadEADays).sorted() {
            ws.write("The ea-results file of \(dateLabel(day)) could not be read whole, so no "
                + "extension attribute value comes from it.", row: r, col: 0, format: .cell)
            r += 1
        }
        var notes = m.rows.filter { $0.definitionChanged && !$0.scopeChanged }
            .compactMap {
                PeriodReportModel.definitionNote(for: $0.metricID, markOnly: $0.scoreMarkOnly)
            }
        if m.rows.contains(where: { $0.scopeChanged && !$0.scopeUncounted }) {
            notes.append(PeriodReportModel.scopeDefinitionNote)
        }
        if m.rows.contains(where: \.scopeUncounted) {
            notes.append(PeriodReportModel.scopeUnknownNote)
        }
        if !notes.isEmpty {
            r += 1
            ws.write("Definitions", row: r, col: 0, format: .title); r += 1
            for note in notes {
                ws.write(note, row: r, col: 0, format: .cell); r += 1
            }
        }
        if let summary = siteScope.summary {
            r += 1
            ws.write("Scope", row: r, col: 0, format: .title); r += 1
            ws.write("The login is limited to some sites: this report covers \(summary) "
                + "in Jamf Pro.", row: r, col: 0, format: .cell)
            r += 1
        }
        ws.setColumnWidth(0, 0, 30)
        ws.setColumnWidth(1, 1, 52)
    }

    private static func dateLabel(_ d: Date) -> String { format(d, "yyyy-MM-dd") }
    private static func stamp(_ d: Date) -> String { format(d, "yyyyMMdd") }
    private static func format(_ d: Date, _ pattern: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern; f.timeZone = .current
        return f.string(from: d)
    }
}
