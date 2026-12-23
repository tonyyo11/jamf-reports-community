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
    /// The first point after each run of summaries that lack the figure. They split the line like
    /// `definitionChanges` but draw no marker and add no "measured differently" caption.
    let gapBreaks: [Date]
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
    /// `charts.story` guided and above: a line chart names its line at the line's end.
    let labelsLineEnd: Bool
    /// What the plot leaves at its right: the date label's room, or the line's end label's.
    /// Measured once here, not on every redraw of a hover.
    let plotEndPadding: CGFloat
    /// The points Min · Max · Avg reads: the newest run measured one way (all of them when the
    /// figure's definition did not change in range).
    let statsRun: [TrendPoint]
    /// The newest summary's point; nil when that summary did not measure the metric, since
    /// the line's last point is then an older day (`TrendStore.currentPoints`).
    let currentPoint: TrendPoint?
    let delta: Double
    let takeawayText: String?
    /// The same sentence as an exported image prints it, counts of 1,000 or more grouped.
    let exportTakeawayText: String?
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

    /// Where this chart's figures came from, worded for an image footer. A line is drawn from the
    /// days that measured its metric, so a day that did not has no say. The band chart is drawn
    /// from band points (ea-results snapshots and summaries' own bands), so it names the days
    /// those come from.
    @MainActor
    func figureSource(in store: TrendStore, demo: Bool) -> String {
        metric == .mscpBandTrend
            ? FigureSource.name(ofSources: store.bandSources, demo: demo)
            : FigureSource.name(
                of: store.filteredSummaries, drawnOn: points.map(\.date), demo: demo)
    }
    var dates: [Date] { points.map(\.date) }

    /// The newest figure as printed (`TrendPoint.printedValue`).
    var currentValue: Double? { currentPoint?.printedValue }

    var currentValueText: String { readout(for: nil).number }

    /// What the value row and the hover bubble draw for `selected`, or for the newest point
    /// when nil. Built here so a test reaches it: the views only draw these members.
    struct ValueReadout: Equatable {
        let number: String
        /// "120 of 210 reporting managed devices"; nil when the point has no share or no devices.
        let countLine: String?
        /// True for a share figure, so the view keeps the line's height whether or not it is
        /// drawn and a hover never moves the chart.
        let reservesCountLine: Bool
    }

    func readout(for selected: TrendPoint?) -> ValueReadout {
        let point = selected ?? currentPoint
        let noun = ShareNoun.forMetric(metric)
        return ValueReadout(
            number: point.map { TrendsView.pointValueText($0, format: .whole, unit: metric.unit) }
                ?? "—",
            countLine: point?.share.flatMap { share in
                noun.flatMap { PercentFormat.countText(share, noun: $0) }
            },
            reservesCountLine: noun != nil)
    }

    /// Min · Max · Avg over the days measured as the newest was, all on the printed values so
    /// the mean never lands past the Max it prints beside. Nil with no days.
    var statsReadout: (min: String, max: String, avg: String)? {
        guard let low = statsRun.min(by: { $0.printedValue < $1.printedValue }),
              let high = statsRun.max(by: { $0.printedValue < $1.printedValue }),
              let stats = TrendsView.valueStats(statsRun.map(\.printedValue)) else { return nil }
        return (TrendsView.pointValueText(low, format: .whole, unit: metric.unit),
                TrendsView.pointValueText(high, format: .whole, unit: metric.unit),
                TrendsView.metricValueText(stats.avg, unit: metric.unit))
    }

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

    /// Nil when the metric has no points in range: there is no date to name, never today's.
    func displayDate(_ selected: TrendPoint?) -> String? {
        guard let d = selected?.date ?? points.last?.date else { return nil }
        return IssuesBlockText.day(d, yearUnlessCurrent: true)
    }

    /// With `demoProfile` set, the demo series for that workspace under `demoScope`; otherwise
    /// `store`'s.
    @MainActor
    static func make(
        store: TrendStore, metric: TrendSeries.Metric, range: TrendRange, story: ChartStory,
        labels: MetricLabelInputs, alertLevels: [AlertLevel], demoProfile: String?,
        demoScope: FleetScope, percentFormat: PercentFormat
    ) -> TrendsHeroModel {
        let demo = demoProfile != nil
        let points = points(
            store: store, metric: metric, range: range, demoProfile: demoProfile,
            demoScope: demoScope)
        let values = points.map(\.value)
        let levels = demo ? [] : alertLevels.filter { $0.metric == metric }
        let changes = demo ? [] : store.definitionChangeDates(metric: metric)
        let domain = domain(
            store: store, metric: metric, range: range, demoProfile: demoProfile,
            demoScope: demoScope)
        let statsRun = demo ? points : store.comparablePoints(metric: metric)
        let label = metric.displayLabel(labels)
        let bandSeries = bandSeries(store: store, range: range, demo: demo)
        // The band chart draws `bandSeries`, so its tallest stack has to fit as well.
        let stackTops = metric == .mscpBandTrend ? [TrendsView.stackTop(bandSeries)] : []
        let yDomain = yDomain(
            metric: metric, values: values + levels.map(\.threshold) + stackTops, story: story)
        let changeValues = changeSeries(for: metric, points, store: store, demoMode: demo)
        let history = history(store: store, metric: metric, points: points, demo: demo)
        let gapBreaks = history.runs.compactMap { run in
            run.to.flatMap { end in points.first { $0.date > end }?.date }
        }
        let segments = TrendsView.lineSegmentIndices(
            points.map(\.date), breaks: changes + gapBreaks)
        let highlights = story.annotates && metric != .mscpBandTrend
            ? TrendHighlights.compute(
                points.map { TrendHighlights.Point(date: $0.date, value: $0.value) },
                segments: segments)
            : nil
        return TrendsHeroModel(
            metric: metric, range: range, label: label, points: points,
            definitionChanges: changes, gapBreaks: gapBreaks, domain: domain, yDomain: yDomain,
            percentTicks: TrendsView.percentTicks(for: yDomain),
            countTicks: TrendsView.countTicks(for: yDomain), alertLevels: levels,
            shadesAlerts: story.tellsTakeaway, labelsLineEnd: story.tellsTakeaway,
            plotEndPadding: story.tellsTakeaway
                ? max(TrendAxis.endLabelPadding, TrendLineEndLabel.padding(for: label))
                : TrendAxis.endLabelPadding,
            statsRun: statsRun,
            currentPoint: demo ? points.last : store.currentPoints(metric: metric).last,
            delta: (changeValues.last ?? 0) - (changeValues.first ?? 0),
            takeawayText: takeaway(metric: metric, label: label, run: statsRun, story: story),
            exportTakeawayText: takeaway(
                metric: metric, label: label, run: statsRun, story: story, groupsCounts: true),
            facts: facts(metric: metric, points: points, levels: levels, highlights: highlights,
                         story: story, format: percentFormat, history: history),
            highlights: highlights,
            definitionCaption: definitionCaption(
                metric: metric, store: store, demoMode: demo, changes: changes,
                labels: labels),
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
        store: TrendStore, metric: TrendSeries.Metric, range: TrendRange, demoProfile: String?,
        demoScope: FleetScope
    ) -> [TrendPoint] {
        demoProfile.map {
            TrendDemoSeries.points(for: metric, range: range, workspace: $0, scope: demoScope)
        }
            ?? store.points(metric: metric)
    }

    @MainActor
    static func domain(
        store: TrendStore, metric: TrendSeries.Metric, range: TrendRange, demoProfile: String?,
        demoScope: FleetScope
    ) -> ClosedRange<Date>? {
        demoProfile.map {
            TrendDemoSeries.chartDomain(for: metric, range: range, workspace: $0, scope: demoScope)
        }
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
        // Named for the screen here: the slide image rebuilds the model under
        // `Localization.english`, so a deck keeps the English names.
        (demo ? TrendDemoSeries.mscpStackedSeries(range: range) : store.mscpStackedSeries())
            .map { series in
                var named = series
                named.label = ComplianceBandingService.shown(series.label)
                return named
            }
    }

    /// The values a change compares, as printed (`TrendPoint.printedValue`): for a metric whose
    /// definition can change (the Security Score, compliance, patch) only the days since it
    /// last changed.
    @MainActor
    static func changeSeries(
        for m: TrendSeries.Metric, _ series: [TrendPoint], store: TrendStore, demoMode: Bool
    ) -> [Double] {
        guard !demoMode,
              let run = TrendStore.comparablePoints(of: m, in: store.filteredSummaries)
        else { return series.map(\.printedValue) }
        return run.map(\.printedValue)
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
        metric: TrendSeries.Metric, label: String, run: [TrendPoint], story: ChartStory,
        groupsCounts: Bool = false
    ) -> String? {
        guard metric != .mscpBandTrend, story.tellsTakeaway else { return nil }
        guard run.count >= 2, let first = run.first, let last = run.last else { return nil }
        // Printed values, so the sentence never says 100% beside a 99% number.
        return TrendChange.takeaway(
            label: label, unit: metric.unit, first: first.printedValue, last: last.printedValue,
            since: TrendsView.takeawaySince(first.date),
            // Whole, as the hero number and Min · Max · Avg print it beside this line.
            format: .whole, range: TrendChange.range(of: run.map(\.printedValue)),
            groupsCounts: groupsCounts)
    }

    /// What the loaded history says about where the figure was and was not recorded. Demo mode
    /// has no summaries: its snapshot days are the line's own points and it has no runs.
    struct HistoryNotes {
        /// The figure's first recorded day when it is later than the first summary's.
        var startsOn: Date?
        /// Runs of summaries without the figure, over all loaded history.
        var runs: [UnrecordedRun] = []
        /// The dates of the summaries in range, for "No snapshots" spans.
        var snapshotDates: [Date]
    }

    @MainActor
    private static func history(
        store: TrendStore, metric: TrendSeries.Metric, points: [TrendPoint], demo: Bool
    ) -> HistoryNotes {
        guard !demo else { return HistoryNotes(snapshotDates: points.map(\.date)) }
        let first = store.firstRecordedDate(metric: metric)
        let late = first.flatMap { start in
            store.firstSummaryDate.map { start > $0 } == true ? start : nil
        }
        return HistoryNotes(
            startsOn: late, runs: store.unrecordedRuns(metric: metric),
            snapshotDates: store.summaryDatesInRange)
    }

    /// The facts the story adds, in one row above the chart: each alert level (and, from
    /// guided, how many snapshots fell past it), the day the figure's history starts, the spans
    /// with no snapshot or no figure, then at annotated the high, low, largest change and
    /// average with their dates.
    private static func facts(
        metric: TrendSeries.Metric, points: [TrendPoint], levels: [AlertLevel],
        highlights: TrendHighlights?, story: ChartStory, format: PercentFormat,
        history: HistoryNotes
    ) -> [TrendStoryFact] {
        guard metric != .mscpBandTrend else { return [] }
        let unit = metric.unit
        func day(_ date: Date) -> String {
            date.formatted(.dateTime.month(.abbreviated).day())
        }
        func value(_ v: Double) -> String { TrendsView.metricValueText(v, unit: unit) }
        // A high or low is one point: print the point's own value, found by date and value.
        func shown(_ p: TrendHighlights.Point) -> TrendPoint? {
            points.first { $0.date == p.date && $0.value == p.value }
        }
        func pointText(_ p: TrendHighlights.Point) -> String {
            shown(p).map { TrendsView.pointValueText($0, format: .whole, unit: unit) }
                ?? value(p.value)
        }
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
        if let start = history.startsOn {
            let date = start.formatted(dayStyle(newest: points.last?.date, start))
            facts.append(TrendStoryFact(shape: nil, text: L("History starts on \(date)")))
        }
        facts += gapFacts(history: history, newest: points.last?.date)
        if let h = highlights {
            facts.append(TrendStoryFact(
                shape: .triangle, text: L("High \(pointText(h.high)), \(day(h.high.date))")))
            facts.append(TrendStoryFact(
                shape: .square, text: L("Low \(pointText(h.low)), \(day(h.low.date))")))
            if let change = h.largestChange {
                let size = TrendChange(
                    metric: metric, first: shown(change.from)?.printedValue ?? change.from.value,
                    last: shown(change.to)?.printedValue ?? change.to.value, format: format
                ).pillText
                let from = day(change.from.date), to = day(change.to.date)
                facts.append(TrendStoryFact(
                    shape: .segment, text: L("Largest change \(size), \(from) to \(to)")))
            }
            if let avg = TrendsView.valueStats(points.map(\.printedValue))?.avg {
                facts.append(TrendStoryFact(shape: nil, text: L("Average \(value(avg))")))
            }
        }
        return facts
    }

    /// Month and day, plus the year when any of `dates` is not in the newest point's year.
    private static func dayStyle(newest: Date?, _ dates: Date...) -> Date.FormatStyle {
        let calendar = Calendar.current
        let current = newest.map { calendar.component(.year, from: $0) }
        let other = dates.contains { calendar.component(.year, from: $0) != current }
        return other && current != nil
            ? .dateTime.month(.abbreviated).day().year() : .dateTime.month(.abbreviated).day()
    }

    /// One fact per span without a snapshot and per run of snapshots without the figure that
    /// overlaps the shown range, newest last, under the one `maxGapFacts` budget. An unexplained
    /// break in the line reads as a change in the fleet or the measurement.
    private static func gapFacts(history: HistoryNotes, newest: Date?) -> [TrendStoryFact] {
        func span(_ from: Date, _ to: Date) -> (String, String) {
            let style = dayStyle(newest: newest, from, to)
            return (from.formatted(style), to.formatted(style))
        }
        typealias Entry = (from: Date, to: Date, text: String)
        var entries: [Entry] = TrendsView.lineGaps(history.snapshotDates).map { gap in
            let (a, b) = span(gap.from, gap.to)
            return (gap.from, gap.to, L("No snapshots between \(a) and \(b)"))
        }
        if let low = history.snapshotDates.first, let high = history.snapshotDates.last {
            for run in history.runs where run.from <= high && (run.to ?? high) >= low {
                let (a, b) = span(run.from, run.to ?? run.from)
                entries.append((run.from, run.to ?? high, run.to == nil
                    ? L("Not recorded since \(a)")
                    : run.to == run.from ? L("Not recorded on \(a)")
                    : L("Not recorded between \(a) and \(b)")))
            }
        }
        entries.sort { ($0.from, $0.to) < ($1.from, $1.to) }
        var facts = entries.suffix(TrendsView.maxGapFacts).map {
            TrendStoryFact(shape: .gap, text: $0.text)
        }
        if entries.count > TrendsView.maxGapFacts {
            let more = entries.count - TrendsView.maxGapFacts
            facts.append(TrendStoryFact(shape: nil, text: more == 1
                ? L("\(more) earlier gap") : L("\(more) earlier gaps")))
        }
        return facts
    }

    /// Under the chart when the figure's inputs or definition changed inside the visible range.
    @MainActor
    private static func definitionCaption(
        metric: TrendSeries.Metric, store: TrendStore, demoMode: Bool, changes: [Date],
        labels: MetricLabelInputs
    ) -> String? {
        if metric == .securityScore, !demoMode,
           let note = store.securityScoreDefinitionNote(
            edrAgentName: labels.edrAgentName, agentNames: labels.agentNames) {
            return note
        } else if metric.isDeployment, !demoMode,
                  let note = store.deploymentLevelsNote(metric: metric) {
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
