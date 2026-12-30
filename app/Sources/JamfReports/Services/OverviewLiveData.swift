import Foundation

/// One row of the Overview's Recent Activity table. Optional fields render as
/// "—": a jamf-cli inventory carries no failed-rule count and often no
/// department, and a PASS pill or a check mark for them would misstate the Mac.
struct RecentDeviceRow: Identifiable, Sendable, Hashable {
    let id: String
    let name: String
    let serial: String
    var jamfID: String? = nil
    let os: String
    let user: String
    var department: String? = nil
    var fileVault: Bool? = nil
    var failedRules: Int? = nil
    let lastSeen: String
    var isStale: Bool = false

    var numericJamfID: String? {
        guard let trimmed = jamfID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return trimmed
    }
}

extension RecentDeviceRow {
    init(demo row: DeviceRow) {
        self.init(
            id: row.serial, name: row.name, serial: row.serial, jamfID: row.jamfID,
            os: row.os, user: row.user, department: row.dept, fileVault: row.fileVault,
            failedRules: row.fails, lastSeen: row.lastSeen,
            isStale: row.lastSeen.contains("day")
        )
    }

    init(record: DeviceInventoryRecord, failedRules: Int?, policy: SecurityControlPolicy) {
        self.init(
            id: record.id, name: record.displayName, serial: record.serial,
            jamfID: record.jamfID, os: record.osVersion,
            user: record.email.isEmpty ? record.user : record.email,
            department: record.department.isEmpty ? nil : record.department,
            fileVault: record.fileVaultEnabled(policy: policy),
            failedRules: failedRules,
            lastSeen: Self.lastSeenLabel(record),
            isStale: record.stale
        )
    }

    /// The Devices screen's wording: "Today", "1 day", "12 days".
    static func lastSeenLabel(_ record: DeviceInventoryRecord) -> String {
        if let days = record.daysSinceContact {
            if days <= 0 { return L("Today") }
            return days == 1 ? L("1 day") : L("\(days) days")
        }
        return record.lastContact.isEmpty ? L("Unknown") : record.lastContact
    }
}

/// What the Overview's data-driven sections show on a live profile, read off
/// the main actor in one pass. A section with nothing to show carries the
/// reason in `unavailable` instead of rendering an empty or invented card.
struct OverviewLiveData: Sendable {
    var osDistribution: [OSDistribution] = []
    /// Share of Macs on the newest release of their own major version; nil
    /// when no SOFA feed is cached, so "current" cannot be judged.
    var osCurrentShare: Double?
    var osDeviceCount = 0
    var osVersionCount = 0

    var failingRules: [FailingRule] = []
    /// Distinct rules failing on at least one Mac.
    var failingRuleCount = 0
    /// Failures summed over every failing rule, not only the ones kept.
    var failingRuleFailures = 0
    /// The benchmark or baseline the rules belong to.
    var failingRulesLabel = ""
    /// Macs whose results the rule counts come from; 0 when unknown.
    var failingRulesReportingMacs = 0

    var agents: [SecurityAgent] = []
    /// The newest `pro overview`'s unmanaged Mac count, read with the switch on beside the agent
    /// cards: the whole-fleet Mac total of a managed-only day is the day's total plus this
    /// (`FleetScope.keptMacTotal`). nil when there is no readable overview.
    var overviewUnmanagedMacs: Int?
    /// Configured agents no Mac reports a value for — usually a column name
    /// that does not match the extension attribute.
    var agentsWithoutValues: [String] = []

    var recentDevices: [RecentDeviceRow] = []

    var unavailable: [OverviewSection: OverviewUnavailable] = [:]

    static let empty = OverviewLiveData()

    /// Sections whose content this type carries.
    static let sections: Set<OverviewSection> = [
        .osDistribution, .topFailingRules, .securityAgents, .recentActivity,
    ]
}

/// Reads what `OverviewLiveData` holds from the workspace. Disk IO throughout.
enum OverviewLiveDataLoader {
    static let recentLimit = 8
    static let osRowLimit = 6
    /// Rules kept for the drill-down; the card shows the first six.
    static let rulesKept = 50

    /// Why no section can be read: no workspace, or a data folder the path rules refuse, which
    /// is not a workspace that "isn't set up".
    private static func noDataFolder(
        _ refusal: Result<URL, WorkspacePaths.DataDirRefusal>?
    ) -> OverviewUnavailable {
        switch refusal {
        case nil, .success?:
            OverviewUnavailable(reason: L("This profile's workspace isn't set up yet."))
        case .failure(.folderNotUsed)?:
            OverviewUnavailable(
                reason: L("The data folder config.yaml names is not used on this Mac; Config Doctor says why"),
                remedy: .config)
        case .failure(.configUnreadable)?:
            OverviewUnavailable(
                reason: L("config.yaml could not be read, so the data folder is not known; Config Doctor says why"),
                remedy: .config)
        }
    }

    /// Only `sections` are read, so a hidden Recent Activity never pays for
    /// the device inventory. Nonisolated async, so it runs off the main actor
    /// but in the caller's task: cancelling that task throws `CancellationError`
    /// at the next section instead of returning data nobody will show.
    ///
    /// `scope` leaves the unmanaged Macs out of Recent Activity, the one section built from the
    /// per-Mac inventory. The OS distribution, the failing rules and the agent cards count whole
    /// fleet by design (Decision 4): `inventory-summary` and the benchmarks are aggregates, and
    /// `ea-results` rows carry no ID or serial to join to the managed flag.
    static func load(
        profile: String, sections: Set<OverviewSection>, scope: FleetScope = .whole
    ) async throws -> OverviewLiveData {
        var data = OverviewLiveData()
        let wanted = sections.intersection(OverviewLiveData.sections)
        guard !wanted.isEmpty else { return data }
        let dataDir: URL
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let dir)?:
            dataDir = dir
        case let refusal:
            let why = noDataFolder(refusal)
            for section in wanted { data.unavailable[section] = why }
            return data
        }
        let config = loadConfig(profile: profile)
        if wanted.contains(.osDistribution) {
            try Task.checkCancellation()
            loadOSDistribution(into: &data, dataDir: dataDir)
        }
        try Task.checkCancellation()
        let benchmarks = wanted.contains(.topFailingRules)
            ? ComplianceBenchmarksService.load(profile: profile)
            : ComplianceBenchmarksService.Snapshot.empty
        let baseline = config?.compliance?.resolvedBaselines.first
        let agents = (config?.securityAgents ?? []).filter {
            !$0.column.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let needsEA = (wanted.contains(.topFailingRules) && benchmarks.rules.isEmpty
                       && baseline?.failuresListColumn != nil)
            || (wanted.contains(.securityAgents) && !agents.isEmpty)
            || (wanted.contains(.recentActivity) && baseline != nil)
        try Task.checkCancellation()
        let results = needsEA ? loadEARows(dataDir: dataDir) : (rows: nil, unread: false)
        let eaRows = results.rows
        if wanted.contains(.topFailingRules) {
            loadFailingRules(into: &data, benchmarks: benchmarks, baseline: baseline,
                             eaRows: eaRows, unread: results.unread)
        }
        if wanted.contains(.securityAgents) {
            let labels = MetricLabelInputs.agentLabels(
                agentNames: (config?.securityAgents ?? []).map(\.name))
            loadAgents(into: &data, agents: agents, labels: labels, eaRows: eaRows,
                       unread: results.unread)
            if scope.excludesUnmanaged {
                data.overviewUnmanagedMacs = SiteScope.fleetTotal(
                    SummaryScopeRun.overviewRows(dataDir: dataDir), resource: "Unmanaged Computers")
            }
        }
        if wanted.contains(.recentActivity) {
            try Task.checkCancellation()
            loadRecentActivity(into: &data, profile: profile, baseline: baseline,
                               eaRows: eaRows, scope: scope)
        }
        try Task.checkCancellation()
        return data
    }

    // MARK: Sections

    private static func loadOSDistribution(into data: inout OverviewLiveData, dataDir: URL) {
        guard let raw = try? ReportEngine.loadLatestSnapshotData(
                  kind: "inventory-summary", dataDir: dataDir),
              let rows = try? JSONDecoder().decode(
                  [InventorySummaryRow].self, from: raw.nullAsEmptyList),
              !rows.isEmpty else {
            data.unavailable[.osDistribution] = OverviewUnavailable(
                reason: L("No inventory summary yet. Every collect writes one."),
                remedy: .sources)
            return
        }
        let counts = Dictionary(rows.map { ($0.osVersion, $0.count) }, uniquingKeysWith: +)
        let sofa = SOFAFeedService.load(dataDir: dataDir, recording: false).rows.filter { $0.platform == "macOS" }
        let built = osDistribution(counts: counts,
                                   latestByMajor: SOFAFeedService.latestByMajor(sofa),
                                   limit: osRowLimit)
        data.osDistribution = built.rows
        data.osCurrentShare = built.currentShare
        data.osDeviceCount = built.total
        data.osVersionCount = built.versions
    }

    static func loadFailingRules(
        into data: inout OverviewLiveData,
        benchmarks: ComplianceBenchmarksService.Snapshot,
        baseline: ComplianceBaselineConfig?,
        eaRows: [EAResultRow]?,
        unread: Bool = false
    ) {
        if !benchmarks.rules.isEmpty {
            let built = failingRules(benchmarks: benchmarks)
            data.failingRules = Array(built.rules.prefix(rulesKept))
            data.failingRuleCount = built.rules.count
            data.failingRuleFailures = built.rules.reduce(0) { $0 + $1.fails }
            data.failingRulesLabel = built.label
            data.failingRulesReportingMacs = built.reportingMacs
            return
        }
        guard let baseline, let listColumn = baseline.failuresListColumn else {
            // A benchmarks read that failed is not "collect Compliance Benchmarks".
            if let failure = benchmarks.loadError {
                data.unavailable[.topFailingRules] = OverviewUnavailable(
                    reason: ComplianceBenchmarksService.text(for: failure),
                    remedy: failure.rerunCollectionHelps ? .sources : .config)
                return
            }
            data.unavailable[.topFailingRules] = OverviewUnavailable(
                reason: L("Map your compliance failures-list extension attribute (compliance.failures_list_column) in Config, or collect Compliance Benchmarks with a Jamf Platform API profile."),
                remedy: .config)
            return
        }
        guard let eaRows else {
            data.unavailable[.topFailingRules] = noEAResults(unread: unread)
            return
        }
        let built = failingRules(rows: eaRows, listColumn: listColumn, baseline: baseline.name)
        guard built.reportingMacs > 0 else {
            data.unavailable[.topFailingRules] = OverviewUnavailable(
                reason: L("No Mac reports \"\(listColumn)\" in the collected extension attributes. Check the column name in Config."),
                remedy: .config)
            return
        }
        data.failingRules = Array(built.rules.prefix(rulesKept))
        data.failingRuleCount = built.rules.count
        data.failingRuleFailures = built.rules.reduce(0) { $0 + $1.fails }
        data.failingRulesLabel = ConfigSchema.displayText(baseline.name)
        data.failingRulesReportingMacs = built.reportingMacs
    }

    private static func loadAgents(
        into data: inout OverviewLiveData,
        agents: [SecurityAgentConfig],
        labels: [String: String],
        eaRows: [EAResultRow]?,
        unread: Bool
    ) {
        guard !agents.isEmpty else {
            data.unavailable[.securityAgents] = OverviewUnavailable(
                reason: L("List your security agents under Security Agents in Config."),
                remedy: .config)
            return
        }
        guard let eaRows else {
            data.unavailable[.securityAgents] = noEAResults(unread: unread)
            return
        }
        let coverage = SecurityAgentCoverage.compute(rows: eaRows, agents: agents)
        let reported = coverage.filter { $0.reporting > 0 }
        guard !reported.isEmpty else {
            data.unavailable[.securityAgents] = OverviewUnavailable(
                reason: L("No Mac reports a value for any configured agent's column. Check each column matches its extension attribute's name in Config."),
                remedy: .config)
            return
        }
        // Until the view re-expresses them against the summary's device count
        // (`agents(_:overFleet:)`), the share is of the Macs ea-results knows about.
        let known = MSCPComplianceService.allDistinctDeviceIds(in: eaRows).count
        data.agents = reported.map {
            SecurityAgent(
                name: $0.name, installed: $0.installed,
                pct: SecurityAgentCoverage.percent(installed: $0.installed, fleet: known) ?? 0,
                column: $0.column, trend: nil)
        }
        data.agentsWithoutValues = coverage.filter { $0.reporting == 0 }
            .map { labels[$0.name] ?? ConfigSchema.displayText($0.name) }
    }

    private static func loadRecentActivity(
        into data: inout OverviewLiveData,
        profile: String,
        baseline: ComplianceBaselineConfig?,
        eaRows: [EAResultRow]?,
        scope: FleetScope
    ) {
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        guard !inventory.devices.isEmpty else {
            data.unavailable[.recentActivity] = OverviewUnavailable(
                reason: inventory.computersUnreadable == nil
                    ? L("No computer inventory yet. A collect writes it.")
                    : L("Computers snapshot: could not be read"),
                remedy: .sources)
            return
        }
        let counts = baseline.flatMap { base in
            eaRows.map { failureCounts(rows: $0, countColumn: base.failuresCountColumn) }
        } ?? [:]
        // The table lists the Macs its "of N Macs" label counts, the ones the summary keeps; a Mac
        // the keys cannot place stays.
        let kept = scope.partition(inventory.devices, keys: inventory.keys).kept
        // A row's check-in is the later of the two Mac files', so count to the newer file's day,
        // never past now: a stamp carries no zone and can read ahead. With neither dated, now.
        let now = Date()
        let dated = ["computers", "device-compliance"].compactMap { inventory.fileDates[$0] }
        let asOf = min(dated.max() ?? now, now)
        let rule = StaleRule(days: inventory.staleDays, basis: inventory.staleBasis)
        // Judged before the sort, so a dated Mac and a count-only one compare on the same day.
        let shown = kept.map { judged($0, rule: rule, asOf: asOf) }
        data.recentDevices = recentDevices(shown, limit: recentLimit).map { record in
            RecentDeviceRow(
                record: record,
                failedRules: failedRules(for: record, eaCounts: counts),
                policy: inventory.securityPolicy)
        }
    }

    /// The record with its stale mark and check-in age as of `asOf`, counted from its dates.
    /// The loader counted both at today's clock.
    private static func judged(
        _ record: DeviceInventoryRecord, rule: StaleRule, asOf: Date
    ) -> DeviceInventoryRecord {
        var shown = record
        shown.stale = FleetDeviceStore.judged(record).isStale(rule, now: asOf)
        if let checkIn = record.checkInDate {
            shown.daysSinceContact = max(StaleRule.wholeDays(from: checkIn, to: asOf), 0)
        }
        return shown
    }

    // MARK: Pure builders (tested)

    /// The Macs an agent share divides by. An agent's installed count counts every Mac that
    /// reports (its `ea-results` rows cannot be joined to the managed flag), so with the scope on
    /// it divides by the whole fleet the summary's EDR figure divides by (`wholeMacs`).
    /// A day whose aggregate counted every Mac holds the kept Macs plus the ones the marker says it
    /// left out, exactly what the writer stored, so the stored count is not read there: a value
    /// that differs is damaged. A day whose total was already managed-only holds only the rows this
    /// login reads in `macsLeftOut`, so it reads the count the marker stored (not below the day's
    /// kept Macs), else the day's total plus the overview's own unmanaged count.
    /// `overviewUnmanaged` is `OverviewLiveData`'s, today's, so only that fallback is approximate.
    /// A scoped day whose left-out count cannot be read has no whole fleet: 0, as with no summary,
    /// which every agent card reads as an unknown fleet (`fleetCount <= 0`), never as no Macs:
    /// it drops "of N" and keeps the loader's share, over the Macs `ea-results` lists.
    static func wholeFleetMacs(of summary: DailySummary?, overviewUnmanaged: Int? = nil) -> Int {
        guard let summary else { return 0 }
        guard let marker = summary.fleetScope, marker.scopesMacs else {
            return summary.totalDevices
        }
        guard marker.macsBase?.hasSuffix(DailySummary.managedOnlyBaseSuffix) == true else {
            return marker.macsLeftOut.map { summary.totalDevices + $0 } ?? 0
        }
        if let whole = marker.macsWholeFleet, whole >= summary.totalDevices { return whole }
        return (overviewUnmanaged ?? marker.macsLeftOut).map { summary.totalDevices + $0 } ?? 0
    }

    /// Agent cards as a share of `fleet`, the latest summary's device count —
    /// the denominator the daily summary's EDR figure uses, so a Mac with no
    /// value counts as not connected. The share is unchanged while the fleet is unknown.
    ///
    /// The daily summary records coverage day by day for one agent only, the first configured
    /// (`edrAgentName`), so `edrSeries`, its values oldest first, gives that agent a trend and
    /// every other agent none: no series, no direction.
    static func agents(
        _ agents: [SecurityAgent], overFleet fleet: Int,
        edrAgentName: String? = nil, edrSeries: [Double] = [], agentNames: [String]? = nil
    ) -> [SecurityAgent] {
        // Numbered over the configured names, as Trends and the EDR picker number them, so an
        // agent keeps its label when a name that sorts before it reports no value.
        let labels = MetricLabelInputs.agentLabels(
            agentNames: (agentNames ?? []) + agents.map(\.name))
        return agents.map { agent in
            SecurityAgent(
                name: agent.name, installed: agent.installed,
                pct: SecurityAgentCoverage.percent(installed: agent.installed, fleet: fleet)
                    ?? agent.pct,
                column: agent.column,
                trend: agent.name == edrAgentName ? trend(of: edrSeries) : nil,
                shownName: labels[agent.name]
                    ?? labels[SecurityScoreInputs.agentKey(agent.name)])
        }
    }

    /// Direction of the last two values of a coverage series, compared at the precision the
    /// card prints (a tenth of a point). Nil with fewer than two values.
    static func trend(of series: [Double]) -> SecurityAgent.Trend? {
        guard series.count >= 2 else { return nil }
        let latest = (series[series.count - 1] * 10).rounded()
        let previous = (series[series.count - 2] * 10).rounded()
        if latest > previous { return .up }
        return latest < previous ? .down : .flat
    }

    /// Versions by device count, the rest rolled into "Other" past `limit`.
    /// `currentShare` is nil without a SOFA feed.
    static func osDistribution(
        counts: [String: Int], latestByMajor: [Int: String], limit: Int
    ) -> (rows: [OSDistribution], currentShare: Double?, total: Int, versions: Int) {
        // "26.7" and "26.7.0" are one release (`OSVersionName`).
        let valid = Dictionary(
            counts.filter { $0.value > 0 && OSVersionName.isMeasured($0.key) }
                .map { (OSVersionName.normalized($0.key), $0.value) },
            uniquingKeysWith: +)
        let total = valid.values.reduce(0, +)
        guard total > 0 else { return ([], nil, 0, 0) }
        let ranked = valid.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key > $1.key }
        let shown = ranked.count > limit ? Array(ranked.prefix(max(limit - 1, 1))) : ranked
        func pct(_ count: Int) -> Double { (Double(count) / Double(total) * 1000).rounded() / 10 }
        let colors = ChartPalette.hexes(for: .version, keys: shown.map(\.key), scheme: .dark)
        var rows: [OSDistribution] = zip(shown, colors).map { entry, color -> OSDistribution in
            let current = SOFAFeedService.isCurrent(entry.key, latestByMajor: latestByMajor) == true
            return OSDistribution(version: "macOS \(entry.key)", count: entry.value,
                                  pct: pct(entry.value), colorHex: color, current: current,
                                  release: entry.key)
        }
        let otherCount = total - shown.reduce(0) { $0 + $1.value }
        if otherCount > 0 {
            rows.append(OSDistribution(
                version: "Other (\(ranked.count - shown.count) versions)", count: otherCount,
                pct: pct(otherCount), colorHex: ChartPalette.neutralHex, current: false))
        }
        var share: Double?
        if !latestByMajor.isEmpty {
            let current = valid.filter {
                SOFAFeedService.isCurrent($0.key, latestByMajor: latestByMajor) == true
            }.values.reduce(0, +)
            share = pct(current)
        }
        return (rows, share, total, valid.count)
    }

    /// Failing rules from a Compliance Benchmarks snapshot. Aggregating across
    /// benchmarks would double-count Macs, so with several the first is used —
    /// the one the Compliance Benchmarks screen opens on. `reportingMacs` is how
    /// many Macs that benchmark evaluated.
    static func failingRules(
        benchmarks snapshot: ComplianceBenchmarksService.Snapshot
    ) -> (rules: [FailingRule], label: String, reportingMacs: Int) {
        let names = snapshot.benchmarks
        let scoped = names.count > 1 ? snapshot.filtered(to: names[0]) : snapshot
        let label = names.first.map(ConfigSchema.displayText) ?? L("Compliance Benchmark")
        let rules = scoped.rules.compactMap { rule -> FailingRule? in
            guard let failed = rule.failed, failed > 0 else { return nil }
            // The title, which a benchmark always carries; the ID only when a row lacks one.
            let name = rule.rule.isEmpty ? rule.ruleId : rule.rule
            return FailingRule(ruleID: name, fails: failed, baseline: label)
        }
        // Every rule of a benchmark is evaluated on the same Macs; the largest
        // count covers a rule that skipped a Mac.
        return (ranked(rules), label, scoped.rules.map(\.devices).max() ?? 0)
    }

    /// Failing rules from the failures-list extension attribute: a list of rule IDs per Mac
    /// (`FailedRuleList`), each rule counted once per Mac. `reportingMacs` is how many Macs
    /// have a list in the column, an empty one included.
    static func failingRules(
        rows: [EAResultRow], listColumn: String, baseline: String
    ) -> (rules: [FailingRule], reportingMacs: Int) {
        var macsPerRule: [String: Set<String>] = [:]
        var reporting: Set<String> = []
        for row in rows {
            guard let eaName = row.eaName,
                  eaName.caseInsensitiveCompare(listColumn) == .orderedSame,
                  let id = MSCPComplianceService.primaryIdentifier(for: row)?.lowercased()
            else { continue }
            // A status in place of a list ("No Baseline Set") is a Mac the audit did not
            // evaluate: not a failing rule, and not a reporting Mac.
            guard let rules = FailedRuleList.rules(in: row.value?.stringValue) else { continue }
            reporting.insert(id)
            for rule in rules { macsPerRule[rule, default: []].insert(id) }
        }
        let rules = macsPerRule.map {
            FailingRule(ruleID: $0.key, fails: $0.value.count, baseline: baseline)
        }
        return (ranked(rules), reporting.count)
    }

    private static func ranked(_ rules: [FailingRule]) -> [FailingRule] {
        rules.sorted { $0.fails != $1.fails ? $0.fails > $1.fails : $0.ruleID < $1.ruleID }
    }

    /// Per-Mac failure counts from the failures-count extension attribute,
    /// keyed by every identifier a row carries, lowercased.
    static func failureCounts(rows: [EAResultRow], countColumn: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for row in rows {
            guard let eaName = row.eaName,
                  eaName.caseInsensitiveCompare(countColumn) == .orderedSame,
                  let count = row.value?.intValue, count >= 0 else { continue }
            for key in [row.computerId, row.serial, row.device, row.computerName] {
                if let key, !key.isEmpty { counts[key.lowercased()] = count }
            }
        }
        return counts
    }

    /// The extension attribute's count for the Mac, nil when the attribute has none.
    static func failedRules(for record: DeviceInventoryRecord, eaCounts: [String: Int]) -> Int? {
        let keys = [record.serial, record.jamfID ?? "", record.name]
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        return keys.lazy.compactMap({ eaCounts[$0] }).first
    }

    /// Most recent check-in first: fewest days since contact, then the newest
    /// timestamp within a day, then name.
    static func recentDevices(
        _ records: [DeviceInventoryRecord], limit: Int
    ) -> [DeviceInventoryRecord] {
        let dated: [(record: DeviceInventoryRecord, date: Date?)] = records.map {
            ($0, ISO8601Time.parse($0.lastContact))
        }
        let sorted = dated.sorted { a, b in
            switch (a.record.daysSinceContact, b.record.daysSinceContact) {
            case let (x?, y?) where x != y: return x < y
            case (.some, .none): return true
            case (.none, .some): return false
            default: break
            }
            switch (a.date, b.date) {
            case let (x?, y?) where x != y: return x > y
            case (.some, .none): return true
            case (.none, .some): return false
            default:
                return a.record.displayName.localizedStandardCompare(b.record.displayName)
                    == .orderedAscending
            }
        }
        return sorted.prefix(limit).map { $0.record }
    }

    // MARK: IO helpers

    private static func loadConfig(profile: String) -> ReportConfig? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        return ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"),
            defaultsEffect: "the Overview names no compliance baseline or security agents")
    }

    /// A file that cannot be read or was cut off gives no rows: a count would leave Macs out.
    private static func loadEARows(dataDir: URL) -> (rows: [EAResultRow]?, unread: Bool) {
        let raw: Data
        do {
            raw = try ReportEngine.loadLatestSnapshotData(kind: "ea-results", dataDir: dataDir)
        } catch {
            return (nil, ReportEngine.snapshotWasRefused(
                kind: "ea-results", error: error, dataDir: dataDir))
        }
        let decoded = EAResultRow.decodeSnapshot(raw)
        guard let rows = decoded.rows, !EAResultRow.isSalvageReason(decoded.reason) else {
            return (nil, true)
        }
        return (rows, false)
    }

    private static func noEAResults(unread: Bool) -> OverviewUnavailable {
        OverviewUnavailable(
            reason: unread
                ? L("The newest extension-attribute results file could not be read, so this is not shown.")
                : L("No extension-attribute results yet. They are collected with the inventory."),
            remedy: .sources)
    }
}
