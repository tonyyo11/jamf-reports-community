import SwiftUI
import Charts

extension TrendsView {
    /// `charts.story: annotated`: the line's high and low and its largest move between two
    /// joined points. nil below that level, for the band chart and for a flat line.
    var storyHighlights: TrendHighlights? {
        guard workspaceStore.chartStory.annotates, metric != .mscpBandTrend else { return nil }
        let segments = Self.lineSegmentIndices(trendPoints.map(\.date), breaks: definitionChanges)
        return TrendHighlights.compute(
            trendPoints.map { TrendHighlights.Point(date: $0.date, value: $0.value) },
            segments: segments)
    }

    /// Shapes only: the words are in the facts row above the chart (`storyFacts`), where they
    /// cannot collide on a flat line. Each shape matches its fact's swatch.
    @ChartContentBuilder
    func highlightMarks(label: String) -> some ChartContent {
        if let highlights = storyHighlights {
            // The line's own colour would hide them on its dots.
            let colour = Theme.Colors.fg
            PointMark(x: .value("Date", highlights.high.date), y: .value(label, highlights.high.value))
                .symbol(.triangle).symbolSize(110).foregroundStyle(colour)
                .accessibilityLabel(L("High"))
            PointMark(x: .value("Date", highlights.low.date), y: .value(label, highlights.low.value))
                .symbol(.square).symbolSize(90).foregroundStyle(colour)
                .accessibilityLabel(L("Low"))
            // A move, so the stretch of line it ran along, not a point that could cover the high.
            if let change = highlights.largestChange {
                ForEach([change.from, change.to], id: \.date) { point in
                    LineMark(x: .value("Date", point.date), y: .value(label, point.value),
                             series: .value("Segment", 90_000))
                        .foregroundStyle(colour.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 7, lineCap: .round))
                        .accessibilityLabel(L("Largest change"))
                }
            }
        }
    }

    /// Gaps the facts row names one by one; earlier ones are counted.
    nonisolated static let maxGapFacts = 2

    /// The facts the story adds, in one row above the chart: each alert level (and, from
    /// guided, how many snapshots fell past it), then at annotated the high, low, largest change
    /// and average with their dates.
    var storyFacts: [TrendStoryFact] {
        guard metric != .mscpBandTrend else { return [] }
        let unit = metric.unit
        func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
        var facts = alertLevels.map { level in
            var text = Self.alertLevelText(level, unit: unit)
            if workspaceStore.chartStory.tellsTakeaway, !trendPoints.isEmpty {
                let past = TrendHighlights.countPast(trendPoints.map(\.value),
                                                     threshold: level.threshold, below: level.isBelow)
                text += " · " + (level.isBelow
                    ? L("below it on \(past) of \(trendPoints.count) snapshots")
                    : L("above it on \(past) of \(trendPoints.count) snapshots"))
            }
            return TrendStoryFact(shape: .dashedLine, text: text, tone: Theme.Colors.warn)
        }
        // An unexplained break in the line reads as a change in the fleet or the measurement.
        let gaps = Self.lineGaps(trendPoints.map(\.date))
        for gap in gaps.suffix(Self.maxGapFacts) {
            facts.append(TrendStoryFact(shape: .gap, text: L("No snapshots between \(day(gap.from)) and \(day(gap.to))")))
        }
        if gaps.count > Self.maxGapFacts {
            let more = gaps.count - Self.maxGapFacts
            facts.append(TrendStoryFact(shape: nil, text: more == 1
                ? L("\(more) earlier gap") : L("\(more) earlier gaps")))
        }
        if let h = storyHighlights {
            facts.append(TrendStoryFact(shape: .triangle, text: L("High \(Self.metricValueText(h.high.value, unit: unit)), \(day(h.high.date))")))
            facts.append(TrendStoryFact(shape: .square, text: L("Low \(Self.metricValueText(h.low.value, unit: unit)), \(day(h.low.date))")))
            if let change = h.largestChange {
                let size = TrendChange(metric: metric, first: change.from.value, last: change.to.value,
                                       format: percentFormat).pillText
                facts.append(TrendStoryFact(shape: .segment, text: L("Largest change \(size), \(day(change.from.date)) to \(day(change.to.date))")))
            }
            if let avg = Self.valueStats(values)?.avg {
                facts.append(TrendStoryFact(shape: nil, text: L("Average \(Self.metricValueText(avg, unit: unit))")))
            }
        }
        return facts
    }

    /// Under the Security Score chart when its inputs changed inside the visible range.
    @ViewBuilder
    var scoreDefinitionCaption: some View {
        if metric == .securityScore, !workspaceStore.demoMode,
           let note = trendStore.securityScoreDefinitionNote(
               edrAgentName: workspaceStore.edrAgentName) {
            Text(note)
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
        } else if metric.isDeployment, let note = trendStore.deploymentLevelsNote(metric: metric) {
            Text(note)
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
        } else if let changed = definitionChanges.last {
            let day = changed.formatted(.dateTime.month(.abbreviated).day())
            let reason = (workspaceStore.demoMode ? nil : trendStore.definitionChangeReason(metric: metric))
                .map { L("From \(day): \($0)") }
            Text([reason, L("The dashed line marks where this figure started being measured differently. The line is not joined across it, and changes compare only days measured the same way.")]
                .compactMap { $0 }.joined(separator: " "))
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The band scale is applied to every metric, so Charts would list its domain (the band
    /// fallback "Band") under single-line charts. Only the band chart gets a legend.
    var heroLegendVisibility: Visibility {
        metric == .mscpBandTrend ? .automatic : .hidden
    }

    /// Band legend for the live stacked-area chart.
    var liveBandsLegend: some View {
        let series = trendStore.mscpStackedSeries()
        return HStack(spacing: 14) {
            ForEach(series, id: \.label) { s in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(cgColor: s.color))
                        .frame(width: 10, height: 10)
                    Text(s.label).font(.caption).foregroundStyle(Theme.Colors.fg2)
                }
            }
        }
    }

    /// Footnote shown only when `liveBandsChart` has at least one salvaged
    /// (truncated-snapshot) day — explains the ⚠ marker without requiring the
    /// user to hover/inspect the chart.
    var salvagedDataCaption: some View {
        Text("⚠ marked days recovered from truncated snapshots — counts may be low")
            .font(.caption2)
            .foregroundStyle(Theme.Colors.warn)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Rectangle().fill(color).frame(width: 14, height: 2)
            Text(label).font(.caption).foregroundStyle(Theme.Colors.fg2)
        }
    }

    var stackedBandsChart: some View {
        // Demo data only: the weekly band counts the hero chart stacks, as
        // bars. Live mode draws `liveBandsChart` from the store instead.
        let bands = TrendDemoSeries.mscpStackedSeries(range: range)
        let dateLabels: [String] = (bands.first?.points ?? []).map {
            SummaryJSONParser.dateFormatter.string(from: $0.date)
        }

        return Group {
            if let domain = chartDomain {
                Chart {
                    ForEach(bands, id: \.label) { band in
                        ForEach(Array(band.points.enumerated()), id: \.offset) { _, point in
                            BarMark(
                                x: .value("Date", point.date),
                                y: .value("Devices", point.value),
                                stacking: .standard
                            )
                            .foregroundStyle(Color(cgColor: band.color))
                        }
                    }
                }
                .chartXScale(domain: domain)
                .chartXAxis {
                    trendXAxisMarks(for: range)
                }
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .frame(height: 200)
                .accessibilityLabel(Self.complianceTrendChartLabel)
                .accessibilityChartDescriptor(StackedBarChartDescriptor(
                    title: L("Compliance Distribution Over Time"),
                    dateLabels: dateLabels,
                    bands: bands.map { band in
                        StackedBarChartDescriptor.Band(
                            name: band.label,
                            dateLabels: dateLabels,
                            values: band.points.map { Int($0.value.rounded()) }
                        )
                    }
                ))
            } else {
                ProgressView().frame(height: 200)
                    .accessibilityLabel("Loading compliance distribution")
            }
        }
    }

    var multilineComparisonChart: some View {
        Group {
            if let domain = chartDomain {
                Chart {
                    ForEach(Array(drawnComparedLines.enumerated()), id: \.element) { index, metric in
                        let changes = workspaceStore.demoMode
                            ? [] : trendStore.definitionChangeDates(metric: metric)
                        let parts = Self.segments(points(for: metric), at: changes)
                        ForEach(Array(parts.enumerated()), id: \.offset) { part, segment in
                            series(comparedName(metric), id: "\(index)-\(part)",
                                   color: comparedColor(position: index),
                                   symbol: Self.comparedSymbols[index % Self.comparedSymbols.count],
                                   points: segment)
                        }
                    }
                }
                .chartXScale(domain: domain)
                .chartYScale(domain: 0...100)
                .chartXAxis {
                    trendXAxisMarks(for: range)
                }
                .chartYAxis {
                    AxisMarks(position: .leading) {
                        AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                        AxisValueLabel().font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 200)
                .accessibilityLabel(
                    Self.comparisonChartLabel(drawnComparedLines.map(comparedName)))
                .accessibilityChartDescriptor(MultiLineChartDescriptor(
                    title: L("Security Posture Comparison"),
                    seriesList: drawnComparedLines.map { metric in
                        .init(name: comparedName(metric),
                              dates: points(for: metric).map(\.date),
                              values: points(for: metric).map(\.value))
                    },
                    percentFormat: percentFormat
                ))
                .overlay {
                    if drawnComparedLines.isEmpty {
                        Text("No snapshots in this range for the chosen figures")
                            .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
            } else {
                ProgressView().frame(height: 200)
                    .accessibilityLabel("Loading the comparison chart")
            }
        }
    }

    /// A pill's VoiceOver label; a metric with no points says so rather than "+0 pp change",
    /// matching the dash the pill shows. A metric with no good direction says "up" or "down".
    nonisolated static func metricPillAccessibilityLabel(
        label: String,
        metric: TrendSeries.Metric,
        series: [Double],
        format: PercentFormat
    ) -> String {
        guard let change = trendChange(metric: metric, series: series, format: format) else {
            return series.isEmpty
                ? L("\(label), no snapshots in range") : L("\(label), not comparable")
        }
        if change.direction == .flat { return L("\(label), unchanged") }
        let direction = switch (change.verdict, change.direction) {
        case (.better, _): "improving"
        case (.worse, _): "declining"
        case (.neutral, .up): "up"
        case (.neutral, _): "down"
        }
        return L("\(label), \(direction), \(change.pillText) change")
    }

    /// Shared X-axis marks for all three trend charts. The step and label format come from
    /// `TrendAxis`; `.all` defers to Swift Charts' automatic spacing and its own label format,
    /// since the visible span depends on how much history exists.
    @AxisContentBuilder
    func trendXAxisMarks(for range: TrendRange) -> some AxisContent {
        // WCAG 1.4.4: .caption.monospaced() is a Dynamic Type style; scales with text size.
        if let step = TrendAxis.step(for: range), let format = TrendAxis.dateFormat(for: range) {
            AxisMarks(values: .stride(by: step.component, count: step.count)) { _ in
                AxisValueLabel(format: format)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        } else {
            AxisMarks(values: .automatic(desiredCount: 8)) { _ in
                AxisValueLabel()
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    @ChartContentBuilder
    func series(
        _ name: String, id: String, color: Color, symbol: BasicChartSymbolShape,
        points: [TrendPoint]
    ) -> some ChartContent {
        ForEach(Array(points.enumerated()), id: \.offset) { _, point in
            LineMark(
                x: .value("Date", point.date),
                y: .value(name, point.value),
                series: .value("Series", id)
            )
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.linear)
            .filledSymbol(symbol, color: color, area: 28)
        }
    }
}
