import SwiftUI
import Charts

// MARK: - Helpers


extension Array {
    subscript(safe idx: Int) -> Element? { indices.contains(idx) ? self[idx] : nil }
}

enum TrendDemoSeries {
    static let dates: [Date] =
        DemoData.trendDates.compactMap { SummaryJSONParser.dateFormatter.date(from: $0) }

    /// `workspace`'s demo series under `scope`; meridian-prod's by default, which the band
    /// charts read. The band charts count whole-fleet `ea-results` rows (Decision 4) and pass
    /// `.whole`.
    static func values(
        for metric: TrendSeries.Metric, workspace: String = DemoData.org.profile,
        scope: FleetScope
    ) -> [Double] {
        DemoData.trends(for: workspace, scope: scope)[metric] ?? []
    }

    static func points(
        for metric: TrendSeries.Metric, range: TrendRange,
        workspace: String = DemoData.org.profile, scope: FleetScope
    ) -> [TrendPoint] {
        points(
            dates: dates, values: values(for: metric, workspace: workspace, scope: scope),
            range: range)
    }

    static func points(dates: [Date], values: [Double], range: TrendRange) -> [TrendPoint] {
        let count = min(dates.count, values.count)
        guard count > 0 else { return [] }

        let allPoints = (0..<count).map { idx in
            TrendPoint(date: dates[idx], value: values[idx])
        }
        guard let latest = allPoints.last?.date else { return [] }
        guard let start = startDate(for: range, latest: latest) else { return allPoints }
        return allPoints.filter { $0.date >= start }
    }

    /// The demo fleet's weekly mSCP band counts, Pass through High, by absolute
    /// week so the visible range only filters them. Each week sums to that
    /// week's `.mscpBandTrend` total (Macs with compliance data), Pass is the
    /// compliance trend's share of it, and the last week is exactly
    /// `DemoData.complianceBands`. The split of the rest drifts to that week's
    /// from a start weighted toward the high bands.
    static let weeklyBandCounts: [[Int]] = {
        let totals = values(for: .mscpBandTrend, scope: .whole)
        let passShares = values(for: .compliance, scope: .whole)
        let lastCounts = DemoData.complianceBands.map(\.count)
        let lastRest = Double(max(lastCounts.dropFirst().reduce(0, +), 1))
        let startShares: [Double] = [0.48, 0.27, 0.15]
        let endShares: [Double] = lastCounts.dropFirst().prefix(3).map { Double($0) / lastRest }
        let lastWeek = totals.count - 1
        return totals.indices.map { week -> [Int] in
            if week == lastWeek { return lastCounts }
            let t = Double(week) / Double(max(lastWeek, 1))
            let total = Int(totals[week].rounded())
            let pass = Int((Double(total) * (passShares[safe: week] ?? 0) / 100).rounded())
            let rest = total - pass
            let split: [Int] = zip(startShares, endShares).map { start, end in
                Int((Double(rest) * (start + (end - start) * t)).rounded())
            }
            return [pass] + split + [rest - split.reduce(0, +)]
        }
    }()

    /// The demo's band counts as the stacked series both band charts draw,
    /// named and coloured like `DemoData.complianceBands`.
    static func mscpStackedSeries(range: TrendRange) -> [ChartSeries] {
        DemoData.complianceBands.enumerated().map { item -> ChartSeries in
            let counts = weeklyBandCounts.map { Double($0[safe: item.offset] ?? 0) }
            let visible = points(dates: dates, values: counts, range: range)
            return ChartSeries(
                label: item.element.label,
                color: sRGBColor(hex: item.element.colorHex),
                points: visible.map { (date: $0.date, value: $0.value) })
        }
    }

    /// `Color(hex:)`'s sRGB colour as the CGColor a `ChartSeries` carries.
    private static func sRGBColor(hex: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1)
    }

    static func chartDomain(
        for metric: TrendSeries.Metric, range: TrendRange,
        workspace: String = DemoData.org.profile, scope: FleetScope
    ) -> ClosedRange<Date>? {
        let points = points(for: metric, range: range, workspace: workspace, scope: scope)
        guard let latest = points.last?.date else { return nil }
        let start = startDate(for: range, latest: latest) ?? points.first?.date ?? latest
        return start...latest
    }

    private static func startDate(for range: TrendRange, latest: Date) -> Date? {
        let calendar = Calendar.current
        switch range {
        case .w4:  return calendar.date(byAdding: .weekOfYear, value: -4, to: latest)
        case .w12: return calendar.date(byAdding: .weekOfYear, value: -12, to: latest)
        case .w26: return calendar.date(byAdding: .weekOfYear, value: -26, to: latest)
        case .w52: return calendar.date(byAdding: .weekOfYear, value: -52, to: latest)
        case .all: return nil
        }
    }
}

/// Minimal flow layout for the metric pills row. Uses the `Layout` protocol.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var totalHeight: CGFloat = 0
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        for sv in subviews {
            let s = sv.sizeThatFits(.unspecified)
            if rowWidth + s.width > maxWidth {
                totalHeight += rowHeight + spacing
                rowWidth = 0
                rowHeight = 0
            }
            rowWidth += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
        totalHeight += rowHeight
        return CGSize(width: maxWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for sv in subviews {
            let s = sv.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sv.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}

// MARK: - Chart export content view

/// Chart-only content view used as the body of DashboardChartExport.run.
/// DashboardExportCanvas owns the outer frame, background, title, and footnote.
/// The marks the hero chart and its PNG export share: a dashed "Measured differently" rule on
/// each day the figure's definition changed, and each alert level with the stretches of the
/// line past it shaded. Colours come from the caller, since the export draws on white.
struct TrendStoryMarks: ChartContent {
    let points: [TrendPoint]
    /// `TrendsView.lineSegmentIndices` of `points`, so shading never crosses a break.
    let segments: [Int]
    let changes: [Date]
    /// Indexes of `changes` that carry the label (`TrendsView.labelledDefinitionChanges`).
    let labelled: Set<Int>
    let alertLevels: [AlertLevel]
    let unit: String
    /// `charts.story` guided and above: shade past each level; plain keeps only the level.
    let shadesAlerts: Bool
    let label: String
    let ruleColour: Color
    let textColour: Color
    /// The label above the plot on screen; inside it, beside the rule's top, in the export,
    /// whose plot is clipped to its rounded frame.
    var labelsInsidePlot = false

    var body: some ChartContent {
        ForEach(Array(changes.enumerated()), id: \.element) { index, date in
            RuleMark(x: .value("Measured differently", date))
                .foregroundStyle(ruleColour)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: labelsInsidePlot ? .trailing : .top,
                            alignment: labelsInsidePlot ? .top : .leading, spacing: 2,
                            overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                    if labelled.contains(index) {
                        Text("Measured differently")
                            .font(.caption2)
                            .foregroundStyle(textColour)
                    }
                }
                .accessibilityLabel(L(
                    "\(label) is measured differently from \(date.formatted(date: .abbreviated, time: .omitted))"))
        }
        // The organization's own alert levels. No `alerts:` rule, no line.
        ForEach(Array(alertLevels.enumerated()), id: \.offset) { levelIndex, level in
            RuleMark(y: .value("Alert level", level.threshold))
                .foregroundStyle(Theme.Colors.warn)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
                // Named in the facts row above the chart, where it cannot sit on the line.
                .accessibilityLabel(TrendsView.alertLevelText(level, unit: unit))
            let runs = shadesAlerts
                ? TrendsView.shortfallRuns(points, segments: segments,
                                           threshold: level.threshold, below: level.isBelow)
                : []
            ForEach(Array(runs.enumerated()), id: \.offset) { runIndex, run in
                ForEach(run, id: \.date) { point in
                    AreaMark(x: .value("Date", point.date),
                             yStart: .value(label, level.threshold),
                             yEnd: .value(label, point.value),
                             series: .value("Segment",
                                            10_000 + levelIndex * 1_000 + runIndex))
                        .foregroundStyle(Theme.Colors.warn.opacity(0.2))
                        .interpolationMethod(.linear)
                }
            }
        }
    }
}

/// The line's name at its last point (`charts.story` guided and above), as Patch velocity names
/// its titles: an unseen point with the name as a trailing annotation. The chart's x scale
/// leaves `padding(for:)` to the right of the line for it. The hero and its PNG export share it.
struct TrendLineEndLabel: ChartContent {
    let date: Date
    let value: Double
    let text: String
    let colour: Color

    /// The longest the name runs before it is cut with an ellipsis.
    static let maxWidth: CGFloat = 140
    /// From the point's centre, not the dot's edge: the mark is zero-size, so this clears the
    /// dot (radius 3 to 6 pt) and the high marker with air to spare.
    static let gap: CGFloat = 12

    /// How wide the name draws: `caption2` is 10 pt, and Helvetica measures a little narrower
    /// than the system font, so the estimate is padded.
    static func width(for text: String) -> CGFloat {
        min(maxWidth, (ChartRenderer.textWidth(text, fontSize: 10) * 1.1).rounded(.up) + 2)
    }

    /// What the plot gives up on its right for the name and the gap before it.
    static func padding(for text: String) -> CGFloat { width(for: text) + gap }

    /// A value of 0 or 100 is on the plot's edge, which clips: fit the name into the plot
    /// vertically, so it sits a little off its point there instead of half cut. Patch velocity's
    /// own end labels use it too.
    static var overflow: AnnotationOverflowResolution {
        .init(x: .automatic, y: .fit(to: .plot))
    }

    var body: some ChartContent {
        PointMark(x: .value("Date", date), y: .value(text, value))
            .symbolSize(0)
            .annotation(position: .trailing, alignment: .leading, spacing: Self.gap,
                        overflowResolution: Self.overflow) {
                Text(text)
                    .font(.caption2)
                    .foregroundStyle(colour)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: Self.width(for: text), alignment: .leading)
            }
            // The chart's own description already names the line.
            .accessibilityHidden(true)
    }
}

struct ChartExportView: View {
    @Environment(\.percentFormat) private var percentFormat
    let trendPoints: [TrendPoint]
    let metric: TrendSeries.Metric
    let domain: ClosedRange<Date>?
    /// The metric's name as the screen shows it (configured benchmark, agent).
    let axisLabel: String
    /// The hero's definition changes and alert levels, drawn the same way.
    let definitionChanges: [Date]
    /// The first point after each run of summaries without the figure: splits the line only.
    var gapBreaks: [Date] = []
    let alertLevels: [AlertLevel]
    let shadesAlerts: Bool
    /// `charts.story` guided and above: the line is named at its end.
    var labelsLineEnd = false

    private struct ExportPoint: Identifiable {
        let index: Int
        let date: Date
        let value: Double
        var id: Int { index }
    }

    private var points: [ExportPoint] {
        trendPoints.enumerated().map { idx, pt in ExportPoint(index: idx, date: pt.date, value: pt.value) }
    }

    /// The segment each point belongs to; a gap break splits the line like a definition change.
    static func segments(
        _ dates: [Date], definitionChanges: [Date], gapBreaks: [Date]
    ) -> [Int] {
        TrendsView.lineSegmentIndices(dates, breaks: definitionChanges + gapBreaks)
    }

    private var isPercentMetric: Bool { metric.unit == "%" }
    private var endPadding: CGFloat {
        labelsLineEnd ? 12 + TrendLineEndLabel.padding(for: axisLabel) : 12
    }
    private var lastPoint: ExportPoint? { points.last }
    private var values: [Double] { points.map(\.value) }
    private var maxValue: Double { values.max() ?? 0 }

    private var yDomain: ClosedRange<Date> {
        domain ?? (Date().addingTimeInterval(-26*7*24*3600)...Date())
    }

    private var yValueDomain: ClosedRange<Double> {
        guard !values.isEmpty else { return 0...100 }
        if isPercentMetric { return TrendsView.percentAxisDomain }
        return 0...countScale.top
    }

    /// A count's axis in whole-number steps, as the workbook's charts draw it; automatic ticks
    /// put halves on a short axis and printed them rounded (2, 2, 1, 1, 0).
    private var countScale: ChartRenderer.AxisScale {
        // An alert level above every value still has to be on the chart.
        let top = max(maxValue, alertLevels.map(\.threshold).max() ?? 0)
        return ChartRenderer.axisScale(maxValue: top, kind: .count)
    }

    private var yTicks: [Double] {
        isPercentMetric ? TrendsView.percentTicks(for: TrendsView.percentAxisDomain)
            : countScale.ticks
    }

    private var tickDates: [Date] {
        guard !points.isEmpty else { return [] }
        let dates = points.map(\.date)
        if dates.count <= 5 { return dates }
        let last = dates.count - 1
        let indices = [0, last / 4, last / 2, (last * 3) / 4, last]
        return Array(Set(indices)).sorted().map { dates[$0] }
    }

    var body: some View {
        // Each segment is its own series, so the line breaks at a gap or a changed definition.
        let segments = Self.segments(
            points.map(\.date), definitionChanges: definitionChanges, gapBreaks: gapBreaks)
        Chart {
            TrendStoryMarks(
                points: trendPoints, segments: segments, changes: definitionChanges,
                labelled: TrendsView.labelledDefinitionChanges(definitionChanges, domain: domain),
                alertLevels: alertLevels, unit: metric.unit, shadesAlerts: shadesAlerts,
                label: axisLabel, ruleColour: Theme.Chart.textSecondary,
                textColour: Theme.Chart.textSecondary, labelsInsidePlot: true)
            ForEach(points) { point in
                let segment = segments[safe: point.index] ?? 0
                AreaMark(
                    x: .value("Date", point.date),
                    y: .value(axisLabel, point.value),
                    series: .value("Segment", segment)
                )
                .foregroundStyle(LinearGradient(
                    colors: [Color(hex: metric.colorHex).opacity(0.12),
                             Color(hex: metric.colorHex).opacity(0.0)],
                    startPoint: .top, endPoint: .bottom
                ))
                .interpolationMethod(.linear)

                LineMark(
                    x: .value("Date", point.date),
                    y: .value(axisLabel, point.value),
                    series: .value("Segment", segment)
                )
                .foregroundStyle(Color(hex: metric.colorHex))
                .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.linear)
                .filledSymbol(.circle, color: Color(hex: metric.colorHex),
                              area: point.index == points.indices.last ? 82 : 46)
            }

            if let lastPoint {
                RuleMark(x: .value("Latest", lastPoint.date))
                    .foregroundStyle(Theme.Chart.gridLines.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 5]))

                PointMark(
                    x: .value("Latest", lastPoint.date),
                    y: .value(axisLabel, lastPoint.value)
                )
                .foregroundStyle(Color(hex: metric.colorHex))
                .symbolSize(130)
                // Fitted to the plot, which is clipped to its rounded frame.
                .annotation(position: .top, alignment: .trailing, spacing: 8,
                            overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                    Text(newestLabel)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.Chart.textPrimary)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .stroke(Color(hex: metric.colorHex), lineWidth: 1))
                }

                if labelsLineEnd {
                    TrendLineEndLabel(date: lastPoint.date, value: lastPoint.value,
                                      text: axisLabel, colour: Theme.Chart.textPrimary)
                }
            }
        }
        // Inset so the first and last points are not cut in half by the clipped plot; the end
        // label sits inside it, to the right of the last point.
        .chartXScale(domain: yDomain,
                     range: .plotDimension(startPadding: 12, endPadding: endPadding))
        .chartYScale(domain: yValueDomain)
        .chartXAxis {
            AxisMarks(values: tickDates) { value in
                AxisGridLine().foregroundStyle(Theme.Chart.borders)
                AxisTick().foregroundStyle(Theme.Chart.gridLines)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(IssuesBlockText.day(date, yearUnlessCurrent: true))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.Chart.textSecondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine().foregroundStyle(Theme.Chart.borders)
                AxisTick().foregroundStyle(Theme.Chart.gridLines)
                AxisValueLabel {
                    if let y = value.as(Double.self) {
                        Text(formatAxisValue(y))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.Chart.textSecondary)
                    }
                }
            }
        }
        .chartXAxisLabel(L("Snapshot date"), position: .bottom, alignment: .center)
        .chartYAxisLabel(axisLabel, position: .leading, alignment: .center)
        .chartPlotStyle { plotArea in
            plotArea.background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.Chart.borders, lineWidth: 1))
        }
        .accessibilityHidden(true)
    }

    /// The newest point as the hero prints it, in the workspace's percent format; a count
    /// carries no unit here, as before.
    private var newestLabel: String {
        trendPoints.last.map {
            TrendsView.pointValueText(
                $0, format: percentFormat, unit: isPercentMetric ? "%" : "", groupsCounts: true)
        } ?? ""
    }

    private func formatAxisValue(_ value: Double) -> String {
        isPercentMetric
            ? PercentFormat.whole.text(value.rounded())
            : ExportText.count(Int(value.rounded()))
    }
}

/// The Trends screen's AI card, in a view of its own: a chart hover redraws the screen, and
/// with nothing here changed SwiftUI does not run this body again, so the input is not
/// rebuilt; `AIInsightCard` builds it only while the card shows. Live profiles only, so the
/// points are the store's.
struct TrendsAIInsightCard: View {
    let trendStore: TrendStore
    let benchmarkLabel: String?
    let edrAgentName: String?
    let staleDays: Int
    let metrics: [TrendSeries.Metric]
    /// Every configured agent name, which numbers the look-alike ones.
    let agentNames: [String]

    var body: some View {
        AIInsightCard(
            title: L("AI Trend Insight"),
            idleText: L("Summarize how these metrics moved over the selected range using on-device intelligence."),
            provenanceText: L("AI-generated from the snapshots in this range — verify against the chart above.")
        ) {
            // `trends` leaves out the band metric and any metric with fewer than two
            // points, which is what the screen's picker hides on a live profile; a metric
            // whose definition changed in range is read from that change on.
            Localization.english { FleetInsightInput.trends(
                metrics: metrics,
                points: { trendStore.comparablePoints(metric: $0) },
                label: { $0.displayLabel(
                    benchmarkLabel: benchmarkLabel, edrAgentName: edrAgentName,
                    complianceIsProxy: trendStore.latestComplianceIsProxy,
                    staleDays: staleDays, agentNames: agentNames) }) }
        }
    }
}

/// The step and label format of the trend charts' X axis. A tick lands once per month on the
/// long ranges, because a 28-day step put two ticks in one month and two labels read
/// "Jun 26"; the year is four digits because "Jun 26" also reads as the 26th of June.
enum TrendAxis {
    /// Room kept after the last x position for its centred date label: half of "Dec 14" in the
    /// caption monospaced font is about 20 pt, and a label wider than the room left is cut to
    /// "Dec…". A chart whose last tick can sit on its last point sets its plot range with this.
    static let endLabelPadding: CGFloat = 30

    /// The calendar step between labels, holding about 6 to 13 labels however wide the range
    /// is. Nil for `.all`, whose spacing Charts chooses.
    static func step(for range: TrendRange) -> (component: Calendar.Component, count: Int)? {
        switch range {
        case .w4:  (.day, 7)
        case .w12: (.day, 14)
        case .w26: (.month, 1)
        case .w52: (.month, 2)
        case .all: nil
        }
    }

    /// The interior step dates: each `step` from the first whole day (or month) in `domain`, less
    /// any within `edge` of either end. A centred label that close to an end would run past the
    /// plot and be cut ("Dec 20…" for a domain ending a few days into December); the ends get
    /// their own anchored labels in `labelledTicks`.
    static func ticks(
        in domain: ClosedRange<Date>, step: (component: Calendar.Component, count: Int),
        edge: Double = 0.06, calendar: Calendar = .current
    ) -> [Date] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        guard span > 0, step.count > 0 else { return [] }
        let unit: Calendar.Component = step.component == .month ? .month : .day
        guard var tick = calendar.dateInterval(of: unit, for: domain.lowerBound)?.start
        else { return [] }
        if tick < domain.lowerBound,
           let next = calendar.date(byAdding: unit, value: 1, to: tick) { tick = next }
        let margin = span * edge
        var ticks: [Date] = []
        while tick <= domain.upperBound {
            let fromStart = tick.timeIntervalSince(domain.lowerBound)
            if fromStart >= margin, span - fromStart >= margin { ticks.append(tick) }
            guard let next = calendar.date(byAdding: step.component, value: step.count, to: tick)
            else { break }
            tick = next
        }
        return ticks
    }

    /// The share of the domain kept clear on each side of an end label. An end label is about
    /// 55 pt wide at its widest ("Mar 2026") and an interior one is centred, so the nearest
    /// interior tick needs about 70 pt to the end; 15% of the narrowest plot (about 480 pt).
    static let endLabelClearance = 0.15

    /// The step and format a range labels with. `.all` has no fixed step, so one is chosen from
    /// the span: every 14 days up to about four months ("Mar 28"), else a whole number of months,
    /// about five labels in all ("Mar 2026").
    static func labelStyle(
        for range: TrendRange, in domain: ClosedRange<Date>
    ) -> (step: (component: Calendar.Component, count: Int), format: Date.FormatStyle) {
        if let step = step(for: range), let format = dateFormat(for: range) {
            return (step, format)
        }
        let days = domain.upperBound.timeIntervalSince(domain.lowerBound) / 86_400
        if days <= 120 { return ((.day, 14), .dateTime.month(.abbreviated).day()) }
        let months = max(1, Int((days / 30.4 / 5).rounded(.up)))
        return ((.month, months), .dateTime.month(.abbreviated).year())
    }

    /// Every date the axis labels: the domain's first and last date, then the interior steps that
    /// keep `endLabelClearance` from both. One date for a one-snapshot domain. A month label is
    /// wider than 15% of a 26-week domain's days, so the 1st of the end's month can clear the end
    /// and still print the same "Oct 2026"; an interior step whose label repeats an end's is left
    /// out.
    static func labelledTicks(
        in domain: ClosedRange<Date>, step: (component: Calendar.Component, count: Int),
        format: Date.FormatStyle, calendar: Calendar = .current
    ) -> [Date] {
        guard domain.lowerBound < domain.upperBound else { return [domain.lowerBound] }
        let endLabels = Set([domain.lowerBound, domain.upperBound].map { $0.formatted(format) })
        let interior = ticks(in: domain, step: step, edge: endLabelClearance, calendar: calendar)
            .filter { !endLabels.contains($0.formatted(format)) }
        return [domain.lowerBound] + interior + [domain.upperBound]
    }

    /// "Apr 1" while a label is a day, "Apr 2026" once it is a month; nil for `.all`, where the
    /// default label follows whatever step Charts picks (a fixed one printed "2026" at every
    /// tick).
    static func dateFormat(for range: TrendRange) -> Date.FormatStyle? {
        switch range {
        case .w4, .w12: .dateTime.month(.abbreviated).day()
        case .w26, .w52: .dateTime.month(.abbreviated).year()
        case .all: nil
        }
    }
}

struct TrendsLoadKey: Equatable {
    let profile: String
    let demoMode: Bool
    let reloads: Int
}

/// Owns the hero chart's hover selection so a mouse move re-evaluates the card, not the screen.
struct HeroSelectionHost<Key: Equatable, Content: View>: View {
    let resetOn: Key
    let content: (Binding<Date?>) -> Content
    @State private var selectedDate: Date?

    init(resetOn: Key, @ViewBuilder content: @escaping (Binding<Date?>) -> Content) {
        self.resetOn = resetOn
        self.content = content
    }

    var body: some View {
        content($selectedDate)
            .onChange(of: resetOn) { _, _ in selectedDate = nil }
    }
}

/// The archive card's bars: the range's snapshots in at most `TrendsView.archiveMaxBars` of
/// them, the newest marked. Close-set past 30 bars so 60 of them still leave each some width.
struct TrendsArchiveBars: View {
    let points: [TrendPoint]
    let unit: String

    var body: some View {
        let bars = TrendsView.archiveBuckets(points)
        let top = max(bars.map(\.value).max() ?? 1, 1)
        HStack(spacing: bars.count > 30 ? 2 : 4) {
            ForEach(Array(bars.enumerated()), id: \.offset) { idx, bar in
                TrendsArchiveBar(
                    date: bar.date, point: bar,
                    height: 4 + (bar.value / top) * 36,
                    isLatest: idx == bars.count - 1, unit: unit)
            }
        }
    }
}

/// Single archive timeline bar with hover tooltip and (for `isLatest`) a pulsing dot. The hover
/// is this bar's own state, so moving the pointer redraws one bar, not the whole Trends page.
struct TrendsArchiveBar: View {
    let date: Date
    /// Drawn at `height`; its text is the point's printed value.
    let point: TrendPoint
    let height: CGFloat
    let isLatest: Bool
    let unit: String
    @State private var isHovered = false

    var body: some View {
        Rectangle()
            .fill(isLatest ? Theme.Colors.gold : Theme.Colors.tealBright)
            .opacity(isLatest ? 1 : 0.6)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) {
                if isLatest {
                    LayerPulse(spec: .init(
                        circle: true, color: Theme.Colors.goldBright, fromOpacity: 0.9,
                        toOpacity: 0, toScale: 1.4, duration: 1.0, autoreverses: false))
                        .frame(width: 6, height: 6)
                        .offset(y: -3)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if isHovered {
                    Text(tooltip)
                        .font(Theme.Fonts.mono(10))
                        .foregroundStyle(Theme.Colors.fg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            Theme.Colors.winBG2,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
                        )
                        .fixedSize()
                        .offset(y: -28)
                        .zIndex(1)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onHover { isHovered = $0 }
            .accessibilityLabel(label)
            // A taller neighbour to the right would otherwise paint over this bar's tooltip.
            .zIndex(isHovered ? 1 : 0)
    }

    private var valueText: String {
        TrendsView.pointValueText(point, format: .whole, unit: unit)
    }

    private var tooltip: String {
        let dateStr = IssuesBlockText.day(date, yearUnlessCurrent: true)
        return "\(dateStr) · \(valueText)"
    }

    private var label: String {
        let dateStr = SummaryJSONParser.dateFormatter.string(from: date)
        let valueStr = valueText
        return isLatest
            ? L("\(dateStr): \(valueStr), latest snapshot")
            : "\(dateStr): \(valueStr)"
    }
}

/// One fact the chart story states beside the chart, with the shape that marks it in the plot.
struct TrendStoryFact: Hashable {
    enum Shape: Hashable { case dashedLine, triangle, square, segment, gap }
    var shape: Shape?
    var text: String
    var tone: Color = Theme.Colors.fg2
}

/// The story's facts as a wrapping row of small labelled shapes.
struct TrendStoryFactsRow: View {
    let facts: [TrendStoryFact]

    var body: some View {
        FlowLayout(spacing: 14) {
            ForEach(facts, id: \.self) { fact in
                HStack(spacing: 6) {
                    if let shape = fact.shape { swatch(shape, tone: fact.tone) }
                    Text(fact.text)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(fact.tone)
                }
            }
        }
    }

    @ViewBuilder
    private func swatch(_ shape: TrendStoryFact.Shape, tone: Color) -> some View {
        switch shape {
        case .dashedLine:
            Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 16, y: 4)) }
                .stroke(tone, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .frame(width: 16, height: 8)
                .accessibilityHidden(true)
        case .triangle: symbol("triangle.fill")
        case .square: symbol("square.fill")
        case .gap:
            HStack(spacing: 5) {
                Capsule().frame(width: 5, height: 2)
                Capsule().frame(width: 5, height: 2)
            }
            .foregroundStyle(Theme.Colors.fg2)
            .frame(width: 16, height: 8)
            .accessibilityHidden(true)
        case .segment:
            Capsule().fill(Theme.Colors.fg.opacity(0.35))
                .frame(width: 16, height: 6)
                .accessibilityHidden(true)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 8))
            .foregroundStyle(Theme.Colors.fg)
            .accessibilityHidden(true)
    }
}

