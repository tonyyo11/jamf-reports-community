import SwiftUI
import Charts

/// Hero feature — historical trends across 26 weeks of archived snapshots.
/// Differentiator vs. JamfDash, which only shows live state.
struct TrendsView: View {
    @Environment(WorkspaceStore.self) var workspaceStore
    @Environment(\.percentFormat) var percentFormat
    @Environment(\.colorSchemeContrast) var contrast
    @AppStorage("defaultTrendRange") private var defaultTrendRangeRaw: String = TrendRange.w4.rawValue
    /// The small line in each metric pill (Settings › Data & Charts); off leaves the change,
    /// and the pill still opens the full chart.
    @AppStorage("trendPillMiniCharts") var showsPillMiniCharts = true
    @AppStorage(ComparedChartSelection.storageKey) var comparedStored = ""

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .largeTitle) var heroMetricSize: CGFloat = 44
    /// Shared, navigation-surviving instance (see WorkspaceStore.trendStore) so
    /// re-entering Trends shows cached charts instantly instead of a cold scan.
    var trendStore: TrendStore { workspaceStore.trendStore }
    @State var bridge = CLIBridge()
    @State var metric: TrendSeries.Metric = .stability
    /// Bumped to re-run the keyed load task (refresh, archive).
    @State var reloadCount = 0
    @State var range: TrendRange = .w4
    @State var isArchiving = false
    @State var isExporting = false

    var trendPoints: [TrendPoint] {
        workspaceStore.demoMode
            ? TrendDemoSeries.points(for: metric, range: range, workspace: workspaceStore.profile)
            : trendStore.points(metric: metric)
    }

    var values: [Double] {
        trendPoints.map(\.value)
    }

    var trendDates: [Date] {
        trendPoints.map(\.date)
    }

    /// The workspace's `alerts:` levels on the shown figure; none in demo mode.
    var alertLevels: [AlertLevel] {
        workspaceStore.demoMode ? [] : workspaceStore.alertLevels.filter { $0.metric == metric }
    }

    /// Stretches of the line past an alert level, each with the points where it crosses the
    /// level, so the shading meets the line. A stretch never crosses a segment break, which
    /// marks a gap in the history or a changed definition.
    nonisolated static func shortfallRuns(
        _ points: [TrendPoint], segments: [Int], threshold: Double, below: Bool
    ) -> [[TrendPoint]] {
        func past(_ value: Double) -> Bool { below ? value < threshold : value > threshold }
        func crossing(_ a: TrendPoint, _ b: TrendPoint) -> TrendPoint {
            let t = (threshold - a.value) / (b.value - a.value)
            let seconds = b.date.timeIntervalSince(a.date) * t
            return TrendPoint(date: a.date.addingTimeInterval(seconds), value: threshold)
        }
        var runs: [[TrendPoint]] = []
        var current: [TrendPoint] = []
        func flush() {
            if current.count > 1 { runs.append(current) }
            current = []
        }
        for (index, point) in points.enumerated() {
            let joined = index > 0 && segments[safe: index] == segments[safe: index - 1]
            if !joined {
                flush()
            } else {
                let previous = points[index - 1]
                if past(previous.value) != past(point.value) {
                    let edge = crossing(previous, point)
                    if past(previous.value) { current.append(edge); flush() } else { current = [edge] }
                }
            }
            if past(point.value) { current.append(point) }
        }
        flush()
        return runs
    }

    /// The hero's one-line takeaway over the days measured the same way; nil with fewer than
    /// two, and for the band chart, which has no one figure.
    /// The takeaway's "since" day: the Mac's region on screen, English inside
    /// `Localization.english`, where the PNG export builds its subtitle.
    nonisolated static func takeawaySince(
        _ date: Date, region: Locale = .autoupdatingCurrent
    ) -> String {
        let locale = Localization.isEnglishOnly ? Locale(identifier: "en_US") : region
        return date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
    }

    var takeawayText: String? {
        guard metric != .mscpBandTrend, workspaceStore.chartStory.tellsTakeaway else { return nil }
        let run = workspaceStore.demoMode ? trendPoints : trendStore.comparablePoints(metric: metric)
        guard run.count >= 2, let first = run.first, let last = run.last else { return nil }
        return TrendChange.takeaway(
            label: metricLabel(metric), unit: metric.unit, first: first.value, last: last.value,
            since: Self.takeawaySince(first.date),
            // Whole, as the hero number and Min · Max · Avg print it beside this line.
            format: .whole, range: TrendChange.range(of: run.map(\.value)))
    }

    /// "Alert below 90%", the rule as the chart labels its line.
    nonisolated static func alertLevelText(_ level: AlertLevel, unit: String) -> String {
        // A fractional level keeps its decimal: "Alert below 90.5%", never a rounded 91%.
        let t = level.threshold
        let value = unit == "%" && t != t.rounded() ? PercentFormat.standard.text(t)
            : metricValueText(t, unit: unit)
        return level.isBelow ? L("Alert below \(value)") : L("Alert above \(value)")
    }

    /// The points Min · Max · Avg reads: the newest run measured one way (all of them when the
    /// figure's definition did not change in range).
    var statsRun: [TrendPoint] {
        workspaceStore.demoMode ? trendPoints : trendStore.comparablePoints(metric: metric)
    }

    /// Days in range where the shown figure's definition changed; none in demo mode.
    var definitionChanges: [Date] {
        workspaceStore.demoMode ? [] : trendStore.definitionChangeDates(metric: metric)
    }

    var chartDomain: ClosedRange<Date>? {
        if workspaceStore.demoMode {
            return TrendDemoSeries.chartDomain(
                for: metric, range: range, workspace: workspaceStore.profile)
        }
        return trendStore.chartDomain
    }

    /// The mSCP band series the hero chart stacks. In demo mode it is the demo
    /// fleet's, never the tenant's the shared store may still hold.
    var mscpStackedSeries: [ChartSeries] {
        workspaceStore.demoMode
            ? TrendDemoSeries.mscpStackedSeries(range: range)
            : trendStore.mscpStackedSeries()
    }

    /// A metric's name as the pills show it: the configured compliance
    /// benchmark and EDR agent in place of the generic names.
    func metricLabel(_ m: TrendSeries.Metric) -> String {
        return m.displayLabel(
            benchmarkLabel: workspaceStore.complianceBenchmarkLabel,
            edrAgentName: workspaceStore.edrAgentName,
            complianceIsProxy: complianceIsProxy,
            staleDays: workspaceStore.configState.staleRule.days
        )
    }

    /// The demo history is a benchmark's; a live one names the proxy when its newest figure is.
    var complianceIsProxy: Bool {
        !workspaceStore.demoMode && trendStore.latestComplianceIsProxy
    }

    /// The compliance line's short name in the comparison chart, its legend and its descriptor.
    var complianceSeriesName: String {
        complianceIsProxy ? metricLabel(.compliance)
            : workspaceStore.complianceBenchmarkLabel ?? L("Compliance")
    }

    static func archivedSummaries(_ count: Int) -> String {
        (count == 1 ? L("\(count) archived summary") : L("\(count) archived summaries"))
    }

    var chartYDomain: ClosedRange<Double> {
        // An alert level above every value still has to be on the chart.
        let shown = values + alertLevels.map(\.threshold)
        if metric.unit == "%", workspaceStore.chartStory.tellsTakeaway,
           let fitted = Self.fittedPercentDomain(shown) {
            return fitted
        }
        return Self.chartYDomain(metric: metric, values: shown)
    }

    /// The percentage axis's ticks: quarters on 0–100, else steps that fit the fitted span.
    var percentTicks: [Double] {
        Self.percentTicks(for: chartYDomain)
    }

    /// `charts.story` guided and annotated: a percentage's axis fitted to its values so a
    /// move from 66% to 71% shows, in steps of 5 inside 0–100. At least `minimumFittedSpan`
    /// tall, so a two-point wobble does not fill the chart. nil with no values.
    nonisolated static func fittedPercentDomain(_ values: [Double]) -> ClosedRange<Double>? {
        guard let low = values.min(), let high = values.max() else { return nil }
        let pad = max(2, (high - low) * 0.1)
        var lo = max(0, ((low - pad) / 5).rounded(.down) * 5)
        var hi = min(100, ((high + pad) / 5).rounded(.up) * 5)
        while hi - lo < minimumFittedSpan, lo > 0 || hi < 100 {
            if lo > 0 { lo -= 5 }
            if hi - lo < minimumFittedSpan, hi < 100 { hi += 5 }
        }
        return lo...hi
    }

    nonisolated static let minimumFittedSpan: Double = 20

    nonisolated static func percentTicks(for domain: ClosedRange<Double>) -> [Double] {
        let span = domain.upperBound - domain.lowerBound
        let step: Double = span >= 75 ? 25 : span > 30 ? 10 : 5
        return Array(stride(from: domain.lowerBound, through: domain.upperBound, by: step))
    }

    /// Y-axis domain that respects the metric's preferred "good frame" but
    /// always expands to fit actual data. Without this, a Stability Index of
    /// 0% disappears below `metric.minY = 40`, and a Stale count of 100+
    /// clips off the top of `metric.maxY = 60`. Floor at 0 — values are
    /// non-negative by construction (validated in the data layer).
    /// Device counts (`isDeviceCount`) have no good frame: a fixed 0–1,000 flattened a small
    /// fleet, so their top follows the data.
    nonisolated static func chartYDomain(
        metric: TrendSeries.Metric,
        values: [Double]
    ) -> ClosedRange<Double> {
        let dataMin = values.min()
        let dataMax = values.max()
        if metric.isDeviceCount, let dataMax {
            return 0...deviceCountAxisTop(dataMax)
        }
        // Days left runs below zero once a credential has expired, so the floor follows the data.
        if metric == .serverCredentialSoonestDays {
            return min(0, dataMin ?? 0)...max(metric.maxY, dataMax ?? 0)
        }
        // A share or score is always drawn on 0–100%, so a small move is not a cliff.
        if metric.unit == "%" { return percentAxisDomain }
        let lo = max(0, min(metric.minY, dataMin ?? metric.minY))
        let hi = max(metric.maxY, dataMax ?? metric.maxY)
        return lo...hi
    }

    nonisolated static let percentAxisDomain: ClosedRange<Double> = 0...100

    /// A pill's line: the whole range, as the pill's change and the chart cover it, thinned to
    /// at most `limit` evenly spaced points with the first and last kept.
    nonisolated static func sparklineValues(_ series: [Double], limit: Int = 24) -> [Double] {
        guard limit >= 2, series.count > limit else { return series }
        let step = Double(series.count - 1) / Double(limit - 1)
        return (0..<limit).map { series[Int((Double($0) * step).rounded())] }
    }

    /// About a tenth of headroom over the largest count, rounded up to a fifth of its order of
    /// magnitude (524 → 580, 1,100 → 1,400), and never under 10.
    nonisolated static func deviceCountAxisTop(_ dataMax: Double) -> Double {
        let target = max(dataMax * 1.1, 10)
        let step = pow(10, floor(log10(target))) / 5
        return (target / step).rounded(.up) * step
    }

    func nearestPoint(to date: Date?) -> TrendPoint? {
        guard let date else { return nil }
        return trendPoints.min {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        }
    }

    /// Nil when the metric has no points in range.
    func displayVal(_ selected: TrendPoint?) -> Double? {
        selected?.value ?? currentValue
    }

    /// The newest summary's figure; nil when that summary did not measure the metric, since
    /// the line's last point is then an older day (`TrendStore.currentPoints`).
    var currentValue: Double? {
        workspaceStore.demoMode
            ? trendPoints.last?.value
            : trendStore.currentPoints(metric: metric).last?.value
    }

    func displayDate(_ selected: TrendPoint?) -> String {
        let d = selected?.date ?? trendPoints.last?.date ?? Date()
        return SummaryJSONParser.dateFormatter.string(from: d)
    }

    private var startVal: Double { changeValues.first ?? 0 }
    private var endVal: Double { changeValues.last ?? 0 }

    /// The values the hero's change compares: for a metric whose definition can change (the
    /// Security Score, compliance, patch) only the days since it last changed.
    private var changeValues: [Double] { changeSeries(for: metric, values) }

    func changeSeries(for m: TrendSeries.Metric, _ series: [Double]) -> [Double] {
        guard !workspaceStore.demoMode,
              let run = TrendStore.comparableValues(of: m, in: trendStore.filteredSummaries)
        else { return series }
        return run
    }
    var delta: Double { endVal - startVal }

    /// Below this baseline (in the metric's own units), a relative-change
    /// percentage is not meaningful — a tiny absolute move off a near-zero
    /// baseline reads as an absurd swing (e.g. 0.2% → 16.2% renders as
    /// "+8200%"). Chosen as "under one unit of the metric" rather than a
    /// stricter zero check, since 0.2 is already visually indistinguishable
    /// from zero for a percentage/count metric.
    // nonisolated: pure math with no MainActor need. TrendsView is a View, so
    // on Swift 6.1 its statics inherit MainActor isolation and can't be called
    // from a nonisolated test context — nonisolated keeps them callable anywhere.
    nonisolated static let relativeChangeBaselineFloor: Double = 1.0

    /// Relative change as a percentage of `baseline`, or `nil` when the
    /// baseline is too close to zero for the ratio to be meaningful. Pure
    /// and unit-testable independent of SwiftUI state.
    nonisolated static func relativeChangePercent(delta: Double, baseline: Double) -> Double? {
        guard abs(baseline) >= relativeChangeBaselineFloor else { return nil }
        return (delta / baseline) * 100
    }

    /// A gap longer than this many typical intervals between points breaks the hero line.
    nonisolated static let lineGapFactor: Double = 2.5
    /// No shorter gap breaks it, so a weekday-only schedule's weekends stay joined.
    nonisolated static let minimumLineGap: TimeInterval = 4 * 24 * 3600

    /// The line segment each point belongs to, from 0. The cadence is the lower median interval
    /// between points, so daily and weekly histories each break only at their own gaps; the
    /// lower one because a gap is always a high outlier and must not set the cadence itself.
    /// `dates` must be ascending, as the trend points are. A point dated in `breaks` (a day the
    /// figure's definition changed) also starts a new segment, so the line does not join two
    /// definitions.
    nonisolated static func lineSegmentIndices(_ dates: [Date], breaks: [Date] = []) -> [Int] {
        guard dates.count > 1 else { return dates.map { _ in 0 } }
        let intervals = zip(dates.dropFirst(), dates).map { $0.timeIntervalSince($1) }
        let limit = gapLimit(intervals)
        let breakSet = Set(breaks)
        var segment = 0
        return [0] + zip(intervals, dates.dropFirst()).map { interval, date in
            if interval > limit || breakSet.contains(date) { segment += 1 }
            return segment
        }
    }

    /// The longest wait between two snapshots that still joins them (see `lineSegmentIndices`).
    private nonisolated static func gapLimit(_ intervals: [TimeInterval]) -> TimeInterval {
        let sorted = intervals.sorted()
        return max(sorted[(sorted.count - 1) / 2] * lineGapFactor, minimumLineGap)
    }

    /// The stretches with no snapshot that break the line: the last day before each and the
    /// first day after. A break for a changed measurement is not a gap and is not listed.
    nonisolated static func lineGaps(_ dates: [Date]) -> [(from: Date, to: Date)] {
        guard dates.count > 1 else { return [] }
        let limit = gapLimit(zip(dates.dropFirst(), dates).map { $0.timeIntervalSince($1) })
        return zip(dates, dates.dropFirst()).filter { $1.timeIntervalSince($0) > limit }
    }

    nonisolated static func snapshotCountText(_ count: Int) -> String {
        (count == 1 ? L("\(count) snapshot") : L("\(count) snapshots"))
    }

    /// What one point of the line is, from the lower median gap between the snapshots: a
    /// daily history reads "Daily snapshot", not the weekly one a legacy import had.
    nonisolated static func snapshotCadenceLabel(_ dates: [Date]) -> String {
        let sorted = dates.sorted()
        guard sorted.count > 1 else { return L("Snapshot") }
        let gaps = zip(sorted.dropFirst(), sorted).map { $0.timeIntervalSince($1) }.sorted()
        let typical = gaps[(gaps.count - 1) / 2]
        let day: TimeInterval = 24 * 3600
        if typical < 1.5 * day { return L("Daily snapshot") }
        if (6 * day)...(8 * day) ~= typical { return L("Weekly snapshot") }
        return L("Snapshot")
    }

    /// A metric value as the hero shows it, whole. No value is a dash: "0%" would read as
    /// measured.
    nonisolated static func metricValueText(_ value: Double?, unit: String) -> String {
        guard let value else { return "—" }
        return unit == "%" ? PercentFormat.whole.text(value) : "\(Int(value.rounded()))\(unit)"
    }

    /// Min, max and mean of the values in range, or nil when there are none.
    nonisolated static func valueStats(
        _ values: [Double]
    ) -> (min: Double, max: Double, avg: Double)? {
        guard let low = values.min(), let high = values.max() else { return nil }
        return (low, high, values.reduce(0, +) / Double(values.count))
    }

    /// The change over the range for one metric, nil with fewer than two comparable points.
    nonisolated static func trendChange(
        metric: TrendSeries.Metric, series: [Double], format: PercentFormat
    ) -> TrendChange? {
        guard series.count >= 2, let first = series.first, let last = series.last else {
            return nil
        }
        return TrendChange(metric: metric, first: first, last: last, format: format)
    }

    /// Why there is no change to show: a dash with no points, "Not comparable" with one, so a
    /// single point never reads as "No change".
    nonisolated static func noChangeText(series: [Double]) -> String {
        series.isEmpty ? "—" : L("Not comparable")
    }

    /// A pill's change over the range, in percentage points for a share.
    nonisolated static func pillDeltaText(
        metric: TrendSeries.Metric, series: [Double], format: PercentFormat
    ) -> String {
        trendChange(metric: metric, series: series, format: format)?.pillText
            ?? noChangeText(series: series)
    }

    /// The hero's change: a relative percentage only for a count, whose baseline can be a
    /// different size from its change. A share's change is already in percentage points.
    nonisolated static func heroChangeText(
        metric: TrendSeries.Metric, series: [Double], format: PercentFormat
    ) -> String {
        guard let change = trendChange(metric: metric, series: series, format: format),
              let first = series.first, let last = series.last else {
            return noChangeText(series: series)
        }
        let relative = !metric.isDeviceCount ? nil
            : relativeChangePercent(delta: last - first, baseline: first)
        return change.heroText(relativeChange: relative)
    }

    var heroChange: TrendChange? {
        Self.trendChange(metric: metric, series: changeValues, format: percentFormat)
    }

    var heroChangeText: String {
        Self.heroChangeText(metric: metric, series: changeValues, format: percentFormat)
    }

    func verdictColor(_ verdict: TrendChange.Verdict) -> Color {
        switch verdict {
        case .better: Theme.Colors.ok
        case .worse: Theme.Colors.danger
        case .neutral: Theme.Text.tertiary(contrast)
        }
    }

    /// "Apr 1 → Apr 25 · 12 weeks" — used as the hero header date-range pill.
    var rangeBadgeText: String {
        let f = SummaryJSONParser.dateFormatter
        guard let first = trendDates.first, let last = trendDates.last else {
            return L("No snapshots")
        }
        if first == last {
            return f.string(from: first)
        }
        let weeks = max(
            1,
            Int((last.timeIntervalSince(first) / (7 * 24 * 3600)).rounded())
        )
        let suffix = weeks == 1 ? L("1 week") : L("\(weeks) weeks")
        return "\(f.string(from: first)) → \(f.string(from: last)) · \(suffix)"
    }

    var body: some View {
        PageScaffold(spacing: 16) {
            if !workspaceStore.demoMode && (!trendStore.isLoaded(for: workspaceStore.profile)
                || (trendStore.isLoading && trendStore.isEmpty)) {
                trendsLoadingState
            } else if !workspaceStore.demoMode && trendStore.isEmpty {
                emptyState
            } else {
                heroHeader
                // PR-13: shared StaleDataBanner surfaces freshness above
                // the hero chart. Suppressed in demo mode (the demo
                // dataset is intentionally static and not user-perceivably
                // "stale"). Renders nothing when source is .fresh.
                if !workspaceStore.demoMode {
                    CollectNowBanner(source: trendStore.cacheSource, tiers: [.refresh])
                    if let latest = trendStore.filteredSummaries.last {
                        ProvenanceBadge(asOf: latest.date, sources: latest.collectionSources)
                    }
                }
                metricPicker
                HeroSelectionHost(resetOn: range) { heroChart(selection: $0) }
                aiInsightCard
                comparisonRow
                snapshotArchive
            }
        }
        .onAppear {
            if let preferred = TrendRange(rawValue: defaultTrendRangeRaw), preferred != range {
                range = preferred
            }
        }
        // Off-main scan so entering Trends never freezes the UI. One keyed task: a profile or
        // demo flip (a flip under one profile name still needs its scan) or a reload request
        // cancels the scan in flight.
        .task(id: TrendsLoadKey(profile: workspaceStore.profile, demoMode: workspaceStore.demoMode,
                                reloads: reloadCount)) {
            ensureOfferedMetric()
            await loadTrendsOffMain()
        }
        .onChange(of: range) { _, newValue in
            // A managed default stays as the profile sets it; the picker changes this view only.
            if !ManagedPreference.isForced("defaultTrendRange") {
                defaultTrendRangeRaw = newValue.rawValue
            }
            // Range change only re-filters cached data — no disk read.
            if !workspaceStore.demoMode {
                withMotionSafeAnimation(.snappy) { trendStore.setRange(newValue) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloadCount += 1
        }
    }

    /// A workspace whose summary lacks the selected metric (School has no Mac figures) shows
    /// its first pill as the hero instead.
    private func ensureOfferedMetric() {
        if !availableMetrics.contains(metric), let first = availableMetrics.first {
            metric = first
        }
    }

    /// Run the trend-store disk scan OFF the main thread, then publish on the
    /// main actor — keeps entering Trends from freezing the UI. Cached charts
    /// stay visible while it runs.
    private func loadTrendsOffMain() async {
        guard !workspaceStore.demoMode else { return }
        let profile = workspaceStore.profile
        // Profile switch: drop the previous tenant's data so the loading state
        // (not stale data) shows during the new scan; same-profile is a no-op.
        trendStore.clearForProfileSwitch(to: profile)
        let generation = trendStore.beginLoading()
        let snapshot = await Task.detached(priority: .userInitiated) {
            TrendStore.computeSnapshot(profile: profile)
        }.value
        // The range as it is now: a range picked during the scan already filtered the store.
        trendStore.apply(snapshot, profile: profile, range: range, generation: generation)
        await trendStore.backfillHistory(profile: profile)
    }

    /// First-load placeholder: shown only while the initial scan runs with no
    /// cached data. Re-entry keeps charts visible and refreshes silently.
    private var trendsLoadingState: some View {
        Card(padding: Theme.Metrics.placeholderCardPad) {
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                    .accessibilityLabel("Loading trend history")
                Text("Loading trend history…")
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.fg2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }
}

#if DEBUG
/// The demo Trends screen with `metric` as the hero, dark, at the minimum page width. Its
/// sections read the screen's own state, so a preview shows the whole page, not one section.
@MainActor
func trendsPreview(_ metric: TrendSeries.Metric = .stability) -> some View {
    TrendsView(metric: metric)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 1400)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Trends: Stability hero") { trendsPreview() }
#endif
