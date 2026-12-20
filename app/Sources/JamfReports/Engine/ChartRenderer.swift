import Foundation
import CoreGraphics
import CoreText
import ImageIO

// MARK: - Chart data types

struct ChartSeries: Sendable {
    var label: String
    let color: CGColor
    let points: [(date: Date, value: Double)]
    /// Days the series' definition changed: the line chart breaks there and marks the day.
    var definitionChanges: [Date] = []
    /// The first day after a run of summaries without the figure: the line chart starts a new
    /// stroke there and draws no marker. Reports leave it empty.
    var gapBreaks: [Date] = []
    /// What the latest of those changes changed, appended to its footnote clause.
    var definitionChangeReason: String? = nil
}

struct BarChartData: Sendable {
    let categories: [String]
    let values: [Double]
    let colors: [CGColor]
    /// A second, grey line under each category label (for example "latest 26.7.3").
    var subLabels: [String]? = nil
    /// Text drawn on or above each bar (for example "2 Macs · 50%").
    var valueLabels: [String]? = nil
}

// MARK: - Chart renderer

/// Renders charts to PNG `Data` using CoreGraphics.
/// No WindowServer dependency — safe for LaunchAgent headless context.
enum ChartRenderer {

    /// Standard chart dimensions: 1200×600 pt, written at 2× (2400×1200 px).
    static let defaultSize = CGSize(width: 1200, height: 600)

    // MARK: - Public entry points

    /// A line chart over days. `yAxis` is required so a percentage never lands on a count
    /// axis. One day of history is drawn as points in the middle with a note saying so.
    ///
    /// `facts` and `lineEndLabels` are for slide images only and default to off, so a report's
    /// chart is drawn as before unless its note is longer than one row (it then wraps; see
    /// `noteRows`). `facts` is a second footer line, above the notes, that
    /// carries the as-of date followed by the text given; `lineEndLabels` names each line at
    /// its end in place of the legend.
    static func lineChart(
        series: [ChartSeries],
        yAxis: ChartYAxis,
        size: CGSize = defaultSize,
        title: String? = nil,
        yLabel: String? = nil,
        footnote: String? = nil,
        asOf: Date? = nil,
        facts: String? = nil,
        lineEndLabels: Bool = false
    ) -> Data? {
        guard series.contains(where: { !$0.points.isEmpty }) else { return nil }
        return renderToPNG(size: size) { ctx in
            drawLineChart(ctx: ctx, series: series, yAxis: yAxis, size: size, title: title,
                          yLabel: yLabel, footnote: footnote, asOf: asOf, facts: facts,
                          lineEndLabels: lineEndLabels)
        }
    }

    /// A stacked area chart of Mac counts over days. One day is drawn as a stacked column.
    /// `facts` as in `lineChart`.
    static func stackedAreaChart(
        series: [ChartSeries],
        size: CGSize = defaultSize,
        title: String? = nil,
        yLabel: String? = nil,
        footnote: String? = nil,
        asOf: Date? = nil,
        facts: String? = nil
    ) -> Data? {
        guard series.contains(where: { !$0.points.isEmpty }) else { return nil }
        return renderToPNG(size: size) { ctx in
            drawStackedAreaChart(ctx: ctx, series: series, size: size, title: title,
                                 yLabel: yLabel, footnote: footnote, asOf: asOf, facts: facts)
        }
    }

    /// A vertical bar chart for one snapshot. `facts` as in `lineChart`.
    static func barChart(
        data: BarChartData,
        yAxis: ChartYAxis,
        size: CGSize = defaultSize,
        title: String? = nil,
        yLabel: String? = nil,
        footnote: String? = nil,
        asOf: Date? = nil,
        facts: String? = nil
    ) -> Data? {
        guard !data.categories.isEmpty else { return nil }
        return renderToPNG(size: size) { ctx in
            drawBarChart(ctx: ctx, data: data, yAxis: yAxis, size: size, title: title,
                         yLabel: yLabel, footnote: footnote, asOf: asOf, facts: facts)
        }
    }

    // MARK: - Donut / ring chart

    /// A single slice in a donut chart.
    struct DonutSlice: Sendable, Identifiable {
        let label: String
        let count: Int
        let pct: Double
        let color: CGColor

        var id: String { label }
    }

    /// Render a donut (ring) chart with a right-side legend.
    ///
    /// Legend rows show `"<label>: N (P%)"` for each slice, top-to-bottom.
    static func donutChart(
        slices: [DonutSlice],
        title: String,
        footer: String? = nil,
        size: CGSize = CGSize(width: 900, height: 480),
        asOf: Date? = nil
    ) -> Data? {
        // Require at least one slice with a positive total to avoid divide-by-zero.
        let total = slices.reduce(0) { $0 + $1.count }
        guard !slices.isEmpty, total > 0 else { return nil }
        return renderToPNG(size: size) { ctx in
            drawDonutChart(ctx: ctx, slices: slices, title: title,
                           footer: donutFooter(footer, asOf: asOf), size: size, total: total)
        }
    }

    // MARK: - Colours

    static let ink = CGColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1)
    static let muted = CGColor(red: 0.38, green: 0.38, blue: 0.38, alpha: 1)
    static let gridColor = CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1)
    static let axisColor = CGColor(red: 0.35, green: 0.35, blue: 0.35, alpha: 1)
    static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

    // MARK: - Line chart drawing

    private static func drawLineChart(
        ctx: CGContext, series: [ChartSeries], yAxis: ChartYAxis, size: CGSize,
        title: String?, yLabel: String?, footnote: String?, asOf: Date?, facts: String?,
        lineEndLabels: Bool
    ) {
        let calendar = chartCalendar()
        let byDay = series.map { dailyValues($0, calendar: calendar) }
        let days = byDay.flatMap(\.keys)
        guard let first = days.min(), let last = days.max() else { return }
        let scale = axisScale(maxValue: byDay.flatMap(\.values).max() ?? 0, kind: yAxis)
        let ticks = scale.ticks.map { tickLabel($0, kind: yAxis) }
        let changes = series.map { Set($0.definitionChanges.map(calendar.startOfDay)) }
        let strokeBreaks = zip(series, changes).map { s, changed in
            changed.union(s.gapBreaks.map(calendar.startOfDay))
        }
        let footer = footerLines(asOf: asOf, facts: facts)
        let note = lineNotes(series: series, footnote: footnote, asOf: footer.notesAsOf,
                             calendar: calendar, first: first, last: last)
        // Named at their ends, the lines need no legend, and the plot leaves room for the names.
        let names = lineEndLabels ? series.map(\.label) : []
        let lay = layout(size: size, title: title, legend: lineEndLabels ? [] : series.map(\.label),
                         yLabel: yLabel, yTickLabels: ticks, xLabelRowCount: 1, footnote: note,
                         facts: footer.facts, trailingInset: endLabelInset(names, size: size))

        drawYAxis(ctx: ctx, plot: lay.plot, scale: scale, labels: ticks)
        drawDateLabels(ctx: ctx, lay: lay, first: first, last: last, calendar: calendar)
        drawDefinitionMarkers(ctx: ctx, days: changes.reduce(into: Set<Date>()) { $0.formUnion($1) },
                              first: first, last: last, plot: lay.plot)
        var ends: [(index: Int, point: CGPoint)] = []
        for (index, (s, values)) in zip(series, byDay).enumerated() {
            if let end = strokeSeries(ctx: ctx, series: s, values: values,
                                      breaks: strokeBreaks[index], first: first, last: last,
                                      scale: scale, plot: lay.plot) {
                ends.append((index, end))
            }
        }
        if lineEndLabels {
            drawEndLabels(ctx: ctx, labels: endLabels(series: series, ends: ends, plot: lay.plot,
                                                      size: size))
        }
        drawChrome(ctx: ctx, lay: lay, title: title,
                   legend: lineEndLabels ? [] : series.map {
                       ChartLegendEntry(label: $0.label, color: $0.color)
                   },
                   yLabel: yLabel, facts: footer.facts)
    }

    /// One series' line and point markers; its newest point, or nil when it has none.
    private static func strokeSeries(
        ctx: CGContext, series s: ChartSeries, values: [Date: Double], breaks: Set<Date>,
        first: Date, last: Date, scale: AxisScale, plot: CGRect
    ) -> CGPoint? {
        let days = values.keys.sorted()
        let pts = days.map { d in
            CGPoint(x: xPosition(d, first: first, last: last, plot: plot),
                    y: yPosition(values[d] ?? 0, scale: scale, plot: plot))
        }
        guard let start = pts.first else { return nil }
        ctx.setStrokeColor(s.color)
        ctx.setLineWidth(2.5)
        if pts.count > 1 {
            ctx.move(to: start)
            // A day whose definition changed, or that follows a run without the figure,
            // starts a new stroke, not a join.
            for (day, pt) in zip(days, pts).dropFirst() {
                if breaks.contains(day) { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
            }
            ctx.strokePath()
        }
        ctx.setFillColor(s.color)
        let r: CGFloat = pts.count > 1 ? 3.5 : 6
        for pt in pts {
            ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: 2 * r, height: 2 * r))
        }
        return pts.last
    }

    /// A dashed vertical line, labelled at the top of the plot, on each day a definition changed.
    private static func drawDefinitionMarkers(
        ctx: CGContext, days: Set<Date>, first: Date, last: Date, plot: CGRect
    ) {
        let text = "Measured differently"
        let width = textWidth(text, fontSize: Style.noteFont)
        let xs = days.sorted().map { xPosition($0, first: first, last: last, plot: plot) }
        let labelled = labelledMarkers(xs, labelWidth: width + 8)
        for (index, x) in xs.enumerated() {
            ctx.saveGState()
            ctx.setStrokeColor(muted)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.move(to: CGPoint(x: x, y: plot.minY))
            ctx.addLine(to: CGPoint(x: x, y: plot.maxY))
            ctx.strokePath()
            ctx.restoreGState()
            guard labelled.contains(index) else { continue }
            // Right of the line, or left of it where the plot ends first.
            let fitsRight = x + 4 + width <= plot.maxX
            drawText(ctx: ctx, text: text,
                     at: CGPoint(x: fitsRight ? x + 4 : x - 4, y: plot.minY + 8),
                     fontSize: Style.noteFont, color: muted,
                     alignment: fitsRight ? .left : .right)
        }
    }

    /// Which of the markers at sorted positions `xs` carry a label: the first, then each one at
    /// least `labelWidth` past the last labelled, so markers close together share one label
    /// instead of printing over each other.
    nonisolated static func labelledMarkers(_ xs: [CGFloat], labelWidth: CGFloat) -> Set<Int> {
        var labelled: Set<Int> = []
        var lastX: CGFloat?
        for (index, x) in xs.enumerated() where lastX.map({ x - $0 >= labelWidth }) ?? true {
            labelled.insert(index)
            lastX = x
        }
        return labelled
    }

    /// A day's clause names this many lines in full before it counts the rest.
    static let namedLinesBeforeCount = 2
    /// A day with up to this many lines names them all ("A, B and C"); counting the rest of
    /// three would read "A, B and 1 more".
    static let linesNamedInFull = 3

    /// "Patch % measured differently from Nov 3, 2026", one clause per day, oldest first. Lines
    /// that break the same day share its clause, named in the series' own order: "FileVault %,
    /// SIP % and 4 more measured differently from Nov 3, 2026: <reason>". A series' reason
    /// goes on the clause of its latest change; lines of one day that give different reasons
    /// keep each, once, in the series' order. The last reason's closing full stop is dropped
    /// where another clause follows, so the join never reads ".;".
    static func definitionChangeNote(_ series: [ChartSeries], calendar: Calendar) -> String? {
        var labels: [Date: [String]] = [:]
        var reasons: [Date: [String]] = [:]
        for s in series {
            let latest = s.definitionChanges.max().map(calendar.startOfDay)
            for day in Set(s.definitionChanges.map(calendar.startOfDay)) {
                labels[day, default: []].append(s.label)
                if day == latest, let reason = s.definitionChangeReason,
                   !(reasons[day] ?? []).contains(reason) {
                    reasons[day, default: []].append(reason)
                }
            }
        }
        let days = labels.keys.sorted()
        let clauses = days.enumerated().map { index, day -> String in
            let when = dayLabel(day, calendar: calendar, withYear: true)
            let clause = "\(namedLines(labels[day] ?? [])) measured differently from \(when)"
            guard var given = reasons[day], !given.isEmpty else { return clause }
            if index < days.count - 1, given[given.count - 1].hasSuffix(".") {
                given[given.count - 1].removeLast()
            }
            return "\(clause): \(given.joined(separator: " "))"
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: "; ")
    }

    /// "A", "A and B", "A, B and C", and from four names "A, B and 2 more": a day's lines, or the
    /// days a figure is left out.
    static func namedLines(_ labels: [String]) -> String {
        if labels.count > linesNamedInFull {
            let named = labels.prefix(namedLinesBeforeCount).joined(separator: ", ")
            return "\(named) and \(labels.count - namedLinesBeforeCount) more"
        }
        guard let last = labels.last, labels.count > 1 else { return labels.first ?? "" }
        return "\(labels.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// One takeaway per series, over the days since its last definition change, for a chart's
    /// footnote: "Patch rose from 70.0% to 82.0% since 4 Nov 2026."
    static func takeawayNote(
        _ series: [ChartSeries], yAxis: ChartYAxis, format: PercentFormat
    ) -> String? {
        let calendar = chartCalendar()
        let sentences = series.compactMap { s -> String? in
            let start = s.definitionChanges.max().map(calendar.startOfDay)
            let points = s.points.sorted { $0.date < $1.date }
                .filter { p in start.map { calendar.startOfDay(for: p.date) >= $0 } ?? true }
            guard points.count >= 2, let first = points.first, let last = points.last else {
                return nil
            }
            let label = s.label.hasSuffix(" %") ? String(s.label.dropLast(2)) : s.label
            return TrendChange.takeaway(
                label: label, unit: yAxis == .percent ? "%" : "", first: first.value,
                last: last.value, since: dayLabel(first.date, calendar: calendar, withYear: true),
                format: format, range: TrendChange.range(of: points.map(\.value)),
                groupsCounts: true)
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// A trend chart's footnote for `charts.story`: nothing at `plain`, the takeaway at
    /// `guided`, and for a single line at `annotated` its high, low and largest change too.
    static func storyNote(
        _ series: [ChartSeries], yAxis: ChartYAxis, format: PercentFormat, story: ChartStory
    ) -> String? {
        guard story.tellsTakeaway else { return nil }
        let takeaway = takeawayNote(series, yAxis: yAxis, format: format)
        guard story.annotates, series.count == 1, let line = series.first,
              let highlights = highlightsNote(line, yAxis: yAxis, format: format) else {
            return takeaway
        }
        return [takeaway, highlights].compactMap { $0 }.joined(separator: " ")
    }

    /// "High 82.0% (5 Nov 2026), low 70.0% (3 Nov 2026), largest change +12.0 pp (3 Nov 2026)."
    /// The largest change never spans a definition change. English: workbooks are not
    /// translated.
    static func highlightsNote(
        _ series: ChartSeries, yAxis: ChartYAxis, format: PercentFormat
    ) -> String? {
        let calendar = chartCalendar()
        let points = series.points.sorted { $0.date < $1.date }
        let changes = Set(series.definitionChanges.map(calendar.startOfDay))
        var segment = 0
        let segments = points.map { point -> Int in
            if changes.contains(calendar.startOfDay(for: point.date)) { segment += 1 }
            return segment
        }
        guard let highlights = TrendHighlights.compute(
            points.map { TrendHighlights.Point(date: $0.date, value: $0.value) }, segments: segments)
        else { return nil }
        let unit = yAxis == .percent ? "%" : ""
        func value(_ v: Double) -> String {
            unit == "%" ? format.text(v) : ExportText.count(Int(v.rounded()))
        }
        func day(_ d: Date) -> String { dayLabel(d, calendar: calendar, withYear: true) }
        let high = "High \(value(highlights.high.value)) (\(day(highlights.high.date)))"
        let low = "low \(value(highlights.low.value)) (\(day(highlights.low.date)))"
        guard let change = highlights.largestChange else { return "\(high), \(low)." }
        let size = TrendChange(unit: unit, polarity: .neutral, first: change.from.value,
                               last: change.to.value, format: format, groupsCounts: true).pillText
        return "\(high), \(low), largest change \(size) (\(day(change.to.date)))."
    }

    // MARK: - Stacked area chart drawing

    private static func drawStackedAreaChart(
        ctx: CGContext, series: [ChartSeries], size: CGSize,
        title: String?, yLabel: String?, footnote: String?, asOf: Date?, facts: String?
    ) {
        let calendar = chartCalendar()
        let byDay = series.map { dailyValues($0, calendar: calendar) }
        let days = Set(byDay.flatMap(\.keys)).sorted()
        guard let first = days.first, let last = days.last else { return }
        let totals = days.map { d in byDay.reduce(0) { $0 + ($1[d] ?? 0) } }
        let scale = axisScale(maxValue: totals.max() ?? 0, kind: .count)
        let ticks = scale.ticks.map { tickLabel($0, kind: .count) }
        let footer = footerLines(asOf: asOf, facts: facts)
        let note = stackedNotes(footnote: footnote, first: first, last: last,
                                asOf: footer.notesAsOf, calendar: calendar)
        let lay = layout(size: size, title: title, legend: series.map(\.label), yLabel: yLabel,
                         yTickLabels: ticks, xLabelRowCount: 1, footnote: note,
                         facts: footer.facts)

        drawYAxis(ctx: ctx, plot: lay.plot, scale: scale, labels: ticks)
        drawDateLabels(ctx: ctx, lay: lay, first: first, last: last, calendar: calendar)
        // Stacked from the last series up, as the band trend has always drawn it.
        var base = [Date: Double]()
        let columnWidth = min(140, lay.plot.width * 0.2)
        for (s, values) in zip(series, byDay).reversed() {
            ctx.setFillColor(s.color.copy(alpha: 0.75) ?? s.color)
            if days.count == 1 {
                let top = yPosition((base[first] ?? 0) + (values[first] ?? 0), scale: scale, plot: lay.plot)
                let bottom = yPosition(base[first] ?? 0, scale: scale, plot: lay.plot)
                ctx.fill(CGRect(x: lay.plot.midX - columnWidth / 2, y: top,
                                width: columnWidth, height: bottom - top))
            } else {
                let xs = days.map { xPosition($0, first: first, last: last, plot: lay.plot) }
                let tops = days.map {
                    yPosition((base[$0] ?? 0) + (values[$0] ?? 0), scale: scale, plot: lay.plot)
                }
                let bottoms = days.map { yPosition(base[$0] ?? 0, scale: scale, plot: lay.plot) }
                ctx.move(to: CGPoint(x: xs[0], y: tops[0]))
                for i in xs.indices.dropFirst() { ctx.addLine(to: CGPoint(x: xs[i], y: tops[i])) }
                for i in xs.indices.reversed() { ctx.addLine(to: CGPoint(x: xs[i], y: bottoms[i])) }
                ctx.closePath()
                ctx.fillPath()
            }
            for d in days { base[d, default: 0] += values[d] ?? 0 }
        }
        drawChrome(ctx: ctx, lay: lay, title: title,
                   legend: series.map { ChartLegendEntry(label: $0.label, color: $0.color) },
                   yLabel: yLabel, facts: footer.facts)
    }

    // MARK: - Bar chart drawing

    private static func drawBarChart(
        ctx: CGContext, data: BarChartData, yAxis: ChartYAxis, size: CGSize,
        title: String?, yLabel: String?, footnote: String?, asOf: Date?, facts: String?
    ) {
        let footer = footerLines(asOf: asOf, facts: facts)
        let note = barNotes(footnote: footnote, asOf: footer.notesAsOf)
        let scale = axisScale(maxValue: data.values.max() ?? 0, kind: yAxis)
        let ticks = scale.ticks.map { tickLabel($0, kind: yAxis) }
        let lay = layout(size: size, title: title, legend: [], yLabel: yLabel,
                         yTickLabels: ticks, xLabelRowCount: data.subLabels == nil ? 1 : 2,
                         footnote: note, facts: footer.facts)
        drawYAxis(ctx: ctx, plot: lay.plot, scale: scale, labels: ticks)

        let slot = lay.plot.width / CGFloat(data.categories.count)
        let barWidth = min(slot * 0.6, 180)
        for idx in data.categories.indices {
            let centerX = lay.plot.minX + slot * (CGFloat(idx) + 0.5)
            let top = yPosition(data.values[idx], scale: scale, plot: lay.plot)
            ctx.setFillColor(data.colors[safe: idx] ?? ChartPalette.noDataColor)
            ctx.fill(CGRect(x: centerX - barWidth / 2, y: top, width: barWidth,
                            height: lay.plot.maxY - top))
            if let value = data.valueLabels?[safe: idx] {
                let text = fitted(value, fontSize: Style.valueFont, maxWidth: slot - 8, bold: true)
                // Above the bar when there is room, else just inside its top in white.
                let above = top - lineHeight(Style.valueFont) / 2 - 6
                let inside = above - lineHeight(Style.valueFont) / 2 < lay.plot.minY
                drawText(ctx: ctx, text: text,
                         at: CGPoint(x: centerX, y: inside ? top + lineHeight(Style.valueFont) : above),
                         fontSize: Style.valueFont, color: inside ? white : ink,
                         alignment: .center, bold: true)
            }
            if let row = lay.xLabelRows.first {
                drawText(ctx: ctx, text: fitted(data.categories[idx], fontSize: Style.axisFont,
                                               maxWidth: slot - 8, bold: true),
                         at: CGPoint(x: centerX, y: row.midY), fontSize: Style.axisFont,
                         color: ink, alignment: .center, bold: true)
            }
            if let sub = data.subLabels?[safe: idx], let row = lay.xLabelRows[safe: 1] {
                drawText(ctx: ctx, text: fitted(sub, fontSize: Style.axisFont, maxWidth: slot - 8),
                         at: CGPoint(x: centerX, y: row.midY),
                         fontSize: Style.axisFont, color: muted, alignment: .center)
            }
        }
        drawChrome(ctx: ctx, lay: lay, title: title, legend: [], yLabel: yLabel,
                   facts: footer.facts)
    }

    // MARK: - Donut drawing

    private static func drawDonutChart(
        ctx: CGContext, slices: [DonutSlice], title: String, footer: String?,
        size: CGSize, total: Int
    ) {
        let legendWidth: CGFloat = 300
        let ringAreaWidth = size.width - legendWidth
        let centerX = ringAreaWidth / 2
        let titleHeight = lineHeight(Style.titleFont)
        let footerHeight = footer == nil ? 0 : lineHeight(Style.noteFont) + 12
        let ringTop = Style.pad + titleHeight + 16
        let ringBottom = size.height - Style.pad - footerHeight
        let outerR = min(ringAreaWidth - 2 * Style.pad, ringBottom - ringTop) / 2
        let innerR = outerR * 0.55
        let centerY = (ringTop + ringBottom) / 2
        let center = CGPoint(x: centerX, y: centerY)

        // Title and footer are centred on the ring, so they line up with it.
        drawText(ctx: ctx, text: fitted(title, fontSize: Style.titleFont,
                                        maxWidth: ringAreaWidth - 2 * Style.pad, bold: true),
                 at: CGPoint(x: centerX, y: Style.pad + titleHeight / 2),
                 fontSize: Style.titleFont, color: ink, alignment: .center, bold: true)

        var startAngle: CGFloat = -.pi / 2  // 12 o'clock
        for slice in slices {
            let fraction = Double(slice.count) / Double(total)
            let sweep = CGFloat(fraction * 2 * .pi)
            ctx.move(to: center)
            ctx.addArc(center: center, radius: outerR, startAngle: startAngle,
                       endAngle: startAngle + sweep, clockwise: false)
            ctx.closePath()
            ctx.setFillColor(slice.color)
            ctx.fillPath()
            // Thin white gap between slices.
            ctx.move(to: center)
            ctx.addArc(center: center, radius: outerR + 1, startAngle: startAngle - 0.005,
                       endAngle: startAngle + 0.005, clockwise: false)
            ctx.setFillColor(white)
            ctx.fillPath()
            if fraction > 0.07 {
                let mid = startAngle + sweep / 2
                let r = (outerR + innerR) / 2
                let label = sliceLabel(slice.count, ringWidth: outerR - innerR)
                drawText(ctx: ctx, text: label,
                         at: CGPoint(x: centerX + r * cos(mid), y: centerY + r * sin(mid)),
                         fontSize: 13, color: white, alignment: .center, bold: true)
            }
            startAngle += sweep
        }
        ctx.setFillColor(white)
        ctx.fillEllipse(in: CGRect(x: centerX - innerR, y: centerY - innerR,
                                   width: innerR * 2, height: innerR * 2))
        drawText(ctx: ctx, text: "Total", at: CGPoint(x: centerX, y: centerY - 12),
                 fontSize: 12, color: muted, alignment: .center)
        drawText(ctx: ctx, text: ExportText.count(total), at: CGPoint(x: centerX, y: centerY + 10),
                 fontSize: 20, color: ink, alignment: .center, bold: true)

        drawDonutLegend(ctx: ctx, slices: slices, startX: ringAreaWidth + 10,
                        centerY: centerY, maxWidth: legendWidth - 30)
        if let footer {
            drawText(ctx: ctx, text: fitted(footer, fontSize: Style.noteFont,
                                            maxWidth: ringAreaWidth - 2 * Style.pad),
                     at: CGPoint(x: centerX,
                                 y: size.height - Style.pad - lineHeight(Style.noteFont) / 2),
                     fontSize: Style.noteFont, color: muted, alignment: .center)
        }
    }

    /// A slice's count inside the ring: the grouped number when it fits the ring, else thousands
    /// rounded to the nearest ("2k" for 1,999). From 999,500 up the "k" form would read
    /// "1000k", so the full number stands even where it is wider than the ring.
    static func sliceLabel(_ count: Int, ringWidth: CGFloat) -> String {
        let full = ExportText.count(count)
        if count < 1000 || count >= 999_500
            || textWidth(full, fontSize: 13, bold: true) <= ringWidth - 8 {
            return full
        }
        return "\((count + 500) / 1000)k"
    }

    /// One legend row: "macOS 26: 1,000 (81%)".
    static func donutLegendText(_ slice: DonutSlice) -> String {
        "\(slice.label): \(ExportText.count(slice.count))"
            + " (\(PercentFormat.whole.text(slice.pct)))"
    }

    private static func drawDonutLegend(
        ctx: CGContext, slices: [DonutSlice], startX: CGFloat, centerY: CGFloat, maxWidth: CGFloat
    ) {
        let rowHeight: CGFloat = 26
        let top = centerY - CGFloat(slices.count) * rowHeight / 2
        let labelX = startX + Style.swatch + Style.swatchGap
        for (idx, slice) in slices.enumerated() {
            let y = top + (CGFloat(idx) + 0.5) * rowHeight
            ctx.setFillColor(slice.color)
            ctx.fill(CGRect(x: startX, y: y - Style.swatch / 2,
                            width: Style.swatch, height: Style.swatch))
            drawText(ctx: ctx, text: fitted(donutLegendText(slice), fontSize: Style.legendFont,
                                            maxWidth: maxWidth - (labelX - startX)),
                     at: CGPoint(x: labelX, y: y), fontSize: Style.legendFont, color: ink,
                     alignment: .left)
        }
    }

    // MARK: - Shared drawing

    /// Title, legend, y-axis title and footnote, each in its own `Layout` band.
    private static func drawChrome(
        ctx: CGContext, lay: Layout, title: String?, legend: [ChartLegendEntry],
        yLabel: String?, facts: String? = nil
    ) {
        if let title, let rect = lay.title {
            drawText(ctx: ctx, text: fitted(title, fontSize: Style.titleFont,
                                            maxWidth: rect.width + 1, bold: true),
                     at: CGPoint(x: rect.midX, y: rect.midY), fontSize: Style.titleFont,
                     color: ink, alignment: .center, bold: true)
        }
        for (rect, entry) in zip(lay.legend, legend) {
            ctx.setFillColor(entry.color)
            ctx.fill(CGRect(x: rect.minX, y: rect.midY - Style.swatch / 2,
                            width: Style.swatch, height: Style.swatch))
            let labelX = rect.minX + Style.swatch + Style.swatchGap
            drawText(ctx: ctx, text: fitted(entry.label, fontSize: Style.legendFont,
                                            maxWidth: rect.maxX - labelX + 1),
                     at: CGPoint(x: labelX, y: rect.midY), fontSize: Style.legendFont,
                     color: ink, alignment: .left)
        }
        if let yLabel, let rect = lay.axisTitle {
            drawText(ctx: ctx, text: yLabel, at: CGPoint(x: rect.minX, y: rect.midY),
                     fontSize: Style.axisFont, color: muted, alignment: .left)
        }
        var lines: [(String?, CGRect?)] = zip(lay.noteLines, lay.notes).map { ($0, $1) }
        lines.append((facts, lay.facts))
        for (text, rect) in lines {
            guard let text, let rect else { continue }
            drawText(ctx: ctx, text: fitted(text, fontSize: Style.noteFont,
                                            maxWidth: rect.width + 1),
                     at: CGPoint(x: rect.minX, y: rect.midY), fontSize: Style.noteFont,
                     color: muted, alignment: .left)
        }
    }

    private static func drawYAxis(ctx: CGContext, plot: CGRect, scale: AxisScale, labels: [String]) {
        ctx.setLineWidth(0.5)
        for (value, label) in zip(scale.ticks, labels) {
            let y = yPosition(value, scale: scale, plot: plot)
            ctx.setStrokeColor(gridColor)
            ctx.move(to: CGPoint(x: plot.minX, y: y))
            ctx.addLine(to: CGPoint(x: plot.maxX, y: y))
            ctx.strokePath()
            drawText(ctx: ctx, text: label, at: CGPoint(x: plot.minX - 8, y: y),
                     fontSize: Style.axisFont, color: muted, alignment: .right)
        }
        ctx.setStrokeColor(axisColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: plot.minX, y: plot.minY))
        ctx.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        ctx.strokePath()
    }

    private static func drawDateLabels(
        ctx: CGContext, lay: Layout, first: Date, last: Date, calendar: Calendar
    ) {
        guard let row = lay.xLabelRows.first else { return }
        let withYear = calendar.component(.year, from: first) != calendar.component(.year, from: last)
        for tick in dateTicks(from: first, to: last, calendar: calendar,
                              maxTicks: maxDateTicks(forWidth: lay.plot.width)) {
            let x = xPosition(tick, first: first, last: last, plot: lay.plot)
            drawText(ctx: ctx, text: dayLabel(tick, calendar: calendar, withYear: withYear),
                     at: CGPoint(x: x, y: row.midY), fontSize: Style.axisFont, color: muted,
                     alignment: .center)
        }
    }

    /// A series' values by calendar day; a later point on the same day replaces an earlier one.
    static func dailyValues(_ series: ChartSeries, calendar: Calendar) -> [Date: Double] {
        var out: [Date: Double] = [:]
        for p in series.points.sorted(by: { $0.date < $1.date }) {
            out[calendar.startOfDay(for: p.date)] = p.value
        }
        return out
    }

    static func singleDayNote(first: Date, last: Date, calendar: Calendar) -> String? {
        guard first == last else { return nil }
        let day = dayLabel(first, calendar: calendar, withYear: true)
        return "Only one day of history so far (\(day))."
    }

    /// "As of 2026-11-16", the date of the data the chart was drawn from. A nil or
    /// `.distantPast` date (an unparsed summary) gives no line, never "As of 0001-01-01".
    /// POSIX, so a language setting never changes the digits.
    static func asOfLine(_ date: Date?) -> String? {
        guard let date, date != .distantPast else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = chartCalendar()
        formatter.timeZone = formatter.calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return "As of \(formatter.string(from: date))"
    }

    /// As-of line, definition-change note, footnote, one-day note, in that order.
    static func lineNotes(series: [ChartSeries], footnote: String?, asOf: Date?,
                          calendar: Calendar, first: Date, last: Date) -> String? {
        joinedNote(
            joinedNote(asOfLine(asOf),
                       joinedNote(definitionChangeNote(series, calendar: calendar), footnote)),
            singleDayNote(first: first, last: last, calendar: calendar))
    }

    /// As-of line, footnote, one-day note.
    static func stackedNotes(footnote: String?, first: Date, last: Date, asOf: Date?,
                             calendar: Calendar) -> String? {
        joinedNote(joinedNote(asOfLine(asOf), footnote),
                   singleDayNote(first: first, last: last, calendar: calendar))
    }

    /// A slide image's footer: with `facts`, the as-of date moves into that first line and the
    /// notes line drops it, so each part is said once. Without it, the notes carry the date
    /// as they always have.
    static func footerLines(asOf: Date?, facts: String?) -> (facts: String?, notesAsOf: Date?) {
        guard let facts else { return (nil, asOf) }
        return (joinedNote(asOfLine(asOf), facts), nil)
    }

    /// The newest point any series draws: the date a trend chart is "as of".
    static func newestPointDate(_ series: [ChartSeries]) -> Date? {
        series.flatMap(\.points).map(\.date).max()
    }

    // The two single-note kinds pass an undated note through untouched, as before.
    static func barNotes(footnote: String?, asOf: Date?) -> String? {
        asOfLine(asOf).map { joinedNote($0, footnote) } ?? footnote
    }

    static func donutFooter(_ footer: String?, asOf: Date?) -> String? {
        asOfLine(asOf).map { joinedNote($0, footer) } ?? footer
    }

    /// What a notes line puts between its parts, and where a slide image may break it.
    static let noteSeparator = "  ·  "

    private static func joinedNote(_ a: String?, _ b: String?) -> String? {
        let parts = [a, b].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: noteSeparator)
    }

    // MARK: - Core rendering

    private static func renderToPNG(size: CGSize, draw: (CGContext) -> Void) -> Data? {
        let scale: CGFloat = 2.0
        guard let ctx = CGContext(
            data: nil,
            width: Int(size.width * scale),
            height: Int(size.height * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(white)
        ctx.fill(CGRect(origin: .zero, size: size))
        draw(ctx)

        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Text rendering (CoreText)

    enum TextAlignment { case left, center, right }

    /// Draws one line of text whose vertical centre is `point.y`.
    static func drawText(
        ctx: CGContext,
        text: String,
        at point: CGPoint,
        fontSize: CGFloat,
        color: CGColor,
        alignment: TextAlignment = .left,
        bold: Bool = false
    ) {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString,
                                        fontSize, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                      kCTForegroundColorAttributeName: color]
        guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)
        else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        let width = CTLineGetBoundsWithOptions(line, []).width
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)

        let x: CGFloat
        switch alignment {
        case .left: x = point.x
        case .center: x = point.x - width / 2
        case .right: x = point.x - width
        }
        // Baseline placed so the line's ascent-to-descent box is centred on point.y.
        let baseline = point.y + (ascent - descent) / 2
        ctx.saveGState()
        ctx.translateBy(x: x, y: baseline)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
