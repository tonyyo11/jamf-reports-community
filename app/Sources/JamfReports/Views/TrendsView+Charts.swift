import SwiftUI
import Charts

extension TrendsView {
    /// Gaps the facts row names one by one; earlier ones are counted.
    nonisolated static let maxGapFacts = 2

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
            if let domain = heroDomain {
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
                    TrendsHeroChart.trendXAxisMarks(for: range, domain: domain, contrast: contrast)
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
            if let domain = heroDomain {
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
                    TrendsHeroChart.trendXAxisMarks(for: range, domain: domain, contrast: contrast)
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
