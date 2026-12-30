import Foundation

/// Thin IO shell: gathers a profile's summaries, extension-attribute snapshots
/// and config, then hands the pure model and emitter the work.
enum PeriodReportService {

    enum ServiceError: Error, Equatable, LocalizedError {
        case noDataInPeriod
        /// A confirmed Protect-only workspace: its summaries and EA snapshots from before it
        /// dropped Jamf Pro are not a period's figures.
        case noJamfPro
        var errorDescription: String? {
            switch self {
            case .noJamfPro:
                L("This workspace reports on Jamf Protect only, and the period report is built from Jamf Pro figures.")
            case .noDataInPeriod:
                L("No collected data falls inside that period, so there is nothing to report.")
            }
        }
    }

    /// Everything this profile could report on, fleet metrics first.
    static func catalog(profile: String) -> [PeriodMetric] {
        var cache = PeriodEACache()
        return catalog(profile: profile, summaries: nil, cache: &cache)
    }

    private static func catalog(
        profile: String, summaries: [DailySummary]?, cache: inout PeriodEACache
    ) -> [PeriodMetric] {
        if EnvironmentProfiles.showsProtectOnlyReport(workspace: profile) { return [] }
        let summaries = summaries ?? loadSummaries(profile: profile)
        let config = loadConfig(profile: profile)
        return PeriodMetricCatalog.fleetMetrics(in: summaries)
            + PeriodMetricCatalog.eaMetrics(
                names: eaNames(profile: profile, cache: &cache),
                customEAs: config?.customEas ?? [],
                securityAgents: config?.securityAgents ?? [])
    }

    /// What the sheet draws for one period choice.
    struct Reading: Sendable {
        var catalog: [PeriodMetric] = []
        var isProtectOnly = false
        var attributesUnread = false
        var syncedProvider: CloudStorage.Provider?
        /// Reporting Macs and distinct values of each attribute offered with no configured value.
        var cardinality: [String: (devices: Int, distinct: Int)] = [:]
        var cache: PeriodEACache
    }

    /// Reads off the caller's actor, decoding the newest results file and the period's two ends
    /// once each. nil when the task was cancelled.
    nonisolated static func reading(
        profile: String, kind: ReportPeriod.Kind, summaries: [DailySummary],
        cache: PeriodEACache, now: Date = Date()
    ) async -> Reading? {
        guard !Task.isCancelled else { return nil }
        let provider = (try? WorkspacePaths.outputDir(for: profile))
            .flatMap { CloudStorage.syncProvider(for: $0) }
        if EnvironmentProfiles.showsProtectOnlyReport(workspace: profile) {
            return Reading(isProtectOnly: true, syncedProvider: provider, cache: cache)
        }
        var cache = cache
        let unread = attributesUnread(profile: profile, cache: &cache)
        let offered = catalog(profile: profile, summaries: summaries, cache: &cache)
        let cardinality = cardinalityBatch(
            profile: profile, eas: offered.compactMap(\.unconfiguredEAName),
            period: resolvedPeriod(profile: profile, kind: kind, now: now, summaries: summaries),
            cache: &cache)
        guard !Task.isCancelled else { return nil }
        cache.dropUnused()
        return Reading(
            catalog: offered, attributesUnread: unread, syncedProvider: provider,
            cardinality: cardinality, cache: cache)
    }

    /// Fleet metrics only. Extension attributes are opt-in: a value can be a
    /// username, serial or certificate subject, and this report is destined for
    /// a document someone forwards.
    static func defaultSelection(from catalog: [PeriodMetric]) -> [String] {
        catalog.filter { $0.source == .fleet }.map(\.id)
    }

    /// Drops saved selections that name a metric no longer offered — a profile
    /// whose EA disappeared should not show an error for a choice it no longer
    /// has.
    static func pruneSelection(_ selection: [String], available: [PeriodMetric]) -> [String] {
        let ids = Set(available.map(\.id))
        return selection.filter { ids.contains($0) }
    }

    /// Reporting devices and distinct values for an attribute, so the picker can
    /// warn about identifier-shaped ones before they are chosen.
    ///
    /// Once a period has resolved, this checks BOTH boundary snapshots — an
    /// attribute can be identifier-shaped at the start of the window and
    /// status-shaped at the end (or vice versa) — and returns whichever
    /// reading looks more like an identifier. Without a period (not yet
    /// resolved), it falls back to the newest snapshot. For more than one
    /// attribute, prefer `cardinalityBatch` — this reloads `ea-results` on
    /// every call.
    static func cardinality(
        profile: String, ea: String, period: ReportPeriod? = nil
    ) -> (devices: Int, distinct: Int) {
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else { return (0, 0) }
        var cache = PeriodEACache()
        return best(of: ea, in: boundarySnapshots(dataDir: dataDir, period: period, cache: &cache))
    }

    /// Cardinality for several attributes at once, loading the resolved
    /// period's boundary snapshots — or the newest snapshot, with no period —
    /// exactly ONCE and sharing them across every attribute. On a large EA
    /// set this avoids `cardinality(profile:ea:period:)`'s per-attribute
    /// reload: two `ea-results` decodes total here versus two per attribute
    /// there.
    static func cardinalityBatch(
        profile: String, eas: [String], period: ReportPeriod? = nil
    ) -> [String: (devices: Int, distinct: Int)] {
        var cache = PeriodEACache()
        return cardinalityBatch(profile: profile, eas: eas, period: period, cache: &cache)
    }

    private static func cardinalityBatch(
        profile: String, eas: [String], period: ReportPeriod?, cache: inout PeriodEACache
    ) -> [String: (devices: Int, distinct: Int)] {
        guard !eas.isEmpty, let dataDir = try? WorkspacePaths.dataDir(for: profile)
        else { return [:] }
        let snapshots = boundarySnapshots(dataDir: dataDir, period: period, cache: &cache)
        return Dictionary(uniqueKeysWithValues: eas.map { ($0, best(of: $0, in: snapshots)) })
    }

    /// The period's start/end snapshots, or the newest snapshot when there is
    /// no period yet.
    private static func boundarySnapshots(
        dataDir: URL, period: ReportPeriod?, cache: inout PeriodEACache
    ) -> [PeriodEASnapshot] {
        let days = period.map { [$0.start.resolved, $0.end.resolved] } ?? [Date()]
        return days.compactMap {
            // A reading nobody waits for any more decodes no further file.
            Task.isCancelled ? nil
                : PeriodEAReader.load(dataDir: dataDir, on: $0, cache: &cache)
        }
    }

    /// The more identifier-shaped of an attribute's readings across the
    /// supplied (already-loaded) snapshots.
    ///
    /// `PeriodMetricCatalog.looksLikeIdentifier` requires a minimum sample
    /// size before the ratio counts at all, so ranking by ratio alone can let
    /// a tiny, coincidentally all-distinct snapshot (e.g. 3 devices, 3
    /// values) outrank a well-sampled one that actually clears the
    /// identifier threshold (e.g. 200 devices, 190 values). Flagged status is
    /// therefore the primary key; the ratio is only a tiebreak between two
    /// readings that agree on flagged-ness.
    private static func best(
        of ea: String, in snapshots: [PeriodEASnapshot]
    ) -> (devices: Int, distinct: Int) {
        snapshots.map { $0.cardinality(of: ea) }.max(by: isRankedBelow) ?? (0, 0)
    }

    private static func isRankedBelow(
        _ lhs: (devices: Int, distinct: Int), _ rhs: (devices: Int, distinct: Int)
    ) -> Bool {
        let lhsFlagged = PeriodMetricCatalog.looksLikeIdentifier(
            distinct: lhs.distinct, devices: lhs.devices)
        let rhsFlagged = PeriodMetricCatalog.looksLikeIdentifier(
            distinct: rhs.distinct, devices: rhs.devices)
        if lhsFlagged != rhsFlagged { return rhsFlagged }
        return identifierRatio(lhs) < identifierRatio(rhs)
    }

    /// The share of distinct values among reporting devices — higher means
    /// more identifier-shaped. Guards the empty-devices case rather than
    /// dividing by zero.
    private static func identifierRatio(_ c: (devices: Int, distinct: Int)) -> Double {
        guard c.devices > 0 else { return 0 }
        return Double(c.distinct) / Double(c.devices)
    }

    /// The period a picker choice resolves to, so a caller can evaluate
    /// against real boundaries before a report is actually generated.
    static func resolvedPeriod(
        profile: String, kind: ReportPeriod.Kind, now: Date = Date(),
        summaries: [DailySummary]? = nil
    ) -> ReportPeriod? {
        if EnvironmentProfiles.showsProtectOnlyReport(workspace: profile) { return nil }
        let dates = (summaries ?? loadSummaries(profile: profile)).compactMap { dayDate($0.date) }
        return ReportPeriod.resolve(kind: kind, availableDates: dates, now: now)
    }

    /// `generate` off the caller's actor, for the sheet.
    nonisolated static func generateOffMain(
        profile: String, kind: ReportPeriod.Kind, metricIDs: [String],
        summaries: [DailySummary], cache: PeriodEACache
    ) async throws -> URL {
        try generate(
            profile: profile, kind: kind, metricIDs: metricIDs, summaries: summaries, cache: cache)
    }

    @discardableResult
    static func generate(
        profile: String, kind: ReportPeriod.Kind, metricIDs: [String], now: Date = Date(),
        summaries given: [DailySummary]? = nil, cache: PeriodEACache = PeriodEACache()
    ) throws -> URL {
        if EnvironmentProfiles.showsProtectOnlyReport(workspace: profile) {
            throw ServiceError.noJamfPro
        }
        let summaries = given ?? loadSummaries(profile: profile)
        guard let period = resolvedPeriod(
            profile: profile, kind: kind, now: now, summaries: summaries)
        else { throw ServiceError.noDataInPeriod }
        var cache = cache
        let all = catalog(profile: profile, summaries: summaries, cache: &cache)
        let wanted = metricIDs.isEmpty ? defaultSelection(from: all) : metricIDs
        let selected = all.filter { wanted.contains($0.id) }

        var eaSnapshots: [PeriodEASnapshot] = []
        var unreadEADays: [Date] = []
        // Asked for, not `selected`: an unreadable newest file drops every attribute from `all`.
        if wanted.contains(where: { $0.hasPrefix("ea:") }),
           let dataDir = try? WorkspacePaths.dataDir(for: profile) {
            eaSnapshots = [period.start.resolved, period.end.resolved].compactMap { day in
                PeriodEAReader.load(dataDir: dataDir, on: day, cache: &cache) {
                    unreadEADays.append($0)
                }
            }
        }

        var model = Localization.english {
            PeriodReportModel.build(
                period: period, metrics: selected, summaries: summaries,
                eaSnapshots: eaSnapshots, profile: profile, generatedAt: now)
        }
        model.unreadEADays = unreadEADays

        let dir = try WorkspacePaths.outputDir(for: profile)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(ExportNaming.filename(
            kind: PeriodReportEmitter.reportKind(for: model),
            profile: profile, ext: "xlsx", now: now))
        let percent = DisplayConfigLoader.percentFormat(profile: profile)
        let scope = SiteScope.persisted(profile: profile)
        try Localization.english {
            try PeriodReportEmitter.emit(model: model, to: url, percent: percent, siteScope: scope)
        }
        return url
    }

    // MARK: - IO

    private static func loadSummaries(profile: String) -> [DailySummary] {
        TrendStore.readSummaries(profile: profile)
    }

    private static func loadConfig(profile: String) -> ReportConfig? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        return ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"),
            defaultsEffect: "extension attributes are offered without their configured counts")
    }

    /// The newest `ea-results` file is there and gives no reading, so no attribute is offered.
    static func attributesUnread(profile: String) -> Bool {
        var cache = PeriodEACache()
        return attributesUnread(profile: profile, cache: &cache)
    }

    private static func attributesUnread(profile: String, cache: inout PeriodEACache) -> Bool {
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else { return false }
        var unread = false
        _ = PeriodEAReader.load(dataDir: dataDir, on: Date(), cache: &cache) { _ in unread = true }
        return unread
    }

    private static func eaNames(profile: String, cache: inout PeriodEACache) -> [String] {
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile),
              let snap = PeriodEAReader.load(dataDir: dataDir, on: Date(), cache: &cache)
        else { return [] }
        return snap.valuesByEA.keys.sorted()
    }

    private static func dayDate(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
        return f.date(from: s)
    }
}

extension PeriodMetric {
    /// The attribute's name when it has no configured value: the kind the identifier warning is
    /// about.
    var unconfiguredEAName: String? {
        guard case .extensionAttribute(let name, let match) = source, match == nil
        else { return nil }
        return name
    }
}
