import SwiftUI

/// Every value the Trends hero chart, its PNG export and the comparison charts read, computed
/// once from a store (or the demo series) so the chart can be drawn from any store.
struct TrendsHeroModel {
    let metric: TrendSeries.Metric
    let range: TrendRange
    let label: String
    let points: [TrendPoint]
    /// Days in range where the figure's definition changed; none in demo mode.
    let definitionChanges: [Date]
    let domain: ClosedRange<Date>?
    let yDomain: ClosedRange<Double>
    /// What the chart's y scale spans: `yDomain`, with a floor of 0 dropped 2% of the span below
    /// it so points on the baseline do not sit on the date labels. Ticks and the area floor stay
    /// on `yDomain`.
    var plotDomain: ClosedRange<Double> {
        guard yDomain.lowerBound == 0 else { return yDomain }
        return -(yDomain.upperBound * 0.02)...yDomain.upperBound
    }
    /// The percentage axis's ticks: quarters on 0–100, else steps that fit the fitted span.
    let percentTicks: [Double]
    /// A count axis's whole-number ticks.
    let countTicks: [Double]
    /// The workspace's `alerts:` levels on the shown figure; none in demo mode.
    let alertLevels: [AlertLevel]
    let shadesAlerts: Bool
    /// The points Min · Max · Avg reads: the newest run measured one way (all of them when the
    /// figure's definition did not change in range).
    let statsRun: [TrendPoint]
    /// The newest summary's figure; nil when that summary did not measure the metric, since
    /// the line's last point is then an older day (`TrendStore.currentPoints`).
    let currentValue: Double?
    let delta: Double
    let takeawayText: String?
    let facts: [TrendStoryFact]
    let highlights: TrendHighlights?
    let definitionCaption: String?
    let change: TrendChange?
    let changeText: String
    let rangeBadgeText: String
    let legendVisibility: Visibility
    let bandScale: (labels: [String], colors: [Color])
    let bandSeries: [ChartSeries]
    /// Band days recovered from a truncated ea-results file, at the top of their stack, so a
    /// partial-fleet day is never read as fleet change. Empty in demo mode and off the band metric.
    let salvageMarkers: [SalvageMarker]
    let percentFormat: PercentFormat
    /// `TrendsView.lineSegmentIndices` of the points, broken at the definition changes.
    let segments: [Int]
    /// The definition changes that carry a label (`TrendsView.labelledDefinitionChanges`).
    let labelledChanges: Set<Int>

    var values: [Double] { points.map(\.value) }
    var dates: [Date] { points.map(\.date) }

    var currentValueText: String { TrendsView.metricValueText(currentValue, unit: metric.unit) }

    func nearestPoint(to date: Date?) -> TrendPoint? {
        guard let date else { return nil }
        return points.min {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        }
    }

    /// Nil when the metric has no points in range.
    func displayValue(_ selected: TrendPoint?) -> Double? {
        selected?.value ?? currentValue
    }

    func displayDate(_ selected: TrendPoint?) -> String {
        let d = selected?.date ?? points.last?.date ?? Date()
        return IssuesBlockText.day(d, yearUnlessCurrent: true)
    }

    /// With `demoProfile` set, the demo series for that workspace; otherwise `store`'s.
    @MainActor
    static func make(
        store: TrendStore, metric: TrendSeries.Metric, range: TrendRange, story: ChartStory,
        labels: MetricLabelInputs, alertLevels: [AlertLevel], demoProfile: String?,
        percentFormat: PercentFormat
    ) -> TrendsHeroModel {
        let demo = demoProfile != nil
        let points = points(store: store, metric: metric, range: range, demoProfile: demoProfile)
        let values = points.map(\.value)
        let levels = demo ? [] : alertLevels.filter { $0.metric == metric }
        let changes = demo ? [] : store.definitionChangeDates(metric: metric)
        let domain = domain(store: store, metric: metric, range: range, demoProfile: demoProfile)
        let statsRun = demo ? points : store.comparablePoints(metric: metric)
        let label = metric.displayLabel(labels)
        let bandSeries = bandSeries(store: store, range: range, demo: demo)
        // The band chart draws `bandSeries`, so its tallest stack has to fit as well.
        let stackTops = metric == .mscpBandTrend ? [TrendsView.stackTop(bandSeries)] : []
        let yDomain = yDomain(
            metric: metric, values: values + levels.map(\.threshold) + stackTops, story: story)
        let changeValues = changeSeries(for: metric, values, store: store, demoMode: demo)
        let segments = TrendsView.lineSegmentIndices(points.map(\.date), breaks: changes)
        let highlights = story.annotates && metric != .mscpBandTrend
            ? TrendHighlights.compute(
                points.map { TrendHighlights.Point(date: $0.date, value: $0.value) },
                segments: segments)
            : nil
        return TrendsHeroModel(
            metric: metric, range: range, label: label, points: points,
            definitionChanges: changes, domain: domain, yDomain: yDomain,
            percentTicks: TrendsView.percentTicks(for: yDomain),
            countTicks: TrendsView.countTicks(for: yDomain), alertLevels: levels,
            shadesAlerts: story.tellsTakeaway, statsRun: statsRun,
            currentValue: demo
                ? points.last?.value : store.currentPoints(metric: metric).last?.value,
            delta: (changeValues.last ?? 0) - (changeValues.first ?? 0),
            takeawayText: takeaway(metric: metric, label: label, run: statsRun, story: story),
            facts: facts(metric: metric, points: points, levels: levels, highlights: highlights,
                         story: story, format: percentFormat),
            highlights: highlights,
            definitionCaption: definitionCaption(
                metric: metric, store: store, demoMode: demo, changes: changes,
                edrAgentName: labels.edrAgentName),
            change: TrendsView.trendChange(
                metric: metric, series: changeValues, format: percentFormat),
            changeText: TrendsView.heroChangeText(
                metric: metric, series: changeValues, format: percentFormat),
            rangeBadgeText: rangeBadgeText(points.map(\.date)),
            // The band scale is applied to every metric, so Charts would list its domain (the
            // band fallback "Band") under single-line charts. Only the band chart gets a legend.
            legendVisibility: metric == .mscpBandTrend ? .automatic : .hidden,
            bandScale: bandScale(bandSeries), bandSeries: bandSeries,
            salvageMarkers: metric == .mscpBandTrend && !demo
                ? salvageMarkers(bandSeries, salvaged: store.salvagedBandDates) : [],
            percentFormat: percentFormat, segments: segments,
            labelledChanges: TrendsView.labelledDefinitionChanges(changes, domain: domain))
    }

    // The three fields other Trends charts read, without building the rest of the model.

    @MainActor
    static func points(
        store: TrendStore, metric: TrendSeries.Metric, range: TrendRange, demoProfile: String?
    ) -> [TrendPoint] {
        demoProfile.map { TrendDemoSeries.points(for: metric, range: range, workspace: $0) }
            ?? store.points(metric: metric)
    }

    @MainActor
    static func domain(
        store: TrendStore, metric: TrendSeries.Metric, range: TrendRange, demoProfile: String?
    ) -> ClosedRange<Date>? {
        demoProfile.map { TrendDemoSeries.chartDomain(for: metric, range: range, workspace: $0) }
            // The band chart falls back to its own days when no summary covers them.
            ?? (metric == .mscpBandTrend ? store.bandChartDomain : store.chartDomain)
    }

    struct SalvageMarker: Equatable {
        let date: Date
        let stackTop: Double
    }

    /// One marker per salvaged day the series draw, at the summed stack height that day.
    nonisolated static func salvageMarkers(
        _ series: [ChartSeries], salvaged: Set<Date>
    ) -> [SalvageMarker] {
        guard !salvaged.isEmpty else { return [] }
        var totals: [Date: Double] = [:]
        for s in series {
            for point in s.points where salvaged.contains(point.date) {
                totals[point.date, default: 0] += point.value
            }
        }
        return totals.map { SalvageMarker(date: $0.key, stackTop: $0.value) }
            .sorted { $0.date < $1.date }
    }

    @MainActor
    private static func bandSeries(
        store: TrendStore, range: TrendRange, demo: Bool
    ) -> [ChartSeries] {
        demo ? TrendDemoSeries.mscpStackedSeries(range: range) : store.mscpStackedSeries()
    }

    /// The values a change compares: for a metric whose definition can change (the Security
    /// Score, compliance, patch) only the days since it last changed.
    @MainActor
    static func changeSeries(
        for m: TrendSeries.Metric, _ series: [Double], store: TrendStore, demoMode: Bool
    ) -> [Double] {
        guard !demoMode,
              let run = TrendStore.comparableValues(of: m, in: store.filteredSummaries)
        else { return series }
        return run
    }

    private static func yDomain(
        metric: TrendSeries.Metric, values shown: [Double], story: ChartStory
    ) -> ClosedRange<Double> {
        // An alert level above every value still has to be on the chart.
        if metric.unit == "%", story.tellsTakeaway,
           let fitted = TrendsView.fittedPercentDomain(shown) {
            return fitted
        }
        return TrendsView.chartYDomain(metric: metric, values: shown)
    }

    /// The hero's one-line takeaway over the days measured the same way; nil with fewer than
    /// two, and for the band chart, which has no one figure.
    private static func takeaway(
        metric: TrendSeries.Metric, label: String, run: [TrendPoint], story: ChartStory
    ) -> String? {
        guard metric != .mscpBandTrend, story.tellsTakeaway else { return nil }
        guard run.count >= 2, let first = run.first, let last = run.last else { return nil }
        return TrendChange.takeaway(
            label: label, unit: metric.unit, first: first.value, last: last.value,
            since: TrendsView.takeawaySince(first.date),
            // Whole, as the hero number and Min · Max · Avg print it beside this line.
            format: .whole, range: TrendChange.range(of: run.map(\.value)))
    }

    /// The facts the story adds, in one row above the chart: each alert level (and, from
    /// guided, how many snapshots fell past it), then at annotated the high, low, largest change
    /// and average with their dates.
    private static func facts(
        metric: TrendSeries.Metric, points: [TrendPoint], levels: [AlertLevel],
        highlights: TrendHighlights?, story: ChartStory, format: PercentFormat
    ) -> [TrendStoryFact] {
        guard metric != .mscpBandTrend else { return [] }
        let unit = metric.unit
        func day(_ date: Date) -> String {
            date.formatted(.dateTime.month(.abbreviated).day())
        }
        func value(_ v: Double) -> String { TrendsView.metricValueText(v, unit: unit) }
        var facts = levels.map { level in
            var text = TrendsView.alertLevelText(level, unit: unit)
            if story.tellsTakeaway, !points.isEmpty {
                let past = TrendHighlights.countPast(
                    points.map(\.value), threshold: level.threshold, below: level.isBelow)
                text += " · " + (level.isBelow
                    ? L("below it on \(past) of \(points.count) snapshots")
                    : L("above it on \(past) of \(points.count) snapshots"))
            }
            return TrendStoryFact(shape: .dashedLine, text: text, tone: Theme.Colors.warn)
        }
        // An unexplained break in the line reads as a change in the fleet or the measurement.
        let gaps = TrendsView.lineGaps(points.map(\.date))
        for gap in gaps.suffix(TrendsView.maxGapFacts) {
            facts.append(TrendStoryFact(
                shape: .gap, text: L("No snapshots between \(day(gap.from)) and \(day(gap.to))")))
        }
        if gaps.count > TrendsView.maxGapFacts {
            let more = gaps.count - TrendsView.maxGapFacts
            facts.append(TrendStoryFact(shape: nil, text: more == 1
                ? L("\(more) earlier gap") : L("\(more) earlier gaps")))
        }
        if let h = highlights {
            facts.append(TrendStoryFact(
                shape: .triangle, text: L("High \(value(h.high.value)), \(day(h.high.date))")))
            facts.append(TrendStoryFact(
                shape: .square, text: L("Low \(value(h.low.value)), \(day(h.low.date))")))
            if let change = h.largestChange {
                let size = TrendChange(
                    metric: metric, first: change.from.value, last: change.to.value, format: format
                ).pillText
                let from = day(change.from.date), to = day(change.to.date)
                facts.append(TrendStoryFact(
                    shape: .segment, text: L("Largest change \(size), \(from) to \(to)")))
            }
            if let avg = TrendsView.valueStats(points.map(\.value))?.avg {
                facts.append(TrendStoryFact(shape: nil, text: L("Average \(value(avg))")))
            }
        }
        return facts
    }

    /// Under the chart when the figure's inputs or definition changed inside the visible range.
    @MainActor
    private static func definitionCaption(
        metric: TrendSeries.Metric, store: TrendStore, demoMode: Bool, changes: [Date],
        edrAgentName: String?
    ) -> String? {
        if metric == .securityScore, !demoMode,
           let note = store.securityScoreDefinitionNote(edrAgentName: edrAgentName) {
            return note
        } else if metric.isDeployment, let note = store.deploymentLevelsNote(metric: metric) {
            return note
        } else if let changed = changes.last {
            let day = changed.formatted(.dateTime.month(.abbreviated).day())
            let reason = (demoMode ? nil : store.definitionChangeReason(metric: metric))
                .map { L("From \(day): \($0)") }
            return [
                reason,
                L("The dashed line marks where this figure started being measured differently. The line is not joined across it, and changes compare only days measured the same way."),
            ].compactMap { $0 }.joined(separator: " ")
        }
        return nil
    }

    /// "Apr 1 → Apr 25 · 12 weeks" — used as the hero header date-range pill.
    private static func rangeBadgeText(_ dates: [Date]) -> String {
        func f(_ d: Date) -> String { IssuesBlockText.day(d, yearUnlessCurrent: true) }
        guard let first = dates.first, let last = dates.last else {
            return L("No snapshots")
        }
        if first == last {
            return f(first)
        }
        let weeks = max(
            1,
            Int((last.timeIntervalSince(first) / (7 * 24 * 3600)).rounded())
        )
        let suffix = weeks == 1 ? L("1 week") : L("\(weeks) weeks")
        return "\(f(first)) → \(f(last)) · \(suffix)"
    }

    /// Label/color arrays for `.chartForegroundStyleScale`, derived once from
    /// the selected baseline's series so both band charts share one mapping.
    /// Falls back to a single neutral entry when no series exist yet (Charts
    /// requires a non-empty domain/range even before data loads).
    private static func bandScale(_ series: [ChartSeries]) -> (labels: [String], colors: [Color]) {
        guard !series.isEmpty else { return ([L("Band")], [Theme.Colors.fg2]) }
        return (series.map(\.label), series.map { Color(cgColor: $0.color) })
    }
}
