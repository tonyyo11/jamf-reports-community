import Foundation
import Observation
import CoreGraphics

struct TrendPoint: Identifiable, Sendable, Equatable {
    let date: Date
    let value: Double
    /// The counts behind `value`, for a share figure (`TrendStore.share(_:in:)`); nil for any
    /// other. It is the summary's own, so two summaries of one date keep one each.
    var share: MobileSummary.Share? = nil

    var id: Date { date }

    /// The value a screen prints for this point: the share's own percentage, not the stored
    /// one, which the two match figures round to one decimal for the alerts. 2499 of 2500 is
    /// stored as 100.0 and prints 99%.
    var printedValue: Double { share?.pct ?? value }
}

@MainActor
@Observable final class TrendStore {
    private var allSummaries: [DailySummary] = [] {
        didSet {
            newestTwoSummaries = Self.newestTwo(of: allSummaries)
            overviewChangesCache = nil
            readCaches = .init()
        }
    }
    private(set) var filteredSummaries: [DailySummary] = [] {
        didSet {
            latestComplianceIsProxy = filteredSummaries.filter { $0.compliancePct != nil }
                .max { $0.date < $1.date }?.complianceIsProxy == true
            refreshHistoryReaders()
            readCaches = .init()
        }
    }

    /// What `points(metric:)` and `offers(_:)` answered for the loaded history: the Trends picker
    /// asks both for every figure on each body pass, and a year of days is 18 ms of that in an
    /// optimized build. Cleared when either summary list changes; the mSCP band trend reads the
    /// selected baseline too and is never kept.
    @ObservationIgnored private var readCaches = ReadCaches()
    private struct ReadCaches {
        var points: [TrendSeries.Metric: [TrendPoint]] = [:]
        var offers: [TrendSeries.Metric: Bool] = [:]
        var runs: [TrendSeries.Metric: [UnrecordedRun]] = [:]
    }
    /// The platforms that head the Trends picker, over all loaded history and not the shown
    /// range. Stored, not computed: the picker reads it in a view body.
    private(set) var platforms: [TrendPlatform] = []

    /// Rebuilds what is read from the whole history. Called from `filteredSummaries`' `didSet`
    /// only: every assignment to `allSummaries` (`init`, `apply`, `backfillHistory`,
    /// `clearForProfileSwitch`) is followed by one to `filteredSummaries`.
    private func refreshHistoryReaders() {
        platforms = TrendPlatforms.ordered(allSummaries)
    }
    /// Whether the newest compliance figure in range is the four-control proxy, which names
    /// the figure on every screen instead of the configured benchmark. Stored, not computed:
    /// the Trends hero chart reads it once per point.
    private(set) var latestComplianceIsProxy = false

    /// Built once per load and format, not on every Overview redraw.
    @ObservationIgnored private var overviewChangesCache:
        (format: PercentFormat, value: OverviewChanges?)?

    /// The Overview's "Since last collect" figures, over every loaded summary.
    func overviewChanges(format: PercentFormat) -> OverviewChanges? {
        if let cached = overviewChangesCache, cached.format == format { return cached.value }
        let built = OverviewChanges.build(summaries: allSummaries, format: format)
        overviewChangesCache = (format, built)
        return built
    }
    /// Every summary on disk, not only the chosen range: the count the sidebar's Trends badge shows.
    var summaryCount: Int { allSummaries.count }
    /// The oldest summary's `yyyy-MM-dd`; nil with none.
    var oldestSummaryDay: String? { allSummaries.map(\.date).min() }

    /// The oldest loaded summary's date, over all history and not the shown range.
    var firstSummaryDate: Date? { allSummaries.map(\.parsedDate).min() }

    /// The first date any loaded summary carries `metric`; nil when none does.
    func firstRecordedDate(metric: TrendSeries.Metric) -> Date? {
        UnrecordedRunCounter.firstRecordedDate(of: metric, in: allSummaries)
    }

    /// The runs of loaded summaries, after the figure's first recorded day, that lack it. Reads
    /// all history; kept until a summary list changes, as the picker and the hero both ask.
    func unrecordedRuns(metric: TrendSeries.Metric) -> [UnrecordedRun] {
        if let kept = readCaches.runs[metric] { return kept }
        let built = UnrecordedRunCounter.unrecordedRuns(
            of: metric, in: allSummaries, gaps: UnrecordedRunCounter.gaps(in: allSummaries))
        readCaches.runs[metric] = built
        return built
    }

    /// The distinct dates of the summaries in the shown range, whether or not they carry the
    /// figure: what "No snapshots" spans are measured over.
    var summaryDatesInRange: [Date] {
        Set(filteredSummaries.map(\.parsedDate)).sorted()
    }

    private(set) var currentProfile: String?
    private(set) var currentRange: TrendRange = .w4
    /// Most-recent summary file mtime for the active profile, captured at
    /// load/reload time. Drives `cacheSource` so `StaleDataBanner` can
    /// surface freshness without re-reading the filesystem on every render.
    /// Nil when no summary files exist on disk.
    private(set) var latestSnapshotDate: Date?
    /// True when at least one summary file with `source == "jamf-cli"`
    /// (i.e., produced by a real live run, not a demo/legacy import) exists
    /// for the active profile. Distinguishes `.stale` from `.neverFetchedLive`.
    private(set) var hasEverFetchedLive: Bool = false

    /// Cached band-history per baseline from ea-results snapshots (primary) and
    /// summary.json mscpBands (fallback). Rebuilt once per load/reload; never
    /// re-scanned during view rendering. Keyed by baseline name.
    private var cachedBandSeries: [String: [MSCPChartDataBuilder.BandPoint]] = [:]
    /// `cachedBandSeries` by baseline, then by the day key its points format to, so the mSCP
    /// trend finds a day's point without formatting every point's date per summary per redraw.
    /// Written only by `storeBandSeries`.
    @ObservationIgnored private var bandPointsByDay: [String: [String: MSCPChartDataBuilder.BandPoint]] = [:]

    /// Ordered baseline names for the mSCP band trend picker. Config order
    /// (resolvedBaselines) when loaded from disk, or the sorted set of summary
    /// mscpBands keys in the no-config fallback path.
    private(set) var mscpBaselineNames: [String] = []

    /// Every baseline that list was built from, with or without history: two look-alike names
    /// are numbered from it, so a baseline keeps the number the other screens give it.
    private(set) var configuredBaselineNames: [String] = []

    /// The baseline whose series `mscpStackedSeries()` and `.mscpBandTrend`
    /// derivation read. Defaults to the first name; user-settable via
    /// `selectMSCPBaseline`. Nil only when no baseline has band history.
    var selectedMSCPBaseline: String?

    /// True while an off-main snapshot scan is in flight. Views show a loading
    /// placeholder only when this is set AND there is no cached data yet — a
    /// re-entry keeps the existing data on screen and refreshes silently.
    private(set) var isLoading = false

    /// Immutable result of the off-main disk scan, applied back on the main actor.
    struct TrendSnapshot: Sendable {
        var summaries: [DailySummary]
        var latestSnapshotDate: Date?
        var hasEverFetchedLive: Bool
        var bandSeries: [String: [MSCPChartDataBuilder.BandPoint]]
        var baselineNames: [String]
        var configuredBaselineNames: [String] = []
    }

    init(summaries: [DailySummary] = [], range: TrendRange = .w4) {
        allSummaries = summaries
        currentRange = range
        hasEverFetchedLive = summaries.contains(where: { $0.source == "jamf-cli" })
        filterSummaries(range: range)
        // In-memory init: build band points from summaries only. The inaccessible
        // dataDir degrades gracefully to summaries-only inside buildAllSeries.
        let built = Self.computeBandPoints(profile: nil, summaries: summaries)
        storeBandSeries(built.series)
        mscpBaselineNames = built.names
        configuredBaselineNames = built.configured
        selectedMSCPBaseline = built.names.first
    }

    /// Select the baseline whose band series the mSCP trend surfaces render.
    /// No-op if the name is not one of `mscpBaselineNames`.
    func selectMSCPBaseline(_ name: String) {
        guard mscpBaselineNames.contains(name) else { return }
        selectedMSCPBaseline = name
    }

    private func storeBandSeries(_ series: [String: [MSCPChartDataBuilder.BandPoint]]) {
        cachedBandSeries = series
        bandPointsByDay = series.mapValues { points in
            // The first point of a day wins, as the scan this replaces found it.
            Dictionary(
                points.map { (SummaryJSONParser.dateFormatter.string(from: $0.date), $0) },
                uniquingKeysWith: { first, _ in first })
        }
    }

    /// The band series for the currently-selected baseline (or the first).
    private var selectedBandPoints: [MSCPChartDataBuilder.BandPoint] {
        let name = selectedMSCPBaseline ?? mscpBaselineNames.first
        guard let name else { return [] }
        return cachedBandSeries[name] ?? []
    }

    // MARK: - Off-main snapshot loading

    /// Read summaries + band history from disk. Pure and `nonisolated` so callers
    /// run it OFF the main actor (`Task.detached`) — the summaries decode and the
    /// ea-results scan are exactly what froze the UI when this ran synchronously
    /// from `.onAppear`.
    nonisolated static func computeSnapshot(profile: String) -> TrendSnapshot {
        let summaries = readSummaries(profile: profile)
        let built = computeBandPoints(profile: profile, summaries: summaries)
        return TrendSnapshot(
            summaries: summaries,
            latestSnapshotDate: readLatestSnapshotMTime(profile: profile),
            hasEverFetchedLive: summaries.contains { $0.source == "jamf-cli" },
            bandSeries: built.series,
            baselineNames: built.names,
            configuredBaselineNames: built.configured
        )
    }

    /// Monotonic load-request generation. Each `beginLoading` supersedes every
    /// in-flight scan; `apply` discards snapshots from superseded generations so
    /// a slow scan of profile A can never overwrite a newer load of profile B
    /// (cross-profile stale-writer race — mislabeled tenant data).
    private var loadGeneration = 0

    /// Mark a load in flight (main actor). Views call this before the detached
    /// scan and pass the returned generation token to `apply`.
    func beginLoading() -> Int {
        isLoading = true
        loadGeneration += 1
        return loadGeneration
    }

    /// Publish an off-main snapshot to the observable state. Fast (no I/O); must
    /// run on the main actor — the views call it from a `.task`. Clears `isLoading`.
    /// Snapshots from a superseded generation are dropped (see `loadGeneration`), and the
    /// result says so.
    @discardableResult
    func apply(
        _ snapshot: TrendSnapshot, profile: String, range: TrendRange, generation: Int
    ) -> Bool {
        guard generation == loadGeneration else { return false }
        allSummaries = snapshot.summaries
        latestSnapshotDate = snapshot.latestSnapshotDate
        hasEverFetchedLive = snapshot.hasEverFetchedLive
        storeBandSeries(snapshot.bandSeries)
        mscpBaselineNames = snapshot.baselineNames
        configuredBaselineNames = snapshot.configuredBaselineNames
        // Preserve a still-valid selection across reloads; else default to first.
        let keepSelection = selectedMSCPBaseline.map(snapshot.baselineNames.contains) ?? false
        if !keepSelection { selectedMSCPBaseline = snapshot.baselineNames.first }
        currentProfile = profile
        currentRange = range
        filterSummaries(range: range)
        isLoading = false
        return true
    }

    /// Both phases of a view's load, `apply` then `backfillHistory`, with `published` run between
    /// them. A load that was overtaken does neither: its backfill would take the newer load's
    /// generation with the history still held, and could finish after it.
    @discardableResult
    func finishLoad(
        _ snapshot: TrendSnapshot, profile: String, range: TrendRange, generation: Int,
        published: () -> Void = {}
    ) async -> Bool {
        guard apply(snapshot, profile: profile, range: range, generation: generation) else {
            return false
        }
        published()
        await backfillHistory(profile: profile)
        return true
    }

    /// The second phase of a load, after `apply`: fills per-agent and mobile history for older
    /// days from their dated `ea-results` and `mobile-devices-list` snapshots
    /// (`resolvingAgentCoverage`, `resolvingMobile`) off the main actor, then republishes.
    /// Dropped if another load started, or the profile changed, meanwhile.
    func backfillHistory(profile: String) async {
        let generation = loadGeneration
        let summaries = allSummaries
        let resolved = await Task.detached(priority: .utility) {
            TrendStore.resolvingMobile(
                TrendStore.resolvingAgentCoverage(summaries, profile: profile), profile: profile)
        }.value
        guard generation == loadGeneration, currentProfile == profile else { return }
        allSummaries = resolved
        filterSummaries(range: currentRange)
    }

    /// Re-filter for a new range without re-reading disk (range-picker changes).
    func setRange(_ range: TrendRange) {
        currentRange = range
        filterSummaries(range: range)
    }

    /// Whether the held summaries were read for `profile`. False before the first load, after a
    /// profile switch cleared them, and while another profile's data is held (the store outlives
    /// the screens), so a screen shows its loading state instead of an empty state or the
    /// previous profile's data.
    func isLoaded(for profile: String) -> Bool { currentProfile == profile }

    /// Clear displayed data when switching to a DIFFERENT profile, so the loading
    /// overlay shows for the new profile rather than the previous tenant's data
    /// during the scan. A same-profile reload (tab re-entry) is a no-op — data
    /// stays on screen and refreshes silently. No-op on first load (nil profile).
    func clearForProfileSwitch(to profile: String) {
        guard let current = currentProfile, current != profile else { return }
        allSummaries = []
        filteredSummaries = []
        storeBandSeries([:])
        mscpBaselineNames = []
        configuredBaselineNames = []
        selectedMSCPBaseline = nil
        latestSnapshotDate = nil
        hasEverFetchedLive = false
        currentProfile = nil
    }

    /// Freshness signal for `StaleDataBanner` consumers. `.neverFetchedLive`
    /// when no jamf-cli-sourced summary file exists; `.fresh` when the newest
    /// summary mtime is within the 36-hour window (daily-schedule cadence
    /// plus a half-day slack); `.stale(at:)` otherwise.
    ///
    /// 36h was picked over 24h so a once-daily LaunchAgent that drifts a
    /// few hours late (or runs at an odd hour on Sunday after weekend
    /// shutdown) does not trip the banner on the next weekday morning.
    var cacheSource: CacheSource {
        guard hasEverFetchedLive else { return .neverFetchedLive }
        return CacheSource.from(snapshotDate: latestSnapshotDate, withinHours: 36)
    }

    /// The one loader of a profile's daily summaries for every screen, report and alert
    /// that shows a patch figure: read from the configured
    /// `charts.historical_csv_dir/summaries` (or the workspace fallback if config is
    /// unavailable), with each day's patch figure on the device-weighted definition
    /// (`resolvingPatch`) and its stale counts under today's stale rule (`resolvingStale`). `nonisolated static` so it runs off the main actor.
    nonisolated static func readSummaries(profile: String, now: Date = Date()) -> [DailySummary] {
        readSummariesNoting(profile: profile, now: now).days
    }

    /// `readSummaries`, plus the newest date of a day left out for being dated past the limit
    /// (`SummaryJSONParser.parseDirectoryNoting`), for a caller that writes a run log.
    nonisolated static func readSummariesNoting(
        profile: String, now: Date = Date()
    ) -> (days: [DailySummary], later: String?) {
        // Validate at the boundary — string-interpolating an unvalidated profile
        // into a path component is a traversal vector.
        guard let summariesDir = (try? WorkspacePaths.summariesDir(for: profile))
            ?? fallbackSummariesDir(for: profile) else {
            return ([], nil)
        }
        let read = SummaryJSONParser.parseDirectoryNoting(
            summariesDir, now: now, inside: WorkspacePaths.readRoot(for: summariesDir))
        let patched = resolvingPatch(read.days, profile: profile)
        return (resolvingStale(patched, profile: profile), read.later)
    }

    /// True when the folder `readSummaries` reads lists at least one `summary_*.json`, without
    /// decoding any: Present's check that there is something to show.
    nonisolated static func hasDailySummary(profile: String) -> Bool {
        // The listing rule `parseDirectory` applies: a folder that is a link lists as nothing.
        guard let dir = (try? WorkspacePaths.summariesDir(for: profile))
            ?? fallbackSummariesDir(for: profile),
              let files = FileManager.snapshotFolderEntries(
                  in: dir, includingPropertiesForKeys: nil, options: [])
        else { return false }
        return files.contains { CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent) }
    }

    /// The workspace's own `snapshots/summaries`, nil when either folder is a link: the resolver
    /// above refuses a link too, so the fallback must not read what it refused.
    nonisolated static func fallbackSummariesDir(for profile: String) -> URL? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        return try? WorkspacePaths.confinedFolder(["snapshots", "summaries"], under: workspace)
    }

    /// When the newest `summary_*.json` was written. The user-visible "stale" signal is when the
    /// last *run* happened, which the file time captures (even if the summary's logical date
    /// lags), but a resync or a backfill rewrites an old summary and moves its file time to now,
    /// which hid the stale line for a workspace that had not collected in days. A summary is
    /// written on the day its name carries, so the time is read no later than that day's end.
    nonisolated static func readLatestSnapshotMTime(profile: String) -> Date? {
        guard let summariesDir = (try? WorkspacePaths.summariesDir(for: profile))
            ?? fallbackSummariesDir(for: profile) else {
            return nil
        }
        guard let files = FileManager.snapshotFolderEntries(
            in: summariesDir, includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return nil
        }
        return files
            .filter { CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent) }
            .compactMap { url -> Date? in
                guard let written = (try? url.resourceValues(
                    forKeys: [.contentModificationDateKey]))?.contentModificationDate
                else { return nil }
                guard let day = CloudStorage.summaryDate(of: url),
                      let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: day)
                else { return written }
                return min(written, dayEnd)
            }
            .max()
    }

    private func filterSummaries(range: TrendRange) {
        guard !allSummaries.isEmpty else {
            filteredSummaries = []
            return
        }

        // newest first to find the anchor date
        let sorted = allSummaries.sorted { $0.date > $1.date }
        let latestDate = sorted.first?.parsedDate ?? Date()
        let calendar = Calendar(identifier: .iso8601)

        let startDate: Date? = {
            switch range {
            case .w4:  return calendar.date(byAdding: .weekOfYear, value: -4, to: latestDate)
            case .w12: return calendar.date(byAdding: .weekOfYear, value: -12, to: latestDate)
            case .w26: return calendar.date(byAdding: .weekOfYear, value: -26, to: latestDate)
            case .w52: return calendar.date(byAdding: .weekOfYear, value: -52, to: latestDate)
            case .all: return nil
            }
        }()

        if let startDate = startDate {
            filteredSummaries = allSummaries
                .filter { $0.parsedDate >= startDate }
                .sorted { $0.date < $1.date }
        } else {
            filteredSummaries = allSummaries.sorted { $0.date < $1.date }
        }
    }

    /// The time domain for the X-axis, spanning from the calculated start
    /// of the range to the newest snapshot.
    var chartDomain: ClosedRange<Date>? {
        guard !allSummaries.isEmpty else { return nil }
        let sorted = allSummaries.sorted { $0.date > $1.date }
        let latestDate = sorted.first?.parsedDate ?? Date()
        let calendar = Calendar(identifier: .iso8601)

        let startDate: Date = {
            switch currentRange {
            case .w4:  return calendar.date(byAdding: .weekOfYear, value: -4, to: latestDate) ?? latestDate
            case .w12: return calendar.date(byAdding: .weekOfYear, value: -12, to: latestDate) ?? latestDate
            case .w26: return calendar.date(byAdding: .weekOfYear, value: -26, to: latestDate) ?? latestDate
            case .w52: return calendar.date(byAdding: .weekOfYear, value: -52, to: latestDate) ?? latestDate
            case .all: return allSummaries.map(\.parsedDate).min() ?? latestDate
            }
        }()

        return startDate...latestDate
    }

    /// Date/value pairs for `metric`. Optional metrics (compliance,
    /// crowdstrike, stability) are omitted when nil while keeping each value
    /// attached to its original snapshot date.
    func points(metric: TrendSeries.Metric) -> [TrendPoint] {
        if let kept = readCaches.points[metric] { return kept }
        let built = filteredSummaries.compactMap { summary -> TrendPoint? in
            guard let value = value(for: metric, in: summary) else { return nil }
            return TrendPoint(
                date: summary.parsedDate, value: value, share: Self.share(metric, in: summary))
        }
        if metric != .mscpBandTrend { readCaches.points[metric] = built }
        return built
    }

    /// `points(metric:)` for a tile that states the CURRENT figure: empty when the newest summary
    /// in range did not measure `metric`, because `points` skips such days and its last point is
    /// then an older day passed off as today's.
    func currentPoints(metric: TrendSeries.Metric) -> [TrendPoint] {
        guard let newest = filteredSummaries.last, value(for: metric, in: newest) != nil else {
            return []
        }
        return points(metric: metric)
    }

    /// Series values for `metric`. Kept for existing summary-only callers;
    /// `points(metric:)` should be used when dates are rendered with values.
    func values(metric: TrendSeries.Metric) -> [Double] {
        points(metric: metric).map(\.value)
    }

    private func value(for metric: TrendSeries.Metric, in summary: DailySummary) -> Double? {
        guard metric == .mscpBandTrend else { return Self.trendValue(metric, in: summary) }
        // Derive from the SELECTED baseline's points: find the point whose
        // date matches this summary's date (string-matched), then sum the 5
        // bands. Falls back to that baseline's summary.mscpBands entry.
        let dayKey = summary.date
        if let name = selectedMSCPBaseline ?? mscpBaselineNames.first,
           let pt = bandPointsByDay[name]?[dayKey] {
            let total = pt.counts.pass + pt.counts.low + pt.counts.medLow
                + pt.counts.medium + pt.counts.high
            return total > 0 ? Double(total) : nil
        }
        // Summary-only fallback: read the selected/first baseline's entry
        // rather than reducing across all baselines (frameworks differ).
        guard let bands = summary.mscpBands, !bands.isEmpty else { return nil }
        let key = selectedMSCPBaseline ?? mscpBaselineNames.first
        let counts = key.flatMap { bands[$0] } ?? (bands.count == 1 ? bands.values.first : nil)
        guard let counts else { return nil }
        let withData = counts.total - counts.noData
        return withData > 0 ? Double(withData) : nil
    }

    /// A metric's point in one summary; nil for the mSCP band trend, which reads the selected
    /// baseline's band history.
    nonisolated static func trendValue(
        _ metric: TrendSeries.Metric, in summary: DailySummary
    ) -> Double? {
        switch metric {
        case .mscpBandTrend: return nil
        case .stability:     return summary.stabilityIndex
        // Active is the Macs with a date within the stale days (`DailySummary.activeDeviceCount`);
        // a day recorded before that read the fleet less its stale Macs. Nil when staleness is
        // unmeasured — the point is skipped, never overstated as the total.
        case .activeDevices: return summary.activeDeviceCount.map(Double.init)
        case .compliance:    return summary.compliancePct
        case .fileVault:     return summary.fileVaultPct
        case .osCurrent:     return summary.osCurrentPct
        case .edrAgent:      return summary.crowdstrikePct
        case .agent(let name): return summary.securityAgentCoverage?[name]
        case .stale:         return summary.staleCount.map(Double.init)
        case .patch:         return summary.patchPct
        case .securityScore: return summary.securityScore
        case .sip:           return summary.sipPct
        case .firewall:      return summary.firewallPct
        case .gatekeeper:    return summary.gatekeeperPct
        case .managedDevices:
            // The Mac count only; a day with no Macs (a mobile-only fleet) is a gap, never 0.
            return summary.totalDevices > 0 ? Double(summary.totalDevices) : nil
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken, .protectComputers,
             .protectMatched, .protectOpenAlerts, .securityCloudDevices, .securityCloudMatched,
             .securityCloudHighRisk, .securityCloudMediumRisk, .serverCredentialSoonestDays,
             .jamfProNotifications,
             .lapsPending, .adeSyncFailing, .appInstallersAtLevel, .patchPoliciesAtLevel,
                 .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected,
                 .mobilePlatform, .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment,
                 .attested:
            return environmentValue(metric, in: summary)
        }
    }

    /// A mobile, Protect or Security Cloud metric's point in one summary; nil for any other
    /// metric. The demo series end on it, so they round as a live history does.
    nonisolated static func environmentValue(
        _ metric: TrendSeries.Metric, in summary: DailySummary
    ) -> Double? {
        switch metric {
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken:
            return mobileValue(metric, in: summary.mobile)
        // A day with no entry for the platform has no point, never 0.
        case .mobilePlatform(let word, let figure):
            return mobileValue(figure.metric, in: summary.mobile?.platforms?[word])
        case .protectComputers: return summary.protectComputerCount.map(Double.init)
        case .protectMatched, .securityCloudMatched, .mdmProfileNotExpired, .userApprovedMdm,
             .automatedEnrollment, .attested:
            return share(metric, in: summary)?.pctOneDecimal
        case .protectOpenAlerts: return summary.protectOpenAlerts.map(Double.init)
        case .protectSignaturesBehind: return summary.protectSignaturesBehind.map { Double($0.met) }
        case .protectAgentBehind: return summary.protectAgentBehind.map { Double($0.met) }
        case .protectDisconnected: return summary.protectDisconnected.map { Double($0.met) }
        case .securityCloudDevices: return summary.securityCloudDeviceCount.map(Double.init)
        case .securityCloudHighRisk: return summary.securityCloudHighRiskCount.map(Double.init)
        case .securityCloudMediumRisk:
            return summary.securityCloudMediumRiskCount.map(Double.init)
        case .serverCredentialSoonestDays: return summary.serverCredentialSoonestDays.map(Double.init)
        case .jamfProNotifications: return summary.jamfProNotificationCount.map(Double.init)
        case .lapsPending: return summary.lapsPendingCount.map(Double.init)
        case .adeSyncFailing: return summary.adeSyncFailingCount.map(Double.init)
        case .appInstallersAtLevel, .patchPoliciesAtLevel:
            return deploymentGroup(metric, in: summary).map { Double($0.atLevel) }
        default: return nil
        }
    }

    /// One of the seven mobile figures over `mobile`: the all-mobile pool or one platform's entry.
    private nonisolated static func mobileValue(
        _ metric: TrendSeries.Metric, in mobile: MobileSummary?
    ) -> Double? {
        switch metric {
        case .mobileManaged: mobile.map { Double($0.managed) }
        case .mobileOSCurrent, .mobilePasscode, .mobileSupervised, .mobileDataProtection:
            mobileShare(metric, in: mobile)?.pct
        case .mobileStale: mobile?.stale.map(Double.init)
        case .mobileJailbroken: mobile?.jailbroken.map(Double.init)
        default: nil
        }
    }

    /// The counts behind a share figure in one summary: the four mobile shares, their platform
    /// lines, and the two match shares. The one reader of a stored `Share` a point carries; the
    /// three Protect "behind" figures are stored as shares but drawn as counts of Macs, so
    /// they have none.
    nonisolated static func share(
        _ metric: TrendSeries.Metric, in summary: DailySummary
    ) -> MobileSummary.Share? {
        switch metric {
        case .mobileOSCurrent, .mobilePasscode, .mobileSupervised, .mobileDataProtection:
            mobileShare(metric, in: summary.mobile)
        case .mobilePlatform(let word, let figure):
            mobileShare(figure.metric, in: summary.mobile?.platforms?[word])
        case .protectMatched: summary.protectMatched
        case .securityCloudMatched: summary.securityCloudMatched
        case .mdmProfileNotExpired: summary.management?.mdmProfileNotExpired
        case .userApprovedMdm: summary.management?.userApprovedMdm
        case .automatedEnrollment: summary.management?.automatedEnrollment
        case .attested: summary.management?.attested
        default: nil
        }
    }

    private nonisolated static func mobileShare(
        _ metric: TrendSeries.Metric, in mobile: MobileSummary?
    ) -> MobileSummary.Share? {
        switch metric {
        case .mobileOSCurrent: mobile?.osCurrent
        case .mobilePasscode: mobile?.passcode
        case .mobileSupervised: mobile?.supervised
        case .mobileDataProtection: mobile?.dataProtection
        default: nil
        }
    }

    /// Whether the loaded history can show `metric`, by the device types its days carry: a
    /// mobile metric needs a day that carries it, a Mac metric a day with Macs. With no history
    /// loaded yet every Mac metric stays offered, so a load in flight keeps the selection.
    func offers(_ metric: TrendSeries.Metric) -> Bool {
        if let kept = readCaches.offers[metric] { return kept }
        let answer = offersUncached(metric)
        readCaches.offers[metric] = answer
        return answer
    }

    private func offersUncached(_ metric: TrendSeries.Metric) -> Bool {
        if metric.isMobile || metric.isPlatformLine || metric.isProtect || metric.isSecurityCloud
            || metric.isServerHealth || metric.isDeployment || metric.isManagement {
            return allSummaries.contains { value(for: metric, in: $0) != nil }
        }
        // Presence is the whole fleet: a day that left every Mac out still has Macs.
        return allSummaries.isEmpty || allSummaries.contains { EnvironmentComposition.hasMacs($0) }
    }

    /// The newest summary and the one before it, by date, from everything loaded rather than
    /// the range shown, so a short range cannot hide the day before.
    private(set) var newestTwoSummaries: (newest: DailySummary?, previous: DailySummary?) =
        (nil, nil)

    private static func newestTwo(
        of allSummaries: [DailySummary]
    ) -> (newest: DailySummary?, previous: DailySummary?) {
        var newest: DailySummary?, previous: DailySummary?
        for summary in allSummaries {
            if let top = newest, summary.date <= top.date {
                // A second summary of the newest day is not the day before.
                let floor = previous?.date ?? ""
                if top.date > summary.date, summary.date > floor { previous = summary }
            } else {
                previous = newest
                newest = summary
            }
        }
        return (newest, previous)
    }

    func dates() -> [Date] {
        filteredSummaries.map { $0.parsedDate }
    }

    /// A note for the Security Score chart when the visible days were scored from different
    /// inputs (`securityScoreBasis`): the score steps at that date because its definition did,
    /// not because the fleet did. Nil when every visible day shares one basis.
    func securityScoreDefinitionNote(
        edrAgentName: String?, agentNames: [String] = []
    ) -> String? {
        Self.securityScoreDefinitionNote(
            in: filteredSummaries, edrAgentName: edrAgentName,
            configured: ConfiguredNames(agents: agentNames, baselines: configuredBaselineNames))
    }

    nonisolated static func securityScoreDefinitionNote(
        in summaries: [DailySummary], edrAgentName: String?,
        configured: ConfiguredNames = ConfiguredNames()
    ) -> String? {
        let scored = summaries.filter { $0.securityScore != nil }.sorted { $0.date < $1.date }
        guard let index = scored.indices.dropFirst().last(where: {
            scored[$0].securityScoreBasis != scored[$0 - 1].securityScoreBasis
        }), let basis = scored[index].securityScoreBasis else { return nil }
        if let before = scored[index - 1].securityScoreBasis,
           let note = checkedInDefinitionNote(
            before: before, basis: basis, date: scored[index].date) {
            return note
        }
        let earlier = scored[index - 1].securityScoreBasis
        // One numbering for both bases the sentence shows, the newer one's names first.
        let numberedFrom = SecurityScoreFactor.configuredNames(
            configured, adding: [basis, earlier].compactMap { $0 }, edrAgentName: edrAgentName)
        let named = { (basis: String) in
            Localization.joinedNarrow(SecurityScoreFactor.labels(
                inBasis: basis, edrAgentName: edrAgentName, configured: numberedFrom))
        }
        let counted = named(basis)
        // A score from before the basis was recorded weighed these three alone.
        let before = earlier.map(named)
            ?? L("FileVault, SIP and Firewall")
        return L("""
            The Security Score is measured differently from \(scored[index].date): it now weighs \
            \(counted). Before, it weighed \(before). Its factors or their weights changed in \
            Config › Scoring, so the change can account for the step there.
            """)
    }

    /// Which way the checked-in rule moved between two bases that differ only by its mark. It runs
    /// both ways, because a build from before the mark can write a day after a marked one on a
    /// shared workspace. Nil when the mark is not the only difference.
    private enum CheckedInStep { case leftOut, countedAgain }

    private nonisolated static func checkedInStep(before: String, after: String) -> CheckedInStep? {
        guard SecurityScoreFactor.differOnlyByMark([before, after]) else { return nil }
        let plain = SecurityScoreFactor.withoutDefinitionMarks
        if before == plain(before) { return .leftOut }
        return after == plain(after) ? .countedAgain : nil
    }

    /// The note for two bases that differ only by the checked-in mark: the factors and weights
    /// are the same. Nil when the mark is not the only difference.
    private nonisolated static func checkedInDefinitionNote(
        before: String, basis: String, date: String
    ) -> String? {
        switch checkedInStep(before: before, after: basis) {
        case .leftOut?:
            return L("""
                The Security Score is measured differently from \(date): "Checked in" now leaves \
                out Macs with no usable date, a date in the future or no Jamf binary. Before, they \
                counted as checked in, so the change can account for the step there.
                """)
        case .countedAgain?:
            return L("""
            The Security Score is measured differently from \(date): "Checked in" now counts Macs \
            with no usable date, a date in the future or no Jamf binary as checked in, as an \
            earlier version of the app did. The change can account for the step there.
            """)
        case nil:
            return nil
        }
    }

    /// What changed in the score at `after`, for the chart footnote that names it. English only,
    /// and never on a translated screen: the Trends caption shows `securityScoreDefinitionNote`
    /// for the score, which needs the same two bases this does. Short, since a chart footnote is
    /// at most three rows and a long reason pushes the other days' clauses out of them. Nil
    /// where the day recorded no basis, as that note is.
    private nonisolated static func securityScoreChangeReason(
        before: String?, after: String?
    ) -> String? {
        guard let after else { return nil }
        let mark = before.flatMap { checkedInStep(before: $0, after: after) }
        switch mark {
        case .leftOut?:
            return "\"Checked in\" now leaves out Macs with no usable date or Jamf binary, which "
                + "can move the score."
        case .countedAgain?:
            return "\"Checked in\" now counts Macs with no usable date or Jamf binary again, "
                + "which can move the score."
        case nil:
            return "Its factors or their weights changed in Config › Scoring."
        }
    }

    /// A note under a deployment-health chart when the visible days were judged at different
    /// levels or floors: the count steps there because the rule did. Nil when every visible
    /// day with the group shares one basis; days without it are skipped, not a change.
    func deploymentLevelsNote(metric: TrendSeries.Metric) -> String? {
        Self.deploymentLevelsNote(of: metric, in: filteredSummaries)
    }

    nonisolated static func deploymentLevelsNote(
        of metric: TrendSeries.Metric, in summaries: [DailySummary]
    ) -> String? {
        let judged = summaries.compactMap { day in
            deploymentGroup(metric, in: day).map { (date: day.date, group: $0) }
        }.sorted { $0.date < $1.date }
        guard let index = judged.indices.dropFirst().last(where: {
            judged[$0].group.basis != judged[$0 - 1].group.basis
        }) else { return nil }
        let (date, group) = judged[index]
        return L("""
            The levels changed on \(date): rows are now at warning from \(group.warningPercent)% \
            failed and at critical from \(group.criticalPercent)%, with at least \
            \(group.minimumInScope) Macs in scope. Earlier days keep the count they were judged \
            with, so the rule can account for the step there.
            """)
    }

    /// The deployment-health group `metric` reads; nil for any other metric.
    nonisolated static func deploymentGroup(
        _ metric: TrendSeries.Metric, in summary: DailySummary
    ) -> DeploymentSummaryGroup? {
        switch metric {
        case .appInstallersAtLevel: return summary.appInstallersHealth
        case .patchPoliciesAtLevel: return summary.patchPolicyHealth
        default: return nil
        }
    }

    /// The metric's values in range since its measurement basis last changed, so a change
    /// over the range compares days measured the same way; every value for a metric with
    /// one definition.
    func comparableValues(metric: TrendSeries.Metric) -> [Double] {
        comparablePoints(metric: metric).map(\.value)
    }

    /// `comparableValues` with their dates, for the AI trend input.
    func comparablePoints(metric: TrendSeries.Metric) -> [TrendPoint] {
        Self.comparablePoints(of: metric, in: filteredSummaries) ?? points(metric: metric)
    }

    /// Whether the two newest measured days in range share a basis; true with fewer than
    /// two measured days, which have no change to compare.
    func latestValuesComparable(metric: TrendSeries.Metric) -> Bool {
        values(metric: metric).count < 2 || comparableValues(metric: metric).count >= 2
    }

    /// The newest run of measured days that share the metric's basis, oldest first; nil for a
    /// metric with one definition. The bases are the ones the alerts, the HTML report and the
    /// period report compare: `securityScoreBasis`, `complianceIsProxy`, `patchPctBasis` and the mobile `osCurrentBasis`,
    /// each beside the day's `scopeBasis` once any day in range leaves unmanaged devices out.
    nonisolated static func comparableValues(
        of metric: TrendSeries.Metric, in summaries: [DailySummary]
    ) -> [Double]? {
        comparablePoints(of: metric, in: summaries)?.map(\.value)
    }

    nonisolated static func comparablePoints(
        of metric: TrendSeries.Metric, in summaries: [DailySummary]
    ) -> [TrendPoint]? {
        guard let measured = basisPoints(of: metric, in: summaries, comparing: .all)
        else { return nil }
        guard let newest = measured.last else { return [] }
        return measured.reversed().prefix { $0.basis == newest.basis }.reversed().map(\.point)
    }

    /// The days in range whose measured value was defined differently from the measured day
    /// before it, oldest first; the chart breaks its line and marks each one.
    func definitionChangeDates(metric: TrendSeries.Metric) -> [Date] {
        Self.definitionChangeDates(of: metric, in: filteredSummaries)
    }

    nonisolated static func definitionChangeDates(
        of metric: TrendSeries.Metric, in summaries: [DailySummary],
        comparing part: BasisPart = .all
    ) -> [Date] {
        guard let measured = basisPoints(of: metric, in: summaries, comparing: part)
        else { return [] }
        return zip(measured.dropFirst(), measured).compactMap { day, before in
            day.basis == before.basis ? nil : day.point.date
        }
    }

    func definitionChangeReason(metric: TrendSeries.Metric) -> String? {
        Self.definitionChangeReason(of: metric, in: filteredSummaries)
    }

    /// What the latest definition change of `metric` in `summaries` changed, for the text
    /// beside its marker. nil when none is in range, and for the deployment counts, whose notes
    /// name their own inputs. The Security Score's reason is English only (see
    /// `securityScoreChangeReason`): the Trends caption shows its own note instead.
    nonisolated static func definitionChangeReason(
        of metric: TrendSeries.Metric, in summaries: [DailySummary],
        comparing part: BasisPart = .all
    ) -> String? {
        guard let measured = basisPoints(of: metric, in: summaries, comparing: part),
              let change = Array(zip(measured.dropFirst(), measured)).last(where: { $0.0.basis != $0.1.basis })
        else { return nil }
        // The scope is compared first: a day that changed both says what the setting did.
        if change.0.basis.scope != change.1.basis.scope {
            return FleetScope.changeReason(from: change.1.basis.scope, to: change.0.basis.scope)
        }
        let now = change.0.basis.metric
        switch metric {
        case .securityScore:
            return securityScoreChangeReason(before: change.1.basis.metric, after: now)
        case .patch where now == DailySummary.deviceWeightedPatchBasis:
            return L("Patch compliance is now weighted by device: the share of all patch title installs on the latest version, so a title on 500 Macs counts for more than one on 5. Before, it averaged each title's own percentage. Jamf Reports 2.9 changed the calculation.")
        case .compliance where now == "true":
            return L("Compliance became an estimate, the share of Macs with FileVault, SIP, Firewall and Gatekeeper all on, because no benchmark results were read that day. Before, it was the benchmark's own results.")
        case .compliance where now == "false":
            return L("Compliance now reads the benchmark's own results, which were first read that day. Before, it was an estimate: the share of Macs with FileVault, SIP, Firewall and Gatekeeper all on.")
        case .stale, .activeDevices:
            if metric == .activeDevices,
               change.0.basis.definition == ActiveDefinition.dated.rawValue,
               change.1.basis.definition != change.0.basis.definition {
                guard let days = now.flatMap(RecordedStaleRule.init(key:))?.days else { return nil }
                return days == 1
                    ? L("Active now counts the Macs with a date within \(days) day. Before, it counted every Mac that was not stale, so a Mac with no date, a date in the future or no Jamf binary counted as active.")
                    : L("Active now counts the Macs with a date within \(days) days. Before, it counted every Mac that was not stale, so a Mac with no date, a date in the future or no Jamf binary counted as active.")
            }
            return staleRuleChangeReason(
                from: change.1.basis.metric.flatMap(RecordedStaleRule.init(key:))?.rule,
                to: now.flatMap(RecordedStaleRule.init(key:))?.rule)
        case .mobileStale, .mobilePlatform(_, .stale):
            guard let before = change.1.basis.metric.flatMap(Int.init), let after = now.flatMap(Int.init)
            else { return nil }
            return L("A mobile device is now stale after more than \(after) days since its last inventory. Before, it was more than \(before) days, and those days could not be counted again.")
        case .mobileOSCurrent where now == MobileSummary.perPlatformFeedBasis,
             .mobilePlatform(_, .osCurrent) where now == MobileSummary.perPlatformFeedBasis:
            return L("The app now judges every mobile device against its own platform's releases, Apple TV and Vision Pro included. Before, only iPhones and iPads were judged.")
        default:
            return nil
        }
    }

    /// What a measured day's value was defined by: the devices it counted (`scope`, "" for the
    /// whole fleet), the metric's own basis, and for Active the count it is (`definition`, an
    /// `ActiveDefinition`; nil for every other metric). Two days compare only when all are equal,
    /// the scope first. Never one joined string: the stale basis is parsed back into a rule.
    struct MetricBasis: Equatable {
        var scope: String
        var metric: String?
        var definition: String?
    }

    /// What two days are compared on. `.all` is every Trends screen, chart and report. A group
    /// line splits it: each workspace's own scope changes (`scopeOnly`) and the one definition
    /// the group's figure is recorded under (`metricOnly`), since the workspaces that stand for a
    /// drawn day differ from day to day and their scopes would break the line for no change.
    /// Only the Security Score and patch compliance are read this way: `scopeOnly` leaves a
    /// metric's own `definition` in the comparison.
    enum BasisPart: Sendable { case all, scopeOnly, metricOnly }

    /// Each measured day of `metric` with its basis, oldest first; nil for a metric with one
    /// definition. A figure whose population the scope changes has one only once a day in range
    /// carries a scope marker, so with the setting off every result is the one it always was.
    private nonisolated static func basisPoints(
        of metric: TrendSeries.Metric, in summaries: [DailySummary],
        comparing part: BasisPart
    ) -> [(point: TrendPoint, basis: MetricBasis)]? {
        let read: (DailySummary) -> (value: Double?, basis: String?)
        switch metric {
        case .securityScore: read = { ($0.securityScore, $0.securityScoreBasis) }
        case .compliance: read = { ($0.compliancePct, $0.complianceIsProxy.map { "\($0)" }) }
        case .patch: read = { ($0.patchPct, $0.patchPctBasis) }
        case .mobileOSCurrent:
            read = { ($0.mobile?.osCurrent?.pct, $0.mobile?.osCurrentBasis) }
        case .appInstallersAtLevel, .patchPoliciesAtLevel:
            read = { summary in
                let group = deploymentGroup(metric, in: summary)
                return (group.map { Double($0.atLevel) }, group?.basis)
            }
        case .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment, .attested:
            // Written once with the figure: a later change to a rule behind a share bumps
            // `ManagementSummary.definition`, and a day counted without the compliance snapshot
            // differs in `basis`, so two measurements are never compared.
            read = { (share(metric, in: $0)?.pctOneDecimal, $0.management?.basis) }
        case .stale: read = { ($0.staleCount.map(Double.init), $0.staleRule?.key) }
        case .activeDevices: read = { ($0.activeDeviceCount.map(Double.init), $0.staleRule?.key) }
        case .mobileStale:
            read = { ($0.mobile?.stale.map(Double.init), $0.mobile?.staleDays.map(String.init)) }
        case .mobilePlatform(let word, .osCurrent):
            read = {
                let entry = $0.mobile?.platforms?[word]
                return (entry?.osCurrent?.pct, entry?.osCurrentBasis)
            }
        case .mobilePlatform(let word, .stale):
            read = {
                let entry = $0.mobile?.platforms?[word]
                return (entry?.stale.map(Double.init), entry?.staleDays.map(String.init))
            }
        default:
            // No basis of its own; a scope marker in range gives it one.
            guard metric.scopeReach != .none, summaries.contains(where: { $0.fleetScope != nil })
            else { return nil }
            read = { (trendValue(metric, in: $0), nil) }
        }
        let reach = metric.scopeReach
        let points = summaries.sorted { $0.date < $1.date }.compactMap { day in
            let reading = read(day)
            return reading.value.map {
                (point: TrendPoint(
                    date: day.parsedDate, value: $0, share: share(metric, in: day)),
                 basis: MetricBasis(
                    scope: part == .metricOnly ? "" : day.scopeBasis(reach),
                    metric: part == .scopeOnly ? nil : reading.basis,
                    definition: metric == .activeDevices ? day.activeDefinition.rawValue : nil))
            }
        }
        switch metric {
        case .stale, .activeDevices, .mobileStale, .mobilePlatform(_, .stale):
            return withUnknownRulesFilled(points)
        default: return points
        }
    }

    /// A stale count from before 2.13 records no rule: it takes the rule of the day before it
    /// (or, at the start, the first day that records one), so an unknown rule never reads as a
    /// definition change. The `definition` is never filled: a day with no ages is `notStale`
    /// whichever rule it inherits.
    private nonisolated static func withUnknownRulesFilled(
        _ points: [(point: TrendPoint, basis: MetricBasis)]
    ) -> [(point: TrendPoint, basis: MetricBasis)] {
        var known = points.first { $0.basis.metric != nil }?.basis.metric
        return points.map { entry in
            if let rule = entry.basis.metric { known = rule }
            return (point: entry.point,
                    basis: MetricBasis(
                        scope: entry.basis.scope, metric: entry.basis.metric ?? known,
                        definition: entry.basis.definition))
        }
    }

    /// The text for a stale rule that changed on a day the old days could not be counted again.
    private nonisolated static func staleRuleChangeReason(
        from before: StaleRule?, to after: StaleRule?
    ) -> String? {
        guard let before, let after, before != after else { return nil }
        return L("A Mac is now stale after more than \(after.days) days since its last \(after.basisPhrase). Before, it was more than \(before.days) days since its last \(before.basisPhrase), and those days could not be counted again from their snapshots.")
    }

    var isEmpty: Bool {
        allSummaries.isEmpty
    }

    /// True when band-history data is available from either ea-results snapshots
    /// or summary.json mscpBands. The pill for `.mscpBandTrend` is visible only
    /// when this is true.
    var hasMSCPBandHistory: Bool {
        cachedBandSeries.values.contains { !$0.isEmpty }
    }

    /// X-axis domain for the mSCP band stacked-area chart.
    ///
    /// Prefers `chartDomain` (summary-driven) so the axis matches the rest of
    /// the Trends screen. Falls back to a domain derived from the selected
    /// baseline's band points when summaries are absent (e.g. deleted collect) but
    /// ea-results-only band data exists. Returns `nil` only when both sources
    /// are empty, in which case the band chart shows the unavailable empty-state.
    var bandChartDomain: ClosedRange<Date>? {
        if let domain = chartDomain { return domain }
        let pts = selectedBandPoints
        guard let first = pts.first?.date, let last = pts.last?.date else { return nil }
        return first <= last ? first...last : last...first
    }

    /// The baseline name whose mSCP band trend is currently surfaced
    /// (selected, or the first when unset).
    var primaryMSCPBaseline: String? {
        selectedMSCPBaseline ?? mscpBaselineNames.first
    }

    /// Build mSCP stacked-area chart series for the SELECTED baseline,
    /// range-filtered to match `filteredSummaries`.
    ///
    /// Returns 5 series (Pass, Low, Med-Low, Medium, High) with device counts.
    /// Used by TrendsView when metric == .mscpBandTrend.
    func mscpStackedSeries() -> [ChartSeries] {
        // The range follows filteredSummaries so the stackplot respects the user-selected
        // trend range.
        MSCPChartDataBuilder.toStackedSeries(points: rangedBandPoints)
    }

    /// Dates (for the SELECTED baseline, range-filtered same as
    /// `mscpStackedSeries()`) whose band point was recovered from a truncated
    /// ea-results file. `TrendsView` annotates these on the band chart so a
    /// salvaged (partial-fleet) day is never mistaken for real fleet change.
    var salvagedBandDates: Set<Date> {
        MSCPChartDataBuilder.salvagedDates(in: rangedBandPoints)
    }

    /// The stored source of every day the band chart draws, in the range the chart shows: a
    /// summary's own `source`, or "jamf-cli" for an ea-results snapshot, which jamf-cli wrote.
    var bandSources: Set<String> {
        Set(rangedBandPoints.map { $0.source ?? "jamf-cli" })
    }

    /// The selected baseline's band points inside the range `filteredSummaries` covers.
    private var rangedBandPoints: [MSCPChartDataBuilder.BandPoint] {
        let points = selectedBandPoints
        guard let start = filteredSummaries.first?.parsedDate,
              let end = filteredSummaries.last?.parsedDate else { return points }
        return points.filter { $0.date >= start && $0.date <= end }
    }

    // MARK: - Band-point cache

    /// Build per-baseline band-history from ea-results snapshots (primary) and
    /// summary.json mscpBands (fallback). `nonisolated static` so it runs off the
    /// main actor inside `computeSnapshot` — the ea-results directory scan is the
    /// expensive part that froze the UI.
    ///
    /// When `profile` is nil (in-memory init path) there is no config.yaml or
    /// dataDir to read, so `buildAllSeries` runs with a non-existent dir and
    /// degrades to summaries-only.
    ///
    /// - Returns: `series` keyed by baseline name, and `names` in display order
    ///   (config order when a config exists, else sorted summary keys). `names`
    ///   is filtered to baselines that actually produced points, so the picker
    ///   never lists an empty series; `configured` keeps them all.
    nonisolated static func computeBandPoints(
        profile: String?, summaries: [DailySummary]
    ) -> (
        series: [String: [MSCPChartDataBuilder.BandPoint]], names: [String],
        configured: [String]
    ) {
        // 1. Resolve the baseline list to use (config order preferred).
        let baselines: [ComplianceBaselineConfig]
        if let profile,
           let workspaceURL = ProfileService.workspaceURL(for: profile),
           let config = ConfigLoader.loadBestEffort(
               from: workspaceURL.appendingPathComponent("config.yaml"),
               defaultsEffect: "Trends lists the baselines its summaries record"),
           let resolved = config.compliance?.resolvedBaselines, !resolved.isEmpty {
            baselines = resolved
        } else {
            baselines = fallbackBaselines(from: summaries)
        }
        guard !baselines.isEmpty else { return ([:], [], []) }

        // 2. Resolve the data directory. With no profile, or a data_dir the path rules refuse,
        //    it is a URL that does not exist, so buildAllSeries reads summaries only and never
        //    the default folder in place of a refused one.
        let dataDir = profile.flatMap { WorkspacePaths.dataDirOrLog(for: $0, category: .report) }
            ?? URL(fileURLWithPath: "/tmp/nonexistent-\(UUID().uuidString)")

        let series = MSCPChartDataBuilder.buildAllSeries(
            baselines: baselines, dataDir: dataDir, summaries: summaries)
        // Preserve config order, but only keep baselines that produced points.
        let names = baselines.map(\.name).filter { !(series[$0]?.isEmpty ?? true) }
        return (series, names, baselines.map(\.name))
    }

    /// Synthesize baseline configs from ALL distinct mscpBands keys across
    /// summaries (sorted), used as a fallback when no config.yaml is readable
    /// (pre-config workspace / in-memory test path). `failuresCountColumn` is
    /// unused when ea-results is absent, so the key stands in for the column.
    nonisolated static func fallbackBaselines(
        from summaries: [DailySummary]
    ) -> [ComplianceBaselineConfig] {
        var seen = Set<String>()
        var names: [String] = []
        for summary in summaries {
            guard let bands = summary.mscpBands else { continue }
            for name in bands.keys where !seen.contains(name) {
                seen.insert(name)
                names.append(name)
            }
        }
        return names.sorted().map {
            ComplianceBaselineConfig(name: $0, failuresCountColumn: $0, ruleCount: nil)
        }
    }

    // MARK: - Dated snapshots

    /// The `kind` snapshots in `dataDir`, oldest first by trusted filename stamp, after the
    /// exclusions every snapshot picker applies.
    nonisolated static func datedSnapshots(
        of kind: String, in dataDir: URL
    ) -> [(url: URL, date: Date)] {
        let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
        guard let files = FileManager.snapshotFolderEntries(in: dir) else { return [] }
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .filter(FileManager.isSelectableSnapshot)
            // Only a trusted stamp dates a snapshot: a stamp from further ahead than another
            // zone explains, or no stamp (a planted mtime), is not a dated snapshot.
            .compactMap { url in
                CloudStorage.trustedSnapshotTimestamp(of: url).map { (url: url, date: $0) }
            }
            .sorted { $0.date < $1.date }
    }

    // MARK: - Patch-compliance history

    /// `resolvingPatch(_:dataDir:)` for `profile`, resolving its data dir the way
    /// `resolvingMobile` does. `nonisolated static` so it runs off the main actor.
    nonisolated static func resolvingPatch(
        _ summaries: [DailySummary], profile: String
    ) -> [DailySummary] {
        // The scan is bounded: one directory listing and at most one successful decode per
        // eligible day (an undecodable file gives way to the next), off the main thread. It
        // is skipped when every recorded figure already carries the device basis (a workspace
        // that began on 2.9).
        // A data_dir the path rules refuse is not swapped for the default folder.
        guard summaries.contains(where: isRecordedPerTitle),
              let dataDir = WorkspacePaths.dataDirOrLog(for: profile, category: .report)
        else { return summaries }
        return resolvingPatch(summaries, dataDir: dataDir)
    }

    /// `summaries` with every day recorded under the old per-title mean (`isRecordedPerTitle`)
    /// moved to the device-weighted figure `recomputePatchPct` finds for it, on the device
    /// basis. A day it finds nothing for keeps what it recorded, so two screens can only
    /// disagree about a patch figure by reading a summary this did not pass through.
    nonisolated static func resolvingPatch(
        _ summaries: [DailySummary], dataDir: URL
    ) -> [DailySummary] {
        let recomputed = recomputePatchPct(dataDir: dataDir, summaries: summaries)
        guard !recomputed.isEmpty else { return summaries }
        return summaries.map { summary in
            recomputed[summary.date].map(summary.withDeviceWeightedPatch) ?? summary
        }
    }

    /// A summary written before `patchPctBasis` recorded the unweighted mean of each
    /// title's percentage; one that recorded no patch figure has nothing to replace.
    private nonisolated static func isRecordedPerTitle(_ summary: DailySummary) -> Bool {
        summary.patchPct != nil && summary.patchPctBasis == nil
    }

    /// The device-weighted patch figure (`PatchStatusService.fleetCompliancePct`) for each
    /// summary recorded under the old per-title mean, from the newest `patch-status`
    /// snapshot stamped that local day, rounded to a tenth as the summary writer records
    /// it. Without it the Patch series would step at the upgrade by however much the two
    /// definitions differ.
    ///
    /// Manifest, `.partial` and sync-conflict files are dropped before ordering, and a
    /// file that does not decode gives way to the next-newest of the same day. A day
    /// with no snapshot of its own, or whose newest readable snapshot has no title on
    /// devices, is absent: its recorded value stands, never a 0.
    ///
    /// - Returns: percentages keyed by summary `date` (`yyyy-MM-dd`).
    nonisolated static func recomputePatchPct(
        dataDir: URL, summaries: [DailySummary]
    ) -> [String: Double] {
        let days = Set(summaries.filter(isRecordedPerTitle).map(\.date))
        guard !days.isEmpty else { return [:] }
        var newestFirstByDay: [String: [URL]] = [:]
        for snapshot in datedSnapshots(of: "patch-status", in: dataDir).reversed() {
            let day = SummaryJSONParser.dateFormatter.string(from: snapshot.date)
            if days.contains(day) { newestFirstByDay[day, default: []].append(snapshot.url) }
        }
        var recomputed: [String: Double] = [:]
        for (day, urls) in newestFirstByDay {
            guard let rows = urls.lazy.compactMap { decodePatchRows(at: $0, inside: dataDir) }.first else { continue }
            if let pct = PatchStatusService.fleetCompliancePct(rows) {
                recomputed[day] = (pct * 10).rounded() / 10
            }
        }
        return recomputed
    }

    private nonisolated static func decodePatchRows(at url: URL, inside root: URL) -> [PatchStatusRow]? {
        guard let data = BoundedFile.readLogged(
            url, inside: root, category: .report, record: false)
        else {
            return nil
        }
        return try? JSONDecoder().decode([PatchStatusRow].self, from: data.nullAsEmptyList)
    }
}

// MARK: - AI insight input

extension FleetInsightInput {
    /// The Trends insight: each of `metrics` with two or more points, valued at its last
    /// point with its first as the prior. `points` is the screen's own series, so the facts
    /// match its pills, and `label` its metric names. Nil when no metric qualifies.
    static func trends(
        metrics: [TrendSeries.Metric],
        points: (TrendSeries.Metric) -> [TrendPoint],
        label: (TrendSeries.Metric) -> String
    ) -> FleetInsightInput? {
        var facts: [Fact] = []
        var spans: [(first: Date, last: Date)] = []
        var snapshots = Set<Date>()
        // Its headline counts devices with band data: coverage, not a measure of health.
        for metric in metrics where metric != .mscpBandTrend {
            let series = points(metric)
            guard series.count >= 2, let first = series.first, let last = series.last else {
                continue
            }
            facts.append(Fact(
                label: metric.insightLabel(label(metric)),
                value: metric.insightValue(last.value), prior: metric.insightValue(first.value),
                polarity: metric.polarity, complement: metric.insightComplement))
            spans.append((first.date, last.date))
            snapshots.formUnion(series.map(\.date))
        }
        guard let notes = trendNotes(facts: facts, spans: spans, snapshots: snapshots) else {
            return nil
        }
        return FleetInsightInput(
            title: "Trend insight",
            focus: "which metrics moved together or against each other over the period, "
                + "and which change matters most.",
            facts: facts, notes: notes)
    }

    /// The range, then what the facts leave unclear: a count's change has no unit and a
    /// neutral count's none at all, so its start and end go here, and a metric recorded
    /// for part of the range names its dates.
    private static func trendNotes(
        facts: [Fact], spans: [(first: Date, last: Date)], snapshots: Set<Date>
    ) -> [String]? {
        guard !facts.isEmpty, let start = snapshots.min(), let end = snapshots.max() else {
            return nil
        }
        // `parsedDate` is `.distantPast` for a summary whose date is not a day.
        func day(_ date: Date) -> String {
            safeDate(date == .distantPast ? "" : SummaryJSONParser.dateFormatter.string(from: date))
        }
        var notes = ["Range: \(day(start)) to \(day(end)), \(snapshots.count) snapshots. "
            + "Each value is the last snapshot in the range and its prior is the first."]
        for (fact, span) in zip(facts, spans) {
            if case .count = fact.value, let prior = fact.prior {
                notes.append(
                    "\(fact.label): \(prior.text(format: .standard)) at the start, "
                        + "\(fact.value.text(format: .standard)) at the end.")
            }
            if span.first != start || span.last != end {
                notes.append("\(fact.label): compared from \(day(span.first)) to "
                    + "\(day(span.last)), its first and last snapshots in the range.")
            }
        }
        return notes
    }
}

private extension TrendSeries.Metric {
    /// The screen's label, with what a count of "stale" computers means: "Stale Computers (>30d)"
    /// alone read as a statement about how old the computers are.
    func insightLabel(_ screenLabel: String) -> String {
        self == .stale ? screenLabel + " — computers with no recent check-in" : screenLabel
    }

    /// A percentage where the screen shows one, a count where it shows none, and the two
    /// composite scores as numbers, so a metric added later is described by its unit.
    func insightValue(_ value: Double) -> FleetInsightInput.Value {
        switch self {
        case .stability, .securityScore: return .number(value)
        default:
            if unit == "%" { return .percent(value) }
            return wholeInt(value).map { .count($0) } ?? .number(value)
        }
    }

    /// The other side of a device share, where the rest of the fleet is a plain statement.
    var insightComplement: String? {
        switch self {
        case .fileVault: return "not encrypted"
        case .edrAgent, .agent: return "not installed"
        default: return nil
        }
    }
}
