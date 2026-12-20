import SwiftUI
import Charts

extension TrendsView {
    /// Gaps the facts row names one by one; earlier ones are counted.
    nonisolated static let maxGapFacts = 2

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
                .chartXScale(
                    domain: domain,
                    range: .plotDimension(endPadding: TrendAxis.endLabelPadding))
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
                              values: points(for: metric).map(\.printedValue))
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
        // A whole sentence per direction: the direction is a word to translate, and a translation
        // may need to inflect it or move it, which a word inside a shared sentence cannot.
        switch (change.verdict, change.direction) {
        case (.better, _): return L("\(label), improving, \(change.pillText) change")
        case (.worse, _): return L("\(label), declining, \(change.pillText) change")
        case (.neutral, .up): return L("\(label), up, \(change.pillText) change")
        case (.neutral, _): return L("\(label), down, \(change.pillText) change")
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
