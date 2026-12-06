import SwiftUI
import Charts

/// Hero feature — historical trends across 26 weeks of archived snapshots.
/// Differentiator vs. JamfDash, which only shows live state.
struct TrendsView: View {
    @Environment(WorkspaceStore.self) private var workspaceStore
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("defaultTrendRange") private var defaultTrendRangeRaw: String = TrendRange.w4.rawValue
    /// The small line in each metric pill (Settings › Data & Charts); off leaves the change,
    /// and the pill still opens the full chart.
    @AppStorage("trendPillMiniCharts") private var showsPillMiniCharts = true
    @AppStorage(ComparedChartSelection.storageKey) private var comparedStored = ""

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .largeTitle) private var heroMetricSize: CGFloat = 44
    /// Shared, navigation-surviving instance (see WorkspaceStore.trendStore) so
    /// re-entering Trends shows cached charts instantly instead of a cold scan.
    private var trendStore: TrendStore { workspaceStore.trendStore }
    @State private var bridge = CLIBridge()
    @State private var metric: TrendSeries.Metric = .stability
    /// Bumped to re-run the keyed load task (refresh, archive).
    @State private var reloadCount = 0
    @State private var range: TrendRange = .w4
    @State private var isArchiving = false
    @State private var isExporting = false

    private var trendPoints: [TrendPoint] {
        workspaceStore.demoMode
            ? TrendDemoSeries.points(for: metric, range: range, workspace: workspaceStore.profile)
            : trendStore.points(metric: metric)
    }

    private var values: [Double] {
        trendPoints.map(\.value)
    }

    private var trendDates: [Date] {
        trendPoints.map(\.date)
    }

    /// The workspace's `alerts:` levels on the shown figure; none in demo mode.
    private var alertLevels: [AlertLevel] {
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
    private var takeawayText: String? {
        guard metric != .mscpBandTrend, workspaceStore.chartStory.tellsTakeaway else { return nil }
        let run = workspaceStore.demoMode ? trendPoints : trendStore.comparablePoints(metric: metric)
        guard run.count >= 2, let first = run.first, let last = run.last else { return nil }
        return TrendChange.takeaway(
            label: metricLabel(metric), unit: metric.unit, first: first.value, last: last.value,
            since: first.date.formatted(.dateTime.month(.abbreviated).day()),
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
    private var statsRun: [TrendPoint] {
        workspaceStore.demoMode ? trendPoints : trendStore.comparablePoints(metric: metric)
    }

    /// Days in range where the shown figure's definition changed; none in demo mode.
    private var definitionChanges: [Date] {
        workspaceStore.demoMode ? [] : trendStore.definitionChangeDates(metric: metric)
    }

    private var chartDomain: ClosedRange<Date>? {
        if workspaceStore.demoMode {
            return TrendDemoSeries.chartDomain(
                for: metric, range: range, workspace: workspaceStore.profile)
        }
        return trendStore.chartDomain
    }

    /// The mSCP band series the hero chart stacks. In demo mode it is the demo
    /// fleet's, never the tenant's the shared store may still hold.
    private var mscpStackedSeries: [ChartSeries] {
        workspaceStore.demoMode
            ? TrendDemoSeries.mscpStackedSeries(range: range)
            : trendStore.mscpStackedSeries()
    }

    /// A metric's name as the pills show it: the configured compliance
    /// benchmark and EDR agent in place of the generic names.
    private func metricLabel(_ m: TrendSeries.Metric) -> String {
        return m.displayLabel(
            benchmarkLabel: workspaceStore.complianceBenchmarkLabel,
            edrAgentName: workspaceStore.edrAgentName,
            complianceIsProxy: complianceIsProxy,
            staleDays: workspaceStore.configState.staleRule.days
        )
    }

    /// The demo history is a benchmark's; a live one names the proxy when its newest figure is.
    private var complianceIsProxy: Bool {
        !workspaceStore.demoMode && trendStore.latestComplianceIsProxy
    }

    /// The compliance line's short name in the comparison chart, its legend and its descriptor.
    private var complianceSeriesName: String {
        complianceIsProxy ? metricLabel(.compliance)
            : workspaceStore.complianceBenchmarkLabel ?? L("Compliance")
    }

    private static func archivedSummaries(_ count: Int) -> String {
        (count == 1 ? L("\(count) archived summary") : L("\(count) archived summaries"))
    }

    private var chartYDomain: ClosedRange<Double> {
        // An alert level above every value still has to be on the chart.
        let shown = values + alertLevels.map(\.threshold)
        if metric.unit == "%", workspaceStore.chartStory.tellsTakeaway,
           let fitted = Self.fittedPercentDomain(shown) {
            return fitted
        }
        return Self.chartYDomain(metric: metric, values: shown)
    }

    /// The percentage axis's ticks: quarters on 0–100, else steps that fit the fitted span.
    private var percentTicks: [Double] {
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

    private func nearestPoint(to date: Date?) -> TrendPoint? {
        guard let date else { return nil }
        return trendPoints.min {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        }
    }

    /// Nil when the metric has no points in range.
    private func displayVal(_ selected: TrendPoint?) -> Double? {
        selected?.value ?? currentValue
    }

    /// The newest summary's figure; nil when that summary did not measure the metric, since
    /// the line's last point is then an older day (`TrendStore.currentPoints`).
    private var currentValue: Double? {
        workspaceStore.demoMode
            ? trendPoints.last?.value
            : trendStore.currentPoints(metric: metric).last?.value
    }

    private func displayDate(_ selected: TrendPoint?) -> String {
        let d = selected?.date ?? trendPoints.last?.date ?? Date()
        return SummaryJSONParser.dateFormatter.string(from: d)
    }

    private var startVal: Double { changeValues.first ?? 0 }
    private var endVal: Double { changeValues.last ?? 0 }

    /// The values the hero's change compares: for a metric whose definition can change (the
    /// Security Score, compliance, patch) only the days since it last changed.
    private var changeValues: [Double] { changeSeries(for: metric, values) }

    private func changeSeries(for m: TrendSeries.Metric, _ series: [Double]) -> [Double] {
        guard !workspaceStore.demoMode,
              let run = TrendStore.comparableValues(of: m, in: trendStore.filteredSummaries)
        else { return series }
        return run
    }
    private var delta: Double { endVal - startVal }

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

    private var heroChange: TrendChange? {
        Self.trendChange(metric: metric, series: changeValues, format: percentFormat)
    }

    private var heroChangeText: String {
        Self.heroChangeText(metric: metric, series: changeValues, format: percentFormat)
    }

    private func verdictColor(_ verdict: TrendChange.Verdict) -> Color {
        switch verdict {
        case .better: Theme.Colors.ok
        case .worse: Theme.Colors.danger
        case .neutral: Theme.Text.tertiary(contrast)
        }
    }

    /// "Apr 1 → Apr 25 · 12 weeks" — used as the hero header date-range pill.
    private var rangeBadgeText: String {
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
        Card(padding: 24) {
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

    // MARK: Empty State

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "chart.line.uptrend.xyaxis",
                title: L("No trend data yet"),
                message: L("Historical trends populate after 2+ scheduled runs."),
                primaryAction: EmptyStateAction(label: L("Go to Schedules"), icon: "calendar") {
                    NotificationCenter.default.post(
                        name: .navigateToTab,
                        object: nil,
                        userInfo: ["tab": Tab.schedules.rawValue]
                    )
                }
            )
        }
    }

    // MARK: Header

    private var heroHeader: some View {
        PageHeader(
            kicker: L("Trends · \(range.rawValue)"),
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigateToOverview() })],
            title: L("Historical Trends"),
            subtitle: L("Snapshot history · \(Self.snapshotCountText(trendDates.count))"),
            // The demo dataset is frozen on purpose; an age warning on it is noise.
            lastModified: workspaceStore.demoMode ? nil : trendStore.filteredSummaries.last?.parsedDate
        ) {
            HStack(spacing: 8) {
                SegmentedControl(
                    selection: $range,
                    options: TrendRange.allCases.map { ($0, $0.rawValue, nil) }
                )
                PNPButton(title: isExporting ? L("Exporting…") : L("Export PNG"), icon: "arrow.down.circle") {
                    Task { await exportChartPNG() }
                }
                .disabled(isExporting)
                .accessibilityLabel("Export \(metricLabel(metric)) trend chart as PNG")
                .help("Save the current trend chart as a PNG image")
            }
        }
    }

    private func navigateToOverview() {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: ["tab": Tab.overview.rawValue]
        )
    }

    /// Get trend points for a specific metric.
    private func points(for m: TrendSeries.Metric) -> [TrendPoint] {
        workspaceStore.demoMode
            ? TrendDemoSeries.points(for: m, range: range, workspace: workspaceStore.profile)
            : trendStore.points(metric: m)
    }

    // MARK: Metric picker pills

    private var metricPicker: some View {
        FlowLayout(spacing: 8) {
            ForEach(availableMetrics) { m in
                metricPill(m)
            }
        }
    }

    /// Filter available metrics based on data availability.
    /// .mscpBandTrend only appears when mSCP band history exists.
    /// .securityScore only appears when security score data exists.
    /// The demo fleet has both series, and they show in demo mode even when
    /// the shared store holds no live history.
    private var availableMetrics: [TrendSeries.Metric] {
        workspaceStore.availableMetrics.filter { metric in
            // Offered where a day carries the metric: the demo workspace's series, or a live
            // history by device type.
            if metric.isMobile || metric.isProtect || metric.isSecurityCloud
                || metric.isServerHealth || metric.isDeployment {
                return workspaceStore.demoMode
                    ? !points(for: metric).isEmpty : trendStore.offers(metric)
            }
            guard workspaceStore.demoMode || trendStore.offers(metric) else { return false }
            switch metric {
            case .mscpBandTrend:
                return workspaceStore.demoMode || trendStore.hasMSCPBandHistory
            case .securityScore:
                return !points(for: .securityScore).isEmpty
            case .stale, .osCurrent:
                // School records these only for Macs, and OS currency only with a feed.
                return !workspaceStore.isSchoolWorkspace || !points(for: metric).isEmpty
            default:
                return true
            }
        }
    }

    private func metricPill(_ m: TrendSeries.Metric) -> some View {
        let series: [Double]
        let sparkValues: [Double]

        series = points(for: m).map(\.value)
        sparkValues = Self.sparklineValues(series)

        let change = Self.trendChange(
            metric: m, series: changeSeries(for: m, series), format: percentFormat)
        let verdict = change?.verdict ?? .neutral
        let isActive = metric == m
        let color = Color(hex: m.colorHex)
        let isBadTrend = verdict == .worse

        return Button {
            withMotionSafeAnimation(.snappy(duration: 0.25)) { metric = m }
        } label: {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(metricLabel(m))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                Text(Self.pillDeltaText(
                    metric: m, series: changeSeries(for: m, series), format: percentFormat))
                    .font(Theme.Fonts.mono(10.5, weight: .semibold))
                    .foregroundStyle(verdictColor(verdict))
                if showsPillMiniCharts, sparkValues.count >= 2 {
                    Sparkline(
                        values: sparkValues,
                        color: verdict == .neutral ? Theme.Colors.gold : verdictColor(verdict),
                        domain: Self.chartYDomain(metric: m, values: series)
                    )
                    .frame(width: 40, height: 18)
                    .opacity(0.85)
                }
            }
            // The sparkline's height, so a pill without one (under two points) matches its row.
            .frame(minHeight: 18)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? color.opacity(0.14) : Color.white.opacity(0.03))
                    if isBadTrend {
                        LayerPulse(spec: .init(
                            circle: false, cornerRadius: 8, color: Theme.Colors.danger,
                            fromOpacity: 0.04, toOpacity: 0.12, duration: 1.4, autoreverses: true))
                    }
                }
            )
            .overlay(alignment: .leading) {
                // Animated left-edge accent bar that slides in on selection.
                if isActive {
                    Rectangle()
                        .fill(color)
                        .frame(width: 2)
                        .padding(.vertical, 4)
                        .clipShape(RoundedRectangle(cornerRadius: 1, style: .continuous))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? color : Theme.Colors.hairlineStrong, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.metricPillAccessibilityLabel(
            label: metricLabel(m), metric: m, series: changeSeries(for: m, series),
            format: percentFormat
        ))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help("Show \(metricLabel(m)) trend")
    }

    // MARK: Hero chart

    /// The delta, plus the range pill when asked.
    @ViewBuilder
    private func heroIdleDetail(showsRange: Bool) -> some View {
        // With no points there is no change to report; the range pill says "No snapshots".
        if !values.isEmpty, currentValue == nil {
            Text("Not in the newest summary")
                .font(Theme.Fonts.mono(14, weight: .semibold))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .lineLimit(1)
        } else if !values.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: heroChange?.symbol ?? "minus")
                    .font(.system(size: 11, weight: .bold))
                Text(heroChangeText)
                    .lineLimit(1)
            }
            .font(Theme.Fonts.mono(14, weight: .semibold))
            .foregroundStyle(verdictColor(heroChange?.verdict ?? .neutral))
            .fixedSize(horizontal: true, vertical: false)
        }
        if showsRange {
            Pill(text: rangeBadgeText, tone: .muted)
        }
    }

    /// Number plus the delta (idle) or hovered date; the range pill joins only when asked.
    private func heroValueRow(showsRange: Bool, selected: TrendPoint?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Self.metricValueText(displayVal(selected), unit: metric.unit))
                .font(Theme.Fonts.serif(heroMetricSize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: delta < 0))
                .motionSafeAnimation(.snappy(duration: 0.35), value: displayVal(selected))
                .fixedSize()

            if selected == nil {
                heroIdleDetail(showsRange: showsRange)
            } else {
                // The hidden idle detail keeps the row as wide as it is idle, so hovering
                // cannot make ViewThatFits pick the other arrangement and move the chart.
                ZStack(alignment: .leadingFirstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        heroIdleDetail(showsRange: showsRange)
                    }
                    .hidden()
                    Text("at \(displayDate(selected))")
                        .font(Theme.Fonts.mono(14, weight: .semibold))
                        .foregroundStyle(Theme.Colors.goldBright)
                        .lineLimit(1)
                }
            }
        }
    }

    private func heroChart(selection: Binding<Date?>) -> some View {
        let selectedPoint = nearestPoint(to: selection.wrappedValue)
        // Once, not per point: the chart below builds its marks for every day in range.
        let label = metricLabel(metric)
        return Card(padding: 22) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Kicker(text: label)
                        // The range pill drops under the number only when the one-line row
                        // does not fit, so the wide layout is unchanged.
                        ViewThatFits(in: .horizontal) {
                            heroValueRow(showsRange: true, selected: selectedPoint)
                            VStack(alignment: .leading, spacing: 6) {
                                heroValueRow(showsRange: false, selected: selectedPoint)
                                // Hidden, not removed, on hover so the chart below stays put.
                                Pill(text: rangeBadgeText, tone: .muted)
                                    .opacity(selectedPoint == nil ? 1 : 0)
                                    .accessibilityHidden(selectedPoint != nil)
                            }
                        }
                    }
                    // Without this the outer row offers the left block half its width, and the
                    // number is the only child in it that can give ground.
                    .layoutPriority(1)
                    Spacer()
                    // At annotated the facts row gives the high, low and average with dates.
                    if storyHighlights == nil {
                    VStack(alignment: .trailing, spacing: 6) {
                        Kicker(text: L("Min · Max · Avg"))
                        // Over the days measured as the newest day was, as the takeaway reads.
                        let run = statsRun
                        let stats = Self.valueStats(run.map(\.value))
                        HStack(spacing: 14) {
                            Text(Self.metricValueText(stats?.min, unit: metric.unit))
                            Text(Self.metricValueText(stats?.max, unit: metric.unit))
                            Text(Self.metricValueText(stats?.avg, unit: metric.unit))
                        }
                        .font(Theme.Fonts.mono(12))
                        .foregroundStyle(Theme.Colors.fg2)
                        if run.count < trendPoints.count, let first = run.first {
                            Text("since \(first.date.formatted(.dateTime.month(.abbreviated).day()))")
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                    .fixedSize()
                    }
                }

                if metric == .mscpBandTrend, !workspaceStore.demoMode, trendStore.mscpBaselineNames.count > 1 {
                    HStack {
                        Spacer()
                        mscpBaselinePicker
                    }
                }

                if let takeawayText {
                    Text(takeawayText)
                        .font(.callout)
                        .foregroundStyle(Theme.Colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let facts = storyFacts
                if !facts.isEmpty {
                    TrendStoryFactsRow(facts: facts)
                }

                scoreDefinitionCaption

                // Swift Charts line + area mark OR stacked area for mSCP bands
                if let domain = chartDomain {
                    Chart {
                        if metric == .mscpBandTrend {
                            // Stacked area chart for mSCP compliance bands.
                            // Series identity (`by:`) is what makes Charts stack correctly —
                            // a constant foregroundStyle collapses every band into one mass.
                            let stackedSeries = mscpStackedSeries
                            ForEach(stackedSeries, id: \.label) { series in
                                ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
                                    AreaMark(
                                        x: .value("Date", point.date),
                                        y: .value("Count", point.value),
                                        stacking: .standard
                                    )
                                    .foregroundStyle(by: .value("Band", series.label))
                                    .interpolationMethod(.linear)
                                    .accessibilityLabel("\(series.label): \(Int(point.value)) devices")
                                }
                            }
                        } else {
                            // Standard line + area chart for other metrics
                            // The area starts at the axis floor, not 0: Charts does not clip marks
                            // to the plot, so a floor above 0 let the fill run down over the card.
                            let areaFloor = chartYDomain.lowerBound
                            // Each segment is its own series, so a gap in the history breaks the
                            // line instead of a curve being drawn through weeks with no data.
                            let changes = definitionChanges
                            let segments = Self.lineSegmentIndices(trendPoints.map(\.date),
                                                                   breaks: changes)
                            TrendStoryMarks(
                                points: trendPoints, segments: segments, changes: changes,
                                labelled: Self.labelledDefinitionChanges(
                                    changes, domain: chartDomain),
                                alertLevels: alertLevels, unit: metric.unit,
                                shadesAlerts: workspaceStore.chartStory.tellsTakeaway, label: label,
                                ruleColour: Theme.Colors.fg2,
                                textColour: Theme.Text.tertiary(contrast))
                            highlightMarks(label: label)
                            ForEach(Array(trendPoints.enumerated()), id: \.offset) { idx, point in
                                let segment = segments[safe: idx] ?? 0
                                // A fill down to a fitted floor would read as a share of the
                                // whole, so only an axis from zero is filled.
                                if areaFloor == 0 {
                                AreaMark(x: .value("Date", point.date),
                                         yStart: .value(label, areaFloor),
                                         yEnd: .value(label, point.value),
                                         series: .value("Segment", segment))
                                    .foregroundStyle(LinearGradient(
                                        colors: [Color(hex: metric.colorHex).opacity(0.14),
                                                 Color(hex: metric.colorHex).opacity(0.0)],
                                        startPoint: .top, endPoint: .bottom
                                    ))
                                    .interpolationMethod(.linear)
                                }
                                LineMark(x: .value("Date", point.date),
                                         y: .value(label, point.value),
                                         series: .value("Segment", segment))
                                    .foregroundStyle(Color(hex: metric.colorHex))
                                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                    .interpolationMethod(.linear)
                                    // Always-visible dots; a one-day segment has no line
                                    // but keeps its dot.
                                    .filledSymbol(.circle, color: Color(hex: metric.colorHex),
                                                  area: 36)
                            }
                        }

                        // Selection indicator (single-series metrics only —
                        // .mscpBandTrend renders multiple series and has no one
                        // "the" value to highlight)
                        if metric != .mscpBandTrend {
                            if let selectedPoint {
                                RuleMark(x: .value("Selected", selectedPoint.date))
                                    .foregroundStyle(Theme.Colors.hairlineStrong)
                                    .offset(y: -10)
                                    .zIndex(-1)

                                PointMark(x: .value("Selected", selectedPoint.date),
                                          y: .value(label, selectedPoint.value))
                                    .foregroundStyle(Color(hex: metric.colorHex))
                                    .symbolSize(100)
                                    .annotation(position: .top, spacing: 8) {
                                        Text(Self.metricValueText(selectedPoint.value, unit: metric.unit))
                                            .font(Theme.Fonts.mono(12, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Theme.Colors.winBG2)
                                            .clipShape(.rect(cornerRadius: 4))
                                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(hex: metric.colorHex), lineWidth: 1))
                                    }
                            } else if let lastPoint = trendPoints.last {
                                PointMark(x: .value("Date", lastPoint.date),
                                          y: .value(label, lastPoint.value))
                                    .foregroundStyle(Color(hex: metric.colorHex))
                                    .symbolSize(60)
                            }
                        }
                    }
                    // Inset so the first and last point markers clear the y-axis labels and the
                    // plot edge; the band chart has no markers and fills the full width.
                    .chartXScale(
                        domain: domain,
                        range: .plotDimension(padding: metric == .mscpBandTrend ? 0 : 10)
                    )
                    .chartYScale(domain: chartYDomain)
                    .chartXSelection(value: selection)
                    .chartXAxis {
                        trendXAxisMarks(for: range)
                    }
                    .chartYAxis {
                        if metric.unit == "%" {
                            AxisMarks(position: .leading, values: percentTicks) {
                                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                                AxisValueLabel().font(.caption.monospaced())
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        } else {
                            AxisMarks(position: .leading) {
                                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                                AxisValueLabel().font(.caption.monospaced())
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        }
                    }
                    .chartForegroundStyleScale(
                        domain: mscpBandChartScale.labels,
                        range: mscpBandChartScale.colors
                    )
                    .chartLegend(heroLegendVisibility)
                    .overlay {
                        if trendPoints.isEmpty, metric != .mscpBandTrend {
                            Text("No snapshot in this range records \(label).")
                                .font(.callout)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                    .frame(height: 260)
                    .motionSafeAnimation(.snappy(duration: 0.35), value: metric)
                    .accessibilityLabel(Self.metricTrendChartLabel(label))
                    .accessibilityChartDescriptor(TrendLineChartDescriptor(
                        title: L("\(label) Trend"),
                        seriesName: label,
                        dates: trendPoints.map(\.date),
                        values: trendPoints.map(\.value),
                        unit: metric.unit,
                        percentFormat: percentFormat
                    ))
                } else {
                    ProgressView().frame(height: 260)
                        .accessibilityLabel("Loading trend chart")
                }

                Divider().background(Theme.Colors.hairline)

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Rectangle().fill(Color(hex: metric.colorHex)).frame(width: 14, height: 2)
                        Text(Self.snapshotCadenceLabel(trendDates)).font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.system(size: 11))
                        Text("\(Self.archivedSummaries(trendDates.count))").font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    PNPButton(title: L("Open in Finder"), icon: "folder", style: .ghost, size: .sm) {
                        openSummariesFolder()
                    }
                    .disabled(workspaceStore.demoMode)
                    .help(workspaceStore.demoMode
                          ? Self.demoSummariesFolderHelp
                          : "Open the summaries directory where archived summary.json snapshots live.")
                }
            }
        }
    }

    // MARK: AI insight

    /// macOS 27, opt-in: how the offered metrics moved over the selected range. The card
    /// hides itself while `ai.enabled` is off; the input is built only where it can show.
    @ViewBuilder
    private var aiInsightCard: some View {
        if AIInsightCard.isOffered(demoMode: workspaceStore.demoMode) {
            TrendsAIInsightCard(
                trendStore: trendStore,
                benchmarkLabel: workspaceStore.complianceBenchmarkLabel,
                edrAgentName: workspaceStore.edrAgentName,
                staleDays: workspaceStore.configState.staleRule.days,
                metrics: workspaceStore.availableMetrics)
        }
    }

    // MARK: Comparison row (stacked bands + multi-line)

    /// `complianceBandCard` (and its "Pass (0) · Low (1–10) · …" band legend)
    /// only makes sense while the mSCP band metric is the hero selection —
    /// showing it under Stability Index or Active Devices reads as a leftover
    /// legend for an unrelated chart. `securityPostureCard` is a general
    /// comparison reference and stays visible regardless of hero selection.
    private var comparisonRow: some View {
        Group {
            if metric == .mscpBandTrend {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        complianceBandCard
                        securityPostureCard
                    }
                    VStack(spacing: 16) {
                        complianceBandCard
                        securityPostureCard
                    }
                }
            } else if !workspaceStore.isSchoolWorkspace {
                securityPostureCard
            }
        }
    }

    private var complianceBandCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Compliance Distribution Over Time"))
                        Text(complianceBandCardSubtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    if !workspaceStore.demoMode, trendStore.mscpBaselineNames.count > 1 {
                        mscpBaselinePicker
                    }
                }
                if workspaceStore.demoMode {
                    stackedBandsChart
                    complianceBandLegend
                } else if trendStore.hasMSCPBandHistory {
                    liveBandsChart
                    liveBandsLegend
                    if !trendStore.salvagedBandDates.isEmpty {
                        salvagedDataCaption
                    }
                } else {
                    complianceBandUnavailable
                }
            }
        }
    }

    /// Subtitle tracks the selected baseline once more than one exists. The
    /// demo has one; a tenant's baseline names the store still holds must not
    /// reach a demo screen.
    private var complianceBandCardSubtitle: String {
        guard !workspaceStore.demoMode,
              let name = trendStore.primaryMSCPBaseline,
              trendStore.mscpBaselineNames.count > 1 else {
            return L("Devices grouped by failed-rule count, weekly")
        }
        return L("\(name) · devices grouped by failed-rule count, weekly")
    }

    /// Compact baseline switcher — visible only when multiple mSCP/STIG
    /// baselines are present. Styled to match the sm/ghost buttons in this file.
    private var mscpBaselinePicker: some View {
        Menu {
            ForEach(trendStore.mscpBaselineNames, id: \.self) { name in
                Button {
                    trendStore.selectMSCPBaseline(name)
                } label: {
                    if name == trendStore.primaryMSCPBaseline {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.indent").font(.system(size: 10, weight: .semibold))
                Text(trendStore.primaryMSCPBaseline ?? L("Baseline"))
                    .font(.callout.weight(.medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .foregroundStyle(Theme.Colors.fg2)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("mSCP baseline")
        .accessibilityValue(trendStore.primaryMSCPBaseline ?? L("None selected"))
        .help("Switch which compliance baseline this chart shows")
    }

    private var securityPostureCard: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Security Posture · Compared"))
                        Text(Self.namesList(comparedLines.map(comparedName)))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    comparedLinesMenu
                }
                multilineComparisonChart
                FlowLayout(spacing: 14) {
                    ForEach(Array(drawnComparedLines.enumerated()), id: \.element) { index, metric in
                        comparedLegendItem(metric, position: index)
                    }
                }
            }
        }
    }

    // MARK: Compared chart lines

    /// The percentage metrics this workspace's Trends offers, for the Compared chart's menu.
    private var comparedChoices: [TrendSeries.Metric] {
        availableMetrics.filter { $0.unit == "%" }
    }

    private var comparedLines: [TrendSeries.Metric] {
        ComparedChartSelection.lines(stored: comparedStored, offered: comparedChoices)
    }

    /// The chosen lines that have a point in range; one with none is left out, never drawn at 0.
    private var drawnComparedLines: [TrendSeries.Metric] {
        comparedLines.filter { !points(for: $0).isEmpty }
    }

    private func comparedName(_ metric: TrendSeries.Metric) -> String {
        metric == .compliance ? complianceSeriesName : metricLabel(metric)
    }

    /// Each line's colour and point shape go by its place in the chosen list, so any four
    /// lines differ by both.
    private func comparedColor(position: Int) -> Color {
        let slot = ComparedChartSelection.slots[position % ComparedChartSelection.slots.count]
        return Color(hex: ChartPalette.hex(slot: slot, scheme: .dark))
    }

    /// Whether `date` falls on the same day as the newest of `dates`.
    nonisolated static func isOnNewestDay(_ date: Date, of dates: [Date]) -> Bool {
        guard let newest = dates.max() else { return true }
        return Calendar.current.isDate(date, inSameDayAs: newest)
    }

    private static let comparedSymbols: [BasicChartSymbolShape] = [.circle, .square, .triangle, .diamond]
    private static let comparedSymbolNames = ["circle.fill", "square.fill", "triangle.fill", "diamond.fill"]

    private func comparedLegendItem(_ metric: TrendSeries.Metric, position: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: Self.comparedSymbolNames[position % Self.comparedSymbolNames.count])
                .font(.system(size: 8))
                .foregroundStyle(comparedColor(position: position))
                .accessibilityHidden(true)
            Text(comparedName(metric)).font(.caption).foregroundStyle(Theme.Colors.fg2)
            // The latest figure, so lines drawn on top of each other still read apart; a line
            // that stopped before the chart's newest day has none, never its old figure.
            if let last = points(for: metric).last {
                let newest = comparedLines.compactMap { points(for: $0).last?.date }
                Text(Self.isOnNewestDay(last.date, of: newest) ? percentFormat.text(last.value) : "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private var comparedLinesMenu: some View {
        let lines = comparedLines
        return Menu {
            ForEach(comparedChoices) { metric in
                let chosen = lines.contains(metric)
                Button {
                    comparedStored = ComparedChartSelection.serialize(
                        ComparedChartSelection.toggling(metric, in: lines))
                } label: {
                    if chosen { Label(comparedName(metric), systemImage: "checkmark") }
                    else { Text(comparedName(metric)) }
                }
                .disabled(chosen ? lines.count == 1 : lines.count >= ComparedChartSelection.limit)
            }
            Divider()
            Button(L("Use the default figures")) { comparedStored = "" }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line").font(.system(size: 10, weight: .semibold))
                Text("Figures").font(.callout.weight(.medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .foregroundStyle(Theme.Colors.fg2)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Figures in the comparison chart")
        .help(L("Choose up to \(ComparedChartSelection.limit) figures to compare"))
    }

    /// A list of names as the reader's language joins them ("A, B and C").
    nonisolated static func namesList(_ names: [String]) -> String {
        ListFormatter.localizedString(byJoining: names)
    }

    /// `points` split where `changes` start a new definition, so no line joins two of them.
    nonisolated static func segments(_ points: [TrendPoint], at changes: [Date]) -> [[TrendPoint]] {
        var segments: [[TrendPoint]] = [[]]
        var pending = changes.sorted()
        for point in points.sorted(by: { $0.date < $1.date }) {
            if let next = pending.first, point.date >= next, !(segments.last?.isEmpty ?? true) {
                segments.append([])
            }
            pending.removeAll { point.date >= $0 }
            segments[segments.count - 1].append(point)
        }
        return segments.filter { !$0.isEmpty }
    }

    private var complianceBandLegend: some View {
        HStack(spacing: 14) {
            ForEach(DemoData.complianceBands) { band in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(hex: band.colorHex))
                        .frame(width: 10, height: 10)
                    Text(band.label).font(.caption).foregroundStyle(Theme.Colors.fg2)
                    Text(band.range).font(Theme.Fonts.mono(10.5)).foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private var complianceBandUnavailable: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "chart.bar.doc.horizontal",
                title: L("Compliance band history unavailable"),
                message: L("No ea-results snapshots or summary band data found. Run a collect to populate.")
            )
        }
    }

    /// Salvaged-day markers for `liveBandsChart` — a small triangle above the
    /// stack at each date recovered from a truncated ea-results file, so a
    /// partial-fleet day is never mistaken for real fleet change. Y-position is
    /// the summed stack height (banded total) at that date, from `stackedSeries`
    /// so it never falls out of sync with what's actually plotted.
    private func salvageMarkers(stackedSeries: [ChartSeries]) -> [(date: Date, stackTop: Double)] {
        let salvaged = trendStore.salvagedBandDates
        guard !salvaged.isEmpty else { return [] }
        var totals: [Date: Double] = [:]
        for series in stackedSeries {
            for point in series.points where salvaged.contains(point.date) {
                totals[point.date, default: 0] += point.value
            }
        }
        return totals.map { (date: $0.key, stackTop: $0.value) }
    }

    /// Live stacked-area chart built from `trendStore.mscpStackedSeries()`.
    /// Mirrors the hero chart's mSCP band rendering (AreaMark, stacking: .standard).
    private var liveBandsChart: some View {
        Group {
            if let domain = trendStore.bandChartDomain {
                let stackedSeries = trendStore.mscpStackedSeries()
                Chart {
                    ForEach(stackedSeries, id: \.label) { series in
                        ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
                            AreaMark(
                                x: .value("Date", point.date),
                                y: .value("Count", point.value),
                                stacking: .standard
                            )
                            .foregroundStyle(by: .value("Band", series.label))
                            .interpolationMethod(.linear)
                            .accessibilityLabel("\(series.label): \(Int(point.value)) devices")
                        }
                    }
                    ForEach(salvageMarkers(stackedSeries: stackedSeries), id: \.date) { marker in
                        PointMark(
                            x: .value("Date", marker.date),
                            y: .value("Count", marker.stackTop)
                        )
                        .symbolSize(0)
                        .annotation(position: .top, spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.Colors.warn)
                                .accessibilityLabel("Partial data (salvaged snapshot)")
                        }
                    }
                }
                .chartXScale(domain: domain)
                .chartXAxis { trendXAxisMarks(for: range) }
                .chartYAxis {
                    AxisMarks(position: .leading) {
                        AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                        AxisValueLabel().font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
                .chartForegroundStyleScale(
                    domain: mscpBandChartScale.labels,
                    range: mscpBandChartScale.colors
                )
                // liveBandsLegend below renders the manual legend for this chart.
                .chartLegend(.hidden)
                .frame(height: 200)
                .accessibilityLabel(Self.complianceTrendChartLabel)
            } else {
                complianceBandUnavailable
            }
        }
    }

    /// Label/color arrays for `.chartForegroundStyleScale`, derived once from
    /// the selected baseline's series so both band charts share one mapping.
    /// Falls back to a single neutral entry when no series exist yet (Charts
    /// requires a non-empty domain/range even before data loads).
    private var mscpBandChartScale: (labels: [String], colors: [Color]) {
        let series = mscpStackedSeries
        guard !series.isEmpty else { return ([L("Band")], [Theme.Colors.fg2]) }
        return (series.map(\.label), series.map { Color(cgColor: $0.color) })
    }

    /// The markers that carry a label: markers within a fifth of the shown range of the last
    /// labelled one share its label, about the label's width at the narrowest page.
    nonisolated static func labelledDefinitionChanges(
        _ changes: [Date], domain: ClosedRange<Date>?
    ) -> Set<Int> {
        guard let domain, domain.upperBound > domain.lowerBound else {
            return changes.isEmpty ? [] : [0]
        }
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        return ChartRenderer.labelledMarkers(
            changes.map { CGFloat($0.timeIntervalSince(domain.lowerBound) / span) },
            labelWidth: 0.2)
    }

    /// `charts.story: annotated`: the line's high and low and its largest move between two
    /// joined points. nil below that level, for the band chart and for a flat line.
    private var storyHighlights: TrendHighlights? {
        guard workspaceStore.chartStory.annotates, metric != .mscpBandTrend else { return nil }
        let segments = Self.lineSegmentIndices(trendPoints.map(\.date), breaks: definitionChanges)
        return TrendHighlights.compute(
            trendPoints.map { TrendHighlights.Point(date: $0.date, value: $0.value) },
            segments: segments)
    }

    /// Shapes only: the words are in the facts row above the chart (`storyFacts`), where they
    /// cannot collide on a flat line. Each shape matches its fact's swatch.
    @ChartContentBuilder
    private func highlightMarks(label: String) -> some ChartContent {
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
    private var storyFacts: [TrendStoryFact] {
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
    private var scoreDefinitionCaption: some View {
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
    private var heroLegendVisibility: Visibility {
        metric == .mscpBandTrend ? .automatic : .hidden
    }

    /// Band legend for the live stacked-area chart.
    private var liveBandsLegend: some View {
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
    private var salvagedDataCaption: some View {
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

    private var stackedBandsChart: some View {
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

    private var multilineComparisonChart: some View {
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
    private func trendXAxisMarks(for range: TrendRange) -> some AxisContent {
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
    private func series(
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

    // MARK: Snapshot archive (timeline of weekly bars)

    private var snapshotArchive: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Snapshot Archive"))
                        HStack(spacing: 4) {
                            Text("snapshots/summaries/")
                                .font(Theme.Fonts.mono(11.5))
                            Text("· \(Self.archivedSummaries(trendDates.count)) · one per day, written by collect")
                        }
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        PNPButton(title: L("Show in Finder"), icon: "folder", size: .sm) {
                            openSummariesFolder()
                        }
                        .disabled(workspaceStore.demoMode)
                        .help(workspaceStore.demoMode
                              ? Self.demoSummariesFolderHelp
                              : "Open the archived summaries folder so you can inspect or copy snapshot JSON.")
                        PNPButton(
                            title: isArchiving ? L("Archiving…") : L("Archive now"),
                            icon: isArchiving ? "hourglass" : "icloud.and.arrow.up",
                            style: .gold,
                            size: .sm
                        ) {
                            Task { await archiveNow() }
                        }
                        .disabled(isArchiving || workspaceStore.demoMode)
                    }
                }

                let currentMetricValues = values
                let lastIdx = currentMetricValues.indices.last
                let rangeMax = max(currentMetricValues.max() ?? 1.0, 1.0)
                HStack(spacing: 4) {
                    ForEach(Array(trendDates.enumerated()), id: \.offset) { idx, date in
                        let isLatest = idx == lastIdx
                        let v = currentMetricValues[safe: idx] ?? 0
                        let h = 4 + (v / rangeMax) * 36
                        TrendsArchiveBar(
                            date: date, value: v, height: h, isLatest: isLatest, unit: metric.unit)
                    }
                }
                .frame(height: 56)
                .padding(.vertical, 8)
                .motionSafeAnimation(.spring(response: 0.4, dampingFraction: 0.8), value: metric)

                Divider().background(Theme.Colors.hairline)
                HStack {
                    Text(SummaryJSONParser.dateFormatter.string(from: trendDates.first ?? Date()))
                    Spacer()
                    Text(SummaryJSONParser.dateFormatter.string(from: trendDates[safe: trendDates.count / 2] ?? Date()))
                    Spacer()
                    Text("\(SummaryJSONParser.dateFormatter.string(from: trendDates.last ?? Date())) · latest")
                        .foregroundStyle(Theme.Colors.goldBright)
                }
                .font(Theme.Fonts.mono(10.5))
                .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }
    // MARK: Archive

    private static var demoSummariesFolderHelp: String {
        L("Demo summaries are not on disk. Opening their folder needs a live profile.")
    }

    /// Opens the archived summaries folder. Never in demo mode: the demo's
    /// summaries are not on disk, and its profile's name could match a real
    /// workspace's folder.
    private func openSummariesFolder() {
        guard !workspaceStore.demoMode else { return }
        if let dir = try? WorkspacePaths.summariesDir(for: workspaceStore.profile) {
            SystemActions.openFolder(dir)
        }
    }

    private func archiveNow() async {
        // Collecting runs jamf-cli against the selected profile, a fictional
        // one in demo mode; the button is disabled there too.
        guard !workspaceStore.demoMode else { return }
        let profile = workspaceStore.profile
        guard workspaceStore.beginReportRun(for: profile) else { return }
        defer { workspaceStore.clearRunInProgress(for: profile) }
        isArchiving = true
        workspaceStore.globalStatus = "collect + generate · \(profile)"
        // Status-bar race guard — see AuditView.runAudit comment.
        do {
            let exit = try await bridge.collectThenGenerate(profile: profile) { [weak workspaceStore] line in
                Task { @MainActor in
                    guard let workspaceStore, self.isArchiving else { return }
                    workspaceStore.globalStatus = line.text
                }
            }
            isArchiving = false
            workspaceStore.globalStatus = nil
            if exit == 0 {
                workspaceStore.toast = Toast(message: L("Archive generated successfully"), style: .success)
                // Archive just wrote new files on the same profile — force a
                // re-scan, off-main like every other load (a sync reload here
                // was the last surviving main-thread scan).
                reloadCount += 1
            } else {
                workspaceStore.toast = Toast(message: L("Archive failed · exit \(exit)"), style: .danger)
            }
        } catch {
            isArchiving = false
            workspaceStore.globalStatus = nil
            // The bridge logs a refusal itself, as a notice.
            if !CLIBridgeError.isCollectRefusal(error) {
                AppLogger.cli.error("collectThenGenerate failed: \(error, privacy: .private)")
            }
            workspaceStore.toast = Self.archiveFailureToast(error)
        }
    }

    /// A scheduled run holding the tick lock, or another collect running, is a refusal, shown
    /// as information.
    nonisolated static func archiveFailureToast(_ error: Error) -> Toast {
        WorkspaceStore.collectFailureToast(error, operation: L("Archive"))
    }

    // MARK: Export PNG

    @MainActor
    private func exportChartPNG() async {
        isExporting = true
        defer { isExporting = false }

        let pts = trendPoints
        let m = metric
        let dom = chartDomain
        let changes = definitionChanges
        let levels = alertLevels

        var subtitle: String?
        if let first = pts.first, let last = pts.last {
            let f = SummaryJSONParser.dateFormatter
            subtitle = first.date == last.date
                ? L("\(f.string(from: first.date)) · 1 snapshot")
                : L("\(f.string(from: first.date)) → \(f.string(from: last.date)) · \(pts.count) snapshots")
        }

        // The image leads with the same takeaway the hero shows.
        if m == metric, let takeawayText, let range = subtitle {
            subtitle = "\(takeawayText) \(range)"
        }

        let label = metricLabel(m)
        let exportResult = DashboardChartExport.run(
            title: label,
            subtitle: subtitle,
            suggestedFilename: DashboardChartExport.filename(for: metricLabel(m), profile: workspaceStore.profile),
            percentFormat: percentFormat
        ) {
            ChartExportView(trendPoints: pts, metric: m, domain: dom, axisLabel: label,
                            definitionChanges: changes, alertLevels: levels,
                            shadesAlerts: workspaceStore.chartStory.tellsTakeaway)
        }

        if case .failure(let error) = exportResult {
            workspaceStore.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    // MARK: - Chart accessibility labels (WCAG 1.1.1 / 4.1.2)

    /// VoiceOver container label for the hero metric trend chart. `nonisolated`
    /// so unit tests can call it without inheriting View `@MainActor` isolation.
    nonisolated static func metricTrendChartLabel(_ displayLabel: String) -> String {
        L("\(displayLabel) trend over time")
    }

    /// VoiceOver container label for the stacked compliance-band chart.
    nonisolated static var complianceTrendChartLabel: String { L("Compliance trend") }

    /// VoiceOver container label for the comparison chart, naming the lines it draws.
    nonisolated static func comparisonChartLabel(_ names: [String]) -> String {
        L("Comparison of \(namesList(names))")
    }
}


// MARK: - Helpers


extension Array {
    subscript(safe idx: Int) -> Element? { indices.contains(idx) ? self[idx] : nil }
}

enum TrendDemoSeries {
    static let dates: [Date] =
        DemoData.trendDates.compactMap { SummaryJSONParser.dateFormatter.date(from: $0) }

    /// `workspace`'s demo series; meridian-prod's by default, which the band charts read.
    static func values(
        for metric: TrendSeries.Metric, workspace: String = DemoData.org.profile
    ) -> [Double] {
        DemoData.trends(for: workspace)[metric] ?? []
    }

    static func points(
        for metric: TrendSeries.Metric, range: TrendRange,
        workspace: String = DemoData.org.profile
    ) -> [TrendPoint] {
        points(dates: dates, values: values(for: metric, workspace: workspace), range: range)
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
        let totals = values(for: .mscpBandTrend)
        let passShares = values(for: .compliance)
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
        workspace: String = DemoData.org.profile
    ) -> ClosedRange<Date>? {
        let points = points(for: metric, range: range, workspace: workspace)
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
private struct TrendStoryMarks: ChartContent {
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

struct ChartExportView: View {
    @Environment(\.percentFormat) private var percentFormat
    let trendPoints: [TrendPoint]
    let metric: TrendSeries.Metric
    let domain: ClosedRange<Date>?
    /// The metric's name as the screen shows it (configured benchmark, agent).
    let axisLabel: String
    /// The hero's definition changes and alert levels, drawn the same way.
    let definitionChanges: [Date]
    let alertLevels: [AlertLevel]
    let shadesAlerts: Bool

    private struct ExportPoint: Identifiable {
        let index: Int
        let date: Date
        let value: Double
        var id: Int { index }
    }

    private var points: [ExportPoint] {
        trendPoints.enumerated().map { idx, pt in ExportPoint(index: idx, date: pt.date, value: pt.value) }
    }

    private var isPercentMetric: Bool { metric.unit == "%" }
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
        let segments = TrendsView.lineSegmentIndices(points.map(\.date), breaks: definitionChanges)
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
                    Text(formatValue(lastPoint.value))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.Chart.textPrimary)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .stroke(Color(hex: metric.colorHex), lineWidth: 1))
                }
            }
        }
        // Inset so the first and last points are not cut in half by the clipped plot.
        .chartXScale(domain: yDomain, range: .plotDimension(padding: 12))
        .chartYScale(domain: yValueDomain)
        .chartXAxis {
            AxisMarks(values: tickDates) { value in
                AxisGridLine().foregroundStyle(Theme.Chart.borders)
                AxisTick().foregroundStyle(Theme.Chart.gridLines)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(SummaryJSONParser.dateFormatter.string(from: date))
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

    private func formatValue(_ value: Double) -> String {
        isPercentMetric ? percentFormat.text(value) : "\(Int(value.rounded()))"
    }

    private func formatAxisValue(_ value: Double) -> String {
        isPercentMetric ? "\(Int(value.rounded()))%" : "\(Int(value.rounded()))"
    }
}

/// The Trends screen's AI card, in a view of its own: a chart hover redraws the screen, and
/// with nothing here changed SwiftUI does not run this body again, so the input is not
/// rebuilt; `AIInsightCard` builds it only while the card shows. Live profiles only, so the
/// points are the store's.
private struct TrendsAIInsightCard: View {
    let trendStore: TrendStore
    let benchmarkLabel: String?
    let edrAgentName: String?
    let staleDays: Int
    let metrics: [TrendSeries.Metric]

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
                    staleDays: staleDays) }) }
        }
    }
}

/// The step and label format of the trend charts' X axis. A tick lands once per month on the
/// long ranges, because a 28-day step put two ticks in one month and two labels read
/// "Jun 26"; the year is four digits because "Jun 26" also reads as the 26th of June.
enum TrendAxis {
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

private struct TrendsLoadKey: Equatable {
    let profile: String
    let demoMode: Bool
    let reloads: Int
}

/// Owns the hero chart's hover selection so a mouse move re-evaluates the card, not the screen.
private struct HeroSelectionHost<Key: Equatable, Content: View>: View {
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

/// Single archive timeline bar with hover tooltip and (for `isLatest`) a pulsing dot. The hover
/// is this bar's own state, so moving the pointer redraws one bar, not the whole Trends page.
private struct TrendsArchiveBar: View {
    let date: Date
    let value: Double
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
    }

    private var tooltip: String {
        let dateStr = SummaryJSONParser.dateFormatter.string(from: date)
        return "\(dateStr) · \(TrendsView.metricValueText(value, unit: unit))"
    }

    private var label: String {
        let dateStr = SummaryJSONParser.dateFormatter.string(from: date)
        let valueStr = TrendsView.metricValueText(value, unit: unit)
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
private struct TrendStoryFactsRow: View {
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

