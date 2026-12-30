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
    @AppStorage(CardTrendLines.key) var showsPillMiniCharts = CardTrendLines.defaultValue
    @AppStorage(ComparedChartSelection.storageKey) var comparedStored = ""

    /// Shared, navigation-surviving instance (see WorkspaceStore.trendStore) so
    /// re-entering Trends shows cached charts instantly instead of a cold scan.
    var trendStore: TrendStore { workspaceStore.trendStore }
    @State var bridge = CLIBridge()
    @State var metric: TrendSeries.Metric = .stability
    /// When the opening rule runs (`OpeningFigureState`); not private, the pill action is in
    /// `TrendsView+Header`.
    @State var opening = OpeningFigureState()
    /// Bumped to re-run the keyed load task (refresh, archive).
    @State var reloadCount = 0

    /// The saved fleet scope, for the footnote's flip-since-the-run sentence; nil until read.
    @State var savedScope: FleetScope?
    @State var range: TrendRange = .w4
    @State var isArchiving = false
    @State var isExporting = false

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

    /// The takeaway's "since" day: the Mac's region on screen, English inside
    /// `Localization.english`, where the PNG export builds its subtitle.
    nonisolated static func takeawaySince(
        _ date: Date, region: Locale = .autoupdatingCurrent
    ) -> String {
        let locale = Localization.isEnglishOnly ? Locale(identifier: "en_US") : region
        return date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
    }

    /// "Alert below 90%", the rule as the chart labels its line.
    nonisolated static func alertLevelText(_ level: AlertLevel, unit: String) -> String {
        // A fractional level keeps its decimal: "Alert below 90.5%", never a rounded 91%.
        let t = level.threshold
        let value = unit == "%" && t != t.rounded() ? PercentFormat.standard.text(t)
            : metricValueText(t, unit: unit)
        return level.isBelow ? L("Alert below \(value)") : L("Alert above \(value)")
    }

    /// A metric's name as the pills show it: the configured compliance
    /// benchmark and EDR agent in place of the generic names.
    func metricLabel(_ m: TrendSeries.Metric) -> String {
        m.displayLabel(metricLabelInputs)
    }

    var metricLabelInputs: MetricLabelInputs {
        MetricLabelInputs(
            benchmarkLabel: workspaceStore.complianceBenchmarkLabel,
            edrAgentName: workspaceStore.edrAgentName,
            complianceIsProxy: complianceIsProxy,
            staleDays: workspaceStore.configState.staleRule.days,
            agentNames: workspaceStore.configuredAgentNames)
    }

    /// The hero chart's values for the shown metric and range: the demo workspace's series in
    /// demo mode, otherwise the shared store's.
    var heroModel: TrendsHeroModel {
        TrendsHeroModel.make(
            store: trendStore, metric: metric, range: range, story: workspaceStore.chartStory,
            labels: metricLabelInputs, alertLevels: workspaceStore.alertLevels,
            demoProfile: heroDemoProfile, demoScope: workspaceStore.demoFleetScope,
            percentFormat: percentFormat)
    }

    // Fields of `heroModel` read outside the hero, each without building the whole model.

    var heroPoints: [TrendPoint] {
        TrendsHeroModel.points(
            store: trendStore, metric: metric, range: range, demoProfile: heroDemoProfile,
            demoScope: workspaceStore.demoFleetScope)
    }

    var heroDomain: ClosedRange<Date>? {
        TrendsHeroModel.domain(
            store: trendStore, metric: metric, range: range, demoProfile: heroDemoProfile,
            demoScope: workspaceStore.demoFleetScope)
    }

    private var heroDemoProfile: String? {
        workspaceStore.demoMode ? workspaceStore.profile : nil
    }

    /// Open in Finder and the baseline picker; the picker lists no tenant's baselines in demo.
    var heroActions: TrendsHeroActions {
        TrendsHeroActions(
            opensSummariesFolder: !workspaceStore.demoMode,
            openSummariesFolder: { openSummariesFolder() },
            baselineNames: workspaceStore.demoMode ? [] : trendStore.mscpBaselineNames,
            configuredBaselineNames: trendStore.configuredBaselineNames,
            selectedBaseline: trendStore.primaryMSCPBaseline,
            selectBaseline: { trendStore.selectMSCPBaseline($0) })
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

    /// The snapshots the hero range holds, not the files in the folder (retention and the
    /// range both keep the two apart).
    nonisolated static func summariesInRange(_ count: Int) -> String {
        count == 1 ? L("\(count) snapshot in this range") : L("\(count) snapshots in this range")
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

    /// A count's ticks in whole-number steps, the step the workbook's charts use
    /// (`ChartRenderer.axisScale`); automatic ticks put halves on a short axis.
    nonisolated static func countTicks(for domain: ClosedRange<Double>) -> [Double] {
        let step = ChartRenderer.axisScale(
            maxValue: domain.upperBound - domain.lowerBound, kind: .count).step
        // `+ 0` turns -0.0 (a floor just below zero rounds up to it) into 0, drawn "0" not "-0".
        let first = (domain.lowerBound / step).rounded(.up) * step + 0
        return Array(stride(from: first, through: domain.upperBound, by: step))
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
        // A day's value is its band total, the top of that day's stack; a fixed frame drew a
        // small fleet's bands as a sliver at the bottom.
        if metric == .mscpBandTrend { return 0...deviceCountAxisTop(dataMax ?? 0) }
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
    nonisolated static func metricValueText(
        _ value: Double?, unit: String, groupsCounts: Bool = false
    ) -> String {
        guard let value else { return "—" }
        if unit == "%" { return PercentFormat.whole.text(value) }
        // A mean of counts (1.5 devices) keeps its tenth; 2 would overstate it.
        let isWhole = abs(value - value.rounded()) < 0.05
        let whole = Int(value.rounded())
        let digits = isWhole
            ? (groupsCounts ? ExportText.count(whole) : "\(whole)") : String(format: "%.1f", value)
        return digits + unit
    }

    /// One point as a screen prints it: a share by its own counts (`TrendPoint.printedValue`)
    /// through `format`, any other figure as `metricValueText` prints it (a mean keeps its
    /// tenth). The one formatter for a single point;
    /// `metricValueText` stays for a bare number (an alert level, an average).
    nonisolated static func pointValueText(
        _ point: TrendPoint, format: PercentFormat, unit: String, groupsCounts: Bool = false
    ) -> String {
        unit == "%" ? format.text(point.printedValue)
            : metricValueText(point.value, unit: unit, groupsCounts: groupsCounts)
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

    var body: some View {
        PageScaffold(spacing: 16) {
            if !workspaceStore.demoMode && (!trendStore.isLoaded(for: workspaceStore.profile)
                || (trendStore.isLoading && trendStore.isEmpty)) {
                trendsLoadingState
            } else if !workspaceStore.demoMode && trendStore.isEmpty {
                emptyState
            } else {
                heroPageHeader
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
                if workspaceStore.alertLevelsUnreadable {
                    Text("Alert rules could not be read; no alert levels are drawn")
                        .font(.callout)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScopeFootnote(notes: scopeNotes)
                let hero = heroModel
                HeroSelectionHost(resetOn: range) {
                    TrendsHeroChart(model: hero, selection: $0, actions: heroActions)
                }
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
        // Another workspace's saved setting is never this one's note.
        .onChange(of: "\(workspaceStore.demoMode)|\(workspaceStore.profile)") { savedScope = nil }
        // A config save raises the key, so a flip of the switch before the next run is said.
        .task(id: workspaceStore.savedScopeLoadKey(reloads: reloadCount)) {
            guard !workspaceStore.demoMode else {
                savedScope = nil
                return
            }
            let profile = workspaceStore.profile
            // A read that outlived its profile must not become another workspace's flip note.
            if let scope = await ScreenLoad.scope(
                of: workspaceStore,
                stillCurrent: { workspaceStore.profile == profile && !workspaceStore.demoMode }) {
                savedScope = scope
            }
        }
        // Off-main scan so entering Trends never freezes the UI. One keyed task: a profile or
        // demo flip (a flip under one profile name still needs its scan) or a reload request
        // cancels the scan in flight.
        .task(id: TrendsLoadKey(profile: workspaceStore.profile, demoMode: workspaceStore.demoMode,
                                reloads: reloadCount)) {
            let entry = OpeningFigureState.Entry(
                profile: workspaceStore.profile, demoMode: workspaceStore.demoMode)
            opening.begin(entry: entry)
            ensureOfferedMetric()
            if workspaceStore.demoMode {
                // The load returns at once in demo, and the demo fleet's newest day has mobile.
                openFigure(afterApplyFor: entry, newestHasMobile: true)
            } else if trendStore.isLoaded(for: entry.profile) {
                // Re-entry: the cached history is already on screen, so do not wait for the scan.
                openFigure(afterApplyFor: entry, newestHasMobile: newestHasMobile)
            }
            await loadTrendsOffMain(entry: entry)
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
        let offered = pickerOffer.metrics
        if !offered.contains(metric), let first = offered.first {
            metric = first
        }
    }

    /// Whether the newest loaded summary carries a `mobile` block: only when it does not can
    /// the backfill change the newest counts.
    private var newestHasMobile: Bool { trendStore.filteredSummaries.last?.mobile != nil }

    /// Opens on the largest platform's first figure when the state says the rule runs now.
    private func openFigure(afterApplyFor entry: OpeningFigureState.Entry, newestHasMobile: Bool) {
        ensureOfferedMetric()
        if opening.afterApply(entry: entry, newestHasMobile: newestHasMobile) {
            openOnLargestPlatform()
        }
    }

    private func openOnLargestPlatform() {
        let offer = pickerOffer
        if let figure = TrendOpeningFigure.openingMetric(
            groups: offer.groups, platforms: offer.platforms) {
            metric = figure
        }
    }

    /// Run the trend-store disk scan OFF the main thread, then publish on the
    /// main actor — keeps entering Trends from freezing the UI. Cached charts
    /// stay visible while it runs.
    private func loadTrendsOffMain(entry: OpeningFigureState.Entry) async {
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
        guard await trendStore.finishLoad(
            snapshot, profile: profile, range: range, generation: generation,
            published: {
                // A cancelled task would run the rule over a cleared store, which offers every
                // Mac figure.
                if !Task.isCancelled, trendStore.isLoaded(for: profile) {
                    openFigure(afterApplyFor: entry, newestHasMobile: newestHasMobile)
                }
            })
        else { return }
        if !Task.isCancelled, trendStore.isLoaded(for: profile),
           opening.afterBackfill(entry: entry) {
            openOnLargestPlatform()
        }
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
/// `unmanagedLeftOut` turns the device-scope switch on, so the header's note shows. `height`
/// is taller for a hero that sits below a long picker.
@MainActor
func trendsPreview(
    _ metric: TrendSeries.Metric = .stability, unmanagedLeftOut: Bool = false,
    height: CGFloat = 1400, school: Bool = false
) -> some View {
    let workspace = school ? schoolPreviewWorkspace() : WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = unmanagedLeftOut
    return TrendsView(metric: metric, opening: OpeningFigureState(done: true))
        .environment(workspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: height)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Trends: Stability hero") { trendsPreview() }
#Preview("Trends: Macs left out") { trendsPreview(unmanagedLeftOut: true) }
/// Tall enough to show the note and the chart under the metric picker at the narrowest width.
#Preview("Trends: Macs left out, note above the chart") {
    trendsPreview(unmanagedLeftOut: true, height: 2_600)
}
#Preview("Trends: School, devices left out") {
    trendsPreview(unmanagedLeftOut: true, height: 2_600, school: true)
}
#Preview("Trends: a product's own count") {
    trendsPreview(.securityCloudDevices, unmanagedLeftOut: true)
}
// The demo picker lists every product's lines, so the hero sits below the 1400-point frame.
#Preview("Trends: a management share") { trendsPreview(.userApprovedMdm, height: 2600) }
/// The Snapshot Archive card at the foot of the page, the page drawn tall and cropped to the
/// card, since a render of the whole page is scaled down too far to read.
#Preview("Trends: Snapshot Archive card") {
    trendsPreview(height: 2_800)
        .offset(y: -2_330)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 340, alignment: .top)
        .clipped()
}
#endif
