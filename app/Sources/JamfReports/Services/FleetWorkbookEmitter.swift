import Foundation
import CoreGraphics

/// Renders a `FleetWorkbookModel` into the consolidated fleet **workbook** — a
/// 5-sheet `.xlsx` with embedded `ChartRenderer` PNGs (v2.4.0). Mirrors
/// `FleetReportEmitter` (CSV): pure `workbook(for:)` + thin IO `emit`, same
/// `_fleet-reports/` output dir, same injectable `summariesFor` loader.
///
/// Percentages render as one-decimal text through `PercentFormat.standard` (the `CoreDashboard`
/// convention — `CellFormat.pct` would multiply a 0–100 value by 100): a group spans workspaces
/// with no one `display.percent_decimals`. Cell values route
/// through `Worksheet.write` → `CellValue.safe`, so profile/baseline names are
/// formula-injection-safe by construction. nil metrics render "—", never 0.
enum FleetWorkbookEmitter {

    /// Build the model, render the workbook, write it beside the CSV. Returns
    /// the written URL, or nil when no member profile has data.
    @discardableResult
    static func emit(
        group: ReportGroup,
        lookbackDays: Int,
        timestamp: String,
        outputDir: URL? = nil,
        summariesFor: (String) -> [DailySummary] = FleetReportEmitter.defaultSummaries
    ) throws -> URL? {
        let byProfile = group.workspaces.map { (profile: $0, summaries: summariesFor($0)) }
        let protectOnly = Set(group.workspaces.filter {
            EnvironmentProfiles.showsProtectOnlyReport(workspace: $0)
        })
        guard let model = FleetWorkbookModel.build(
            groupName: group.name, summariesByProfile: byProfile,
            lookbackDays: lookbackDays, timestamp: timestamp, protectOnly: protectOnly
        ) else { return nil }

        let dir = try outputDir ?? FleetReportEmitter.consolidatedDir()
        let url = dir.appendingPathComponent(
            "fleet-\(ExportNaming.sanitize(group.name))-\(timestamp).xlsx")
        let notes = FleetReportEmitter.memberNotes(byProfile, protectOnly: protectOnly)
        try workbook(
            for: model,
            notes: FleetReportEmitter.siteScopeNotes(profiles: group.workspaces)
                + notes.map { "Note: " + $0 }
        ).write(to: url)
        return url
    }

    /// Pure model → workbook assembly (5 sheets). Testable without IO.
    static func workbook(for model: FleetWorkbookModel, notes: [String] = []) -> Workbook {
        // Several workspaces, so no one workspace's `charts.palette`: the standard colours.
        ChartPalette.$reportColourSet.withValue(.standard) { buildWorkbook(for: model, notes: notes) }
    }

    private static func buildWorkbook(for model: FleetWorkbookModel, notes: [String]) -> Workbook {
        let wb = Workbook()
        let scopeNotes = ((model.mixedScope.map { [$0] } ?? []) + model.withheld)
            .map { "Note: " + $0 }
        fleetSummarySheet(wb.addSheet("Fleet Summary"), model, notes: notes + scopeNotes)
        perProfileSheet(wb.addSheet("Per-Profile Breakdown"), model)
        securityPostureSheet(wb.addSheet("Security Posture"), model)
        complianceSheet(wb.addSheet("Compliance"), model)
        fleetTrendSheet(wb.addSheet("Fleet Trend"), model)
        return wb
    }

    // MARK: - Fleet Summary

    private static func fleetSummarySheet(
        _ ws: Worksheet, _ model: FleetWorkbookModel, notes: [String]
    ) {
        ws.setColumnWidth(0, 0, 22)
        ws.setColumnWidth(1, 3, 14)
        ws.write(model.groupName, row: 0, col: 0, format: .title)
        ws.write("Generated \(model.generatedAt)", row: 1, col: 0, format: .subtitle)
        let head = 3
        for (c, h) in ["Metric", "Current", "Previous", "Δ"].enumerated() {
            ws.write(h, row: head, col: c, format: .header)
        }
        for (i, m) in model.universal.enumerated() {
            let r = head + 1 + i
            ws.write(m.label, row: r, col: 0, format: .cell)
            ws.write(FleetReportEmitter.format(m.value, unit: m.unit), row: r, col: 1, format: .cell)
            ws.write(FleetReportEmitter.format(m.previous, unit: m.unit), row: r, col: 2, format: .cell)
            ws.write(FleetReportEmitter.formatDelta(m.delta, unit: m.unit), row: r, col: 3, format: .cell)
        }
        // Below the metric rows, so no figure moves.
        for (i, note) in notes.enumerated() {
            ws.write(note, row: head + model.universal.count + 2 + i, col: 0, format: .yellow)
        }
        let withFV = model.perProfile.filter { $0.fileVaultPct != nil }
        guard !withFV.isEmpty else { return }
        // Fleet charts mix several workspaces' data, so they carry no "As of" line by design.
        let bar = BarChartData(
            categories: withFV.map(\.profile),
            values: withFV.map { $0.fileVaultPct ?? 0 },
            colors: withFV.map { _ in ChartPalette.cgColor(forMetric: .fileVault) })
        if let png = ChartRenderer.barChart(data: bar, yAxis: .percent,
                                            title: "FileVault % by Profile", yLabel: "Percent of Macs") {
            ws.insertImage(row: head + model.universal.count + 3 + notes.count, col: 0,
                           data: png, filename: "fleet-fv-by-profile.png",
                           description: "Bar chart of FileVault percent by profile.")
        }
    }

    // MARK: - Per-Profile Breakdown

    private static func perProfileSheet(_ ws: Worksheet, _ model: FleetWorkbookModel) {
        let headers = ["Profile", "Macs", "FileVault %", "SIP %", "Firewall %",
                       "Gatekeeper %", "Patch %", "OS Current %", "Security Score",
                       "Stale", "Baseline(s)", "Compliance %"]
        for (c, h) in headers.enumerated() { ws.write(h, row: 0, col: c, format: .header) }
        ws.freezePane(row: 1, col: 0)
        for (i, p) in model.perProfile.enumerated() {
            let r = i + 1
            ws.write(p.profile, row: r, col: 0, format: .cell)
            if let devices = p.devices {
                ws.write(devices, row: r, col: 1, format: .int)
            } else {
                ws.write("—", row: r, col: 1, format: .cell)
            }
            ws.write(pct(p.fileVaultPct), row: r, col: 2, format: .cell)
            ws.write(pct(p.sipPct), row: r, col: 3, format: .cell)
            ws.write(pct(p.firewallPct), row: r, col: 4, format: .cell)
            ws.write(pct(p.gatekeeperPct), row: r, col: 5, format: .cell)
            ws.write(pct(p.patchPct), row: r, col: 6, format: .cell)
            ws.write(pct(p.osCurrentPct), row: r, col: 7, format: .cell)
            ws.write(pct(p.securityScore), row: r, col: 8, format: .cell)
            ws.write(p.staleCount.map(String.init) ?? "—", row: r, col: 9, format: .cell)
            ws.write(p.baselineNames.isEmpty ? "—" : p.baselineNames.joined(separator: ", "),
                     row: r, col: 10, format: .cell)
            ws.write(pct(p.compliancePct), row: r, col: 11, format: .cell)
        }
    }

    // MARK: - Security Posture

    private static func securityPostureSheet(_ ws: Worksheet, _ model: FleetWorkbookModel) {
        ws.setColumnWidth(0, 0, 18)
        ws.write("Control", row: 0, col: 0, format: .header)
        ws.write("Fleet %", row: 0, col: 1, format: .header)
        let controls = model.universal.filter { $0.unit == .percent }
        for (i, m) in controls.enumerated() {
            ws.write(m.label, row: i + 1, col: 0, format: .cell)
            ws.write(FleetReportEmitter.format(m.value, unit: m.unit), row: i + 1, col: 1, format: .cell)
        }
        // The Security Score or Patch % reads "—" when the group's workspaces measured it
        // differently: say why in the free rows under the table (above the chart, which sits at
        // `controls.count + 3`), as the Fleet Summary does. No figure or chart moves.
        let absent = [FleetRollup.patchGroupNote, FleetRollup.scoreGroupNote,
                      FleetRollup.scoreGroupMarkNote]
        for (i, note) in model.withheld.filter({ absent.contains($0) }).enumerated() {
            ws.write("Note: " + note, row: controls.count + 1 + i, col: 0, format: .yellow)
        }
        let present = controls.filter { $0.value != nil }
        guard !present.isEmpty else { return }
        let bar = BarChartData(
            categories: present.map(\.label),
            values: present.map { $0.value ?? 0 },
            colors: present.map { controlColor($0.key) })
        if let png = ChartRenderer.barChart(data: bar, yAxis: .percent,
                                            title: "Fleet Security Posture", yLabel: "Percent of Macs") {
            ws.insertImage(
                row: controls.count + 3, col: 0, data: png, filename: "fleet-posture.png",
                description: "Bar chart of fleet security controls, in percent of Macs.")
        }
    }

    /// A rollup KPI's key is its `TrendSeries.Metric` raw value; any other gets the neutral grey.
    private static func controlColor(_ key: String) -> CGColor {
        TrendSeries.Metric(rawValue: key).map { ChartPalette.cgColor(forMetric: $0) }
            ?? ChartPalette.noDataColor
    }

    // MARK: - Compliance (baseline-grouped)

    private static func complianceSheet(_ ws: Worksheet, _ model: FleetWorkbookModel) {
        ws.setColumnWidth(0, 0, 20)
        guard !model.bandGroups.isEmpty else {
            ws.write("No mSCP baseline data reported by any profile in this group.",
                     row: 0, col: 0, format: .subtitle)
            return
        }
        // Names that read alike once cut get a number, as on the screens.
        let titles = ConfigSchema.distinctDisplayTexts(model.bandGroups.map(\.baseline))
        var row = 0
        for group in model.bandGroups {
            let title = titles[group.baseline] ?? group.baseline
            row = complianceGroupBlock(ws, group, title: title, startRow: row) + 2
        }
    }

    private static func complianceGroupBlock(
        _ ws: Worksheet, _ group: FleetWorkbookModel.BandGroup, title: String, startRow: Int
    ) -> Int {
        var row = startRow
        ws.write("Baseline: \(group.baseline)", row: row, col: 0, format: .title); row += 1
        ws.write("Profiles: \(group.profiles.joined(separator: ", "))",
                 row: row, col: 0, format: .subtitle); row += 1
        ws.write("Compliance %: \(pct(group.compliancePct))",
                 row: row, col: 0, format: .subtitle); row += 2
        ws.write("Band", row: row, col: 0, format: .header)
        ws.write("Devices", row: row, col: 1, format: .header); row += 1
        let b = group.bands
        let bands: [(String, Int)] = [
            ("Pass", b.pass), ("Low (1–10)", b.low), ("Med-Low (11–30)", b.medLow),
            ("Medium (31–50)", b.medium), ("High (>50)", b.high), ("No Data", b.noData)]
        for (label, count) in bands {
            ws.write(label, row: row, col: 0, format: .cell)
            ws.write(count, row: row, col: 1, format: .int); row += 1
        }
        let slices = bands.enumerated().compactMap { idx, br -> ChartRenderer.DonutSlice? in
            br.1 > 0 ? ChartRenderer.DonutSlice(
                label: br.0, count: br.1, pct: Double(br.1) / Double(max(b.total, 1)) * 100,
                color: ChartPalette.complianceBandColorsWithNoData[idx]) : nil
        }
        if let png = ChartRenderer.donutChart(
            slices: slices, title: title,
            footer: ExportText.fleetBandsFooter(total: b.total)) {
            ws.insertImage(row: startRow, col: 3, data: png,
                           filename: "fleet-bands-\(ExportNaming.sanitize(group.baseline)).png",
                           description: "Donut chart of \(group.baseline) compliance bands.")
        }
        if group.series.count >= 2, let png = bandStackplot(group, title: title) {
            ws.insertImage(row: row + 1, col: 0, data: png,
                           filename: "fleet-bandtrend-\(ExportNaming.sanitize(group.baseline)).png",
                           description: "Area chart of \(group.baseline) bands over time.")
            // reserve ~26 rows for the embedded stackplot before the next baseline block
            row += 26
        }
        return row
    }

    private static func bandStackplot(
        _ group: FleetWorkbookModel.BandGroup, title: String
    ) -> Data? {
        // 5 bands only — "No Data" has no area in a stacked trend (the donut includes it; this doesn't).
        let bandKeys: [(label: String, value: (MSCPBandCounts) -> Int)] = [
            ("Pass", { $0.pass }), ("Low", { $0.low }), ("Med-Low", { $0.medLow }),
            ("Medium", { $0.medium }), ("High", { $0.high })]
        let series = bandKeys.enumerated().map { idx, bk -> ChartSeries in
            let points = group.series.compactMap { bp -> (date: Date, value: Double)? in
                guard let date = SummaryJSONParser.dateFormatter.date(from: bp.date) else { return nil }
                return (date: date, value: Double(bk.value(bp.bands)))
            }
            return ChartSeries(
                label: bk.label, color: ChartPalette.complianceBandColors[idx], points: points)
        }
        return ChartRenderer.stackedAreaChart(
            series: series, title: "\(title) — Bands Over Time", yLabel: "Macs")
    }

    // MARK: - Fleet Trend

    private static func fleetTrendSheet(_ ws: Worksheet, _ model: FleetWorkbookModel) {
        let headers = ["Date", "Macs", "FileVault %", "SIP %", "Firewall %",
                       "Gatekeeper %", "Patch %", "OS Current %", "Security Score"]
        for (c, h) in headers.enumerated() { ws.write(h, row: 0, col: c, format: .header) }
        ws.freezePane(row: 1, col: 0)
        for (i, t) in model.trend.enumerated() {
            let r = i + 1
            ws.write(t.date, row: r, col: 0, format: .cell)
            ws.write(t.devices, row: r, col: 1, format: .int)
            ws.write(pct(t.fileVaultPct), row: r, col: 2, format: .cell)
            ws.write(pct(t.sipPct), row: r, col: 3, format: .cell)
            ws.write(pct(t.firewallPct), row: r, col: 4, format: .cell)
            ws.write(pct(t.gatekeeperPct), row: r, col: 5, format: .cell)
            ws.write(pct(t.patchPct), row: r, col: 6, format: .cell)
            ws.write(pct(t.osCurrentPct), row: r, col: 7, format: .cell)
            ws.write(pct(t.securityScore), row: r, col: 8, format: .cell)
        }
        // The chart's footnote is at most three rows and cuts what runs past them, so the whole
        // sentence is in the picture's alt text and in a cell under the table as well.
        let breakNote = trendBreakNote(model)
        if let breakNote {
            ws.write("Note: " + breakNote, row: model.trend.count + 2, col: 0, format: .yellow)
        }
        if model.trend.count >= 2, let png = trendLine(model) {
            ws.insertImage(
                row: model.trend.count + 3, col: 0, data: png, filename: "fleet-trend.png",
                description: (["Line chart of fleet security controls over time."]
                              + (breakNote.map { [$0] } ?? [])).joined(separator: " "))
        }
    }

    /// Which lines changed definition on which day and why: one sentence per day and reason,
    /// oldest day first, naming the lines in the chart's order, then why the group patch figure
    /// and score are left out (`gapNote`); nil when none did. English whatever the app's language.
    static func trendBreakNote(_ model: FleetWorkbookModel) -> String? {
        var groups: [(day: String, reason: String, labels: [String])] = []
        for kpi in trendKPIs() {
            for change in drawnBreaks(model, kpi) {
                let reason = change.reason ?? ""
                let same = groups.firstIndex { $0.day == change.date && $0.reason == reason }
                if let i = same {
                    if !groups[i].labels.contains(kpi.label) { groups[i].labels.append(kpi.label) }
                } else {
                    groups.append((day: change.date, reason: reason, labels: [kpi.label]))
                }
            }
        }
        let calendar = ChartRenderer.chartCalendar()
        let sentences = groups.sorted { ($0.day, $0.reason) < ($1.day, $1.reason) }
            .compactMap { group -> String? in
                guard let date = SummaryJSONParser.dateFormatter.date(from: group.day) else {
                    return nil
                }
                let day = ChartRenderer.dayLabel(date, calendar: calendar, withYear: true)
                return "\(group.labels.joined(separator: ", ")) measured differently from \(day)."
                    + (group.reason.isEmpty ? "" : " " + group.reason)
            }
        let all = sentences + [gapNote(model)].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    /// Why the group Patch % has no figure on some days, or on any: its workspaces recorded it
    /// on different definitions (`FleetRollup.groupPatch`). Said where the line stops, as the
    /// score's is.
    static func patchGapNote(_ model: FleetWorkbookModel) -> String? {
        guard let gap = model.patchGap else { return nil }
        if gap.drawsNothing {
            return "Patch compliance is not drawn for the group: \(FleetRollup.patchGroupCause). "
                + "Each workspace's own Trends shows its patch compliance."
        }
        let calendar = ChartRenderer.chartCalendar()
        let days = gap.days.compactMap(SummaryJSONParser.dateFormatter.date(from:)).map {
            ChartRenderer.dayLabel($0, calendar: calendar, withYear: false)
        }
        return "Patch compliance is not drawn on \(ChartRenderer.namedLines(days)): "
            + "\(FleetRollup.patchGroupCause)."
    }

    /// Both gap notes, in the chart's line order (patch, then the score); nil when no line has one.
    static func gapNote(_ model: FleetWorkbookModel) -> String? {
        let notes = [patchGapNote(model), scoreGapNote(model)].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Why the group Security Score has no figure on some days, or on any: its workspaces are
    /// scored under different definitions (`FleetRollup.groupScore`). Said under the
    /// chart and under the table alike, so the cells that read "—" and the line that stops
    /// are explained where they show.
    static func scoreGapNote(_ model: FleetWorkbookModel) -> String? {
        guard let gap = model.scoreGap else { return nil }
        let cause = gap.markOnly ? FleetRollup.scoreGroupMarkCause : FleetRollup.scoreGroupCause
        if gap.drawsNothing {
            return "Security Score is not drawn for the group: \(cause). "
                + "Each workspace's own Trends shows its score."
        }
        let calendar = ChartRenderer.chartCalendar()
        let days = gap.days.compactMap(SummaryJSONParser.dateFormatter.date(from:)).map {
            ChartRenderer.dayLabel($0, calendar: calendar, withYear: false)
        }
        return "Security Score is not drawn on \(ChartRenderer.namedLines(days)): \(cause)."
    }

    /// The breaks of one line. Each is on a day the line is drawn (`FleetWorkbookModel` puts it
    /// there), so the chart cuts the line across it.
    private static func drawnBreaks(
        _ model: FleetWorkbookModel, _ kpi: TrendKPI
    ) -> [FleetWorkbookModel.DefinitionBreak] {
        model.definitionBreaks.filter { $0.metric == kpi.metric }
    }

    static func trendLine(_ model: FleetWorkbookModel) -> Data? {
        let series = trendSeries(model)
        return series.isEmpty ? nil : ChartRenderer.lineChart(
            series: series, yAxis: .percent, title: "Fleet Trend",
            yLabel: "Percent, or score out of 100", footnote: gapNote(model))
    }

    private typealias Break = FleetWorkbookModel.DefinitionBreak
    private typealias TrendKPI = (label: String, metric: TrendSeries.Metric,
                                  value: (FleetWorkbookModel.TrendPoint) -> Double?)

    private static func trendKPIs() -> [TrendKPI] {
        [("FileVault %", .fileVault, { $0.fileVaultPct }), ("SIP %", .sip, { $0.sipPct }),
         ("Firewall %", .firewall, { $0.firewallPct }),
         ("Gatekeeper %", .gatekeeper, { $0.gatekeeperPct }),
         ("Patch %", .patch, { $0.patchPct }), ("OS Current %", .osCurrent, { $0.osCurrentPct }),
         ("Security Score", .securityScore, { $0.securityScore })]
    }

    /// The Fleet Trend chart's lines, one per KPI with a figure on some day.
    static func trendSeries(_ model: FleetWorkbookModel) -> [ChartSeries] {
        let built = trendKPIs().compactMap { kpi -> (series: ChartSeries, breaks: [Break])? in
            let points = model.trend.compactMap { tp -> (date: Date, value: Double)? in
                guard let date = SummaryJSONParser.dateFormatter.date(from: tp.date),
                      let value = kpi.value(tp) else { return nil }
                return (date: date, value: value)
            }
            guard !points.isEmpty else { return nil }
            var series = ChartSeries(
                label: kpi.label, color: ChartPalette.cgColor(forMetric: kpi.metric),
                points: points)
            let breaks = drawnBreaks(model, kpi)
            series.definitionChanges = Set(breaks.map(\.date))
                .compactMap(SummaryJSONParser.dateFormatter.date(from:)).sorted()
            return (series, breaks)
        }
        // The chart's footnote says a day's reasons on the clause of the first line whose latest
        // break is that day, each sentence once, however many lines gave it.
        var carried = Set<String>()
        return built.map { entry in
            var series = entry.series
            if let latest = entry.breaks.map(\.date).max(), carried.insert(latest).inserted {
                var reasons: [String] = []
                for reason in built.flatMap(\.breaks).filter({ $0.date == latest })
                    .compactMap(\.reason) where !reasons.contains(reason) {
                    reasons.append(reason)
                }
                series.definitionChangeReason = reasons.isEmpty
                    ? nil : reasons.joined(separator: " ")
            }
            return series
        }
    }

    // MARK: - Cell formatting

    private static func pct(_ value: Double?) -> String {
        PercentFormat.standard.text(value)
    }

}
