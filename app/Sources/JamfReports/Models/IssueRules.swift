import Foundation

/// The figures the Overview's issues block watches, each with a built-in level that an admin's
/// `below` or `above` alert rule on the matching alert figure replaces. The raw value is part of
/// a row's stable key, so it is never translated.
enum IssueFigure: String, CaseIterable, Sendable {
    case fileVault, patch, staleMacs, staleDevices, onCurrentOS, jailbroken
    case protectHighAlerts, protectDisconnected, protectSignaturesBehind

    enum Group: Sendable {
        case macs, mobile, protect

        var displayName: String {
            switch self {
            case .macs: L("Macs")
            case .mobile: L("Mobile")
            case .protect: L("Jamf Protect")
            }
        }
    }

    var group: Group {
        switch self {
        case .fileVault, .patch, .staleMacs: .macs
        case .staleDevices, .onCurrentOS, .jailbroken: .mobile
        case .protectHighAlerts, .protectDisconnected, .protectSignaturesBehind: .protect
        }
    }

    /// The alert figure whose rules replace the built-in level.
    var metric: AlertMetric {
        switch self {
        case .fileVault: .fileVaultPct
        case .patch: .patchPct
        case .staleMacs: .staleCount
        case .staleDevices: .mobileStaleCount
        case .onCurrentOS: .mobileOSCurrentPct
        case .jailbroken: .mobileJailbrokenCount
        case .protectHighAlerts: .protectHighAlertCount
        case .protectDisconnected: .protectDisconnectedCount
        case .protectSignaturesBehind: .protectSignaturesBehindCount
        }
    }

    /// The built-in comparison; `below` or `above`.
    var comparison: AlertRule.Comparison {
        switch self {
        case .fileVault, .patch, .onCurrentOS: .below
        default: .above
        }
    }

    var builtInLevel: Double {
        switch self {
        case .fileVault: 90
        case .patch, .onCurrentOS: 80
        case .staleMacs, .staleDevices: 5
        default: 0
        }
    }

    /// The built-in level of a stale figure is a share of devices; an admin's rule is a count.
    var isStaleShare: Bool { self == .staleMacs || self == .staleDevices }

    /// Whether the workspace has a product that can report this figure.
    func isPresent(in products: EnvironmentProducts) -> Bool {
        switch group {
        case .protect: products.has(.protect)
        case .macs where !isStaleShare: products.has(.jamfPro)
        default: products.has(.jamfPro) || products.has(.jamfSchool)
        }
    }

    /// The screen a row links to; nil when the workspace has none for it (stale Macs on School).
    func link(in products: EnvironmentProducts) -> Tab? {
        switch self {
        case .fileVault: .securityPosture
        case .patch: .patch
        case .staleMacs: products.isSchool ? nil : .outreach
        case .staleDevices, .onCurrentOS, .jailbroken:
            .devices
        case .protectHighAlerts, .protectDisconnected, .protectSignaturesBehind: .protectDashboard
        }
    }

    /// The device list behind a crossed row; nil for alerts, which are not devices, and for stale
    /// Macs on Jamf School. A count carries the figure shown; a share does not, because a
    /// percentage cannot be compared with a list count. On current OS opens the devices behind.
    /// A mobile figure lists mobile devices on Jamf School too: School's summary counts its Macs
    /// apart, so a list of every School device would hold more than the row's count.
    /// A figure whose population the setting never narrows (patch compliance and the Protect
    /// counts, `scopeReach` none) opens its list with unmanaged devices in, as its row counts them.
    func query(shown count: Int?, in products: EnvironmentProducts) -> DeviceQuery? {
        let mobile = DevicePlatform.mobile
        func list(
            _ platforms: Set<DevicePlatform>, _ predicate: DevicePredicate,
            _ figure: ShownFigure.Figure? = nil
        ) -> DeviceQuery {
            DeviceQuery(
                platforms: platforms, predicates: [predicate],
                shown: figure.flatMap { kind in
                    count.map { ShownFigure(count: $0, figure: kind) }
                },
                listsWholeFleet: metric.scopeReach == .none)
        }
        switch self {
        case .fileVault: return list([.macOS], .reading(.fileVault, .off))
        case .patch: return list([.macOS], .reading(.patchFailures, .some))
        case .staleMacs:
            return products.isSchool ? nil : list([.macOS], .reason(.stale), .staleMacs)
        case .staleDevices: return list(mobile, .reason(.stale), .other)
        case .onCurrentOS: return list(mobile, .reason(.osBehind))
        case .jailbroken: return list(mobile, .reason(.jailbroken), .other)
        case .protectDisconnected: return list([.macOS], .reason(.agentDisconnected), .other)
        case .protectSignaturesBehind:
            return list([.macOS], .reason(.signaturesBehind), .other)
        case .protectHighAlerts: return nil
        }
    }

    var displayName: String {
        switch self {
        case .fileVault: L("FileVault")
        case .patch: L("Patch compliance")
        case .staleMacs: L("Stale Macs")
        case .staleDevices: L("Stale mobile devices")
        case .onCurrentOS: L("On current OS")
        case .jailbroken: L("Jailbroken devices")
        case .protectHighAlerts: L("High-severity open alerts")
        case .protectDisconnected: L("Agents disconnected")
        case .protectSignaturesBehind: L("Macs with signatures behind")
        }
    }
}

/// One level a figure is judged against: the built-in one, or one of the admin's rules.
struct IssueRule: Sendable, Equatable {
    /// A built-in share rule is crossed only with at least this many devices stale.
    static let minimumStaleDevices = 2

    let figure: IssueFigure
    let comparison: AlertRule.Comparison
    let level: Double
    /// True for the built-in stale rule, which compares a share of devices.
    let isShare: Bool

    /// Figure, comparison and level; never translated text.
    var key: String {
        "\(figure.rawValue)|\(comparison.rawValue)|\(MetricAlertEvaluator.trim(level))"
    }

    struct Reading: Sendable, Equatable {
        let value: Double
        /// Stale devices and the devices they are counted over, for a share row.
        let count: Int?
        let total: Int?
        let crossed: Bool
    }

    /// The figure on one day; nil when that day did not measure it.
    func reading(in summary: DailySummary) -> Reading? {
        guard isShare else {
            return figure.metric.value(in: summary).map {
                Reading(value: $0, count: nil, total: nil,
                        crossed: comparison.isCrossed($0, level: level))
            }
        }
        let stale: (count: Int?, total: Int?, share: Double?) = figure == .staleMacs
            ? (summary.staleCount, summary.totalDevices, summary.staleShare)
            : (summary.mobile?.stale, summary.mobile?.staleAges?.total, summary.mobile?.staleShare)
        guard let share = stale.share, let count = stale.count else { return nil }
        return Reading(
            value: share, count: count, total: stale.total,
            crossed: comparison.isCrossed(share, level: level) && count >= Self.minimumStaleDevices)
    }
}

/// How far back a crossed rule's run is known.
enum IssueAgeKind: Sendable, Equatable {
    /// The measured day before the run was not crossed.
    case dated
    /// The measured day before the run was judged on a different basis.
    case measuredDifferentlyBefore
    /// The run reaches the oldest measured day.
    case sinceAtLeast
}

enum IssueState: Sendable, Equatable {
    case crossed
    case notCrossed
    /// Measured on an earlier day, absent on the judged day.
    case notMeasured(lastMeasured: String)
}

/// A rule's standing on the judged day. Not called `Issue`, which Swift Testing exports.
struct IssueRow: Sendable, Equatable, Identifiable {
    var id: String { key }
    let key: String
    let figure: IssueFigure
    let comparison: AlertRule.Comparison
    let level: Double
    /// Nil when the figure was not measured on the judged day.
    let value: Double?
    /// Stale devices and the devices they are counted over, for a share row.
    let count: Int?
    let total: Int?
    let state: IssueState
    /// The oldest day of the crossed run; nil unless crossed.
    let runStart: String?
    /// Measured days in the run, the judged day included; 0 unless crossed.
    let measuredDays: Int
    let ageKind: IssueAgeKind?
    let link: Tab?
    /// The device list the row opens, ahead of `link`; nil for a row that is not devices.
    var query: DeviceQuery? = nil
}

/// What the issues block and the collecting line read, built once off the main actor.
struct OverviewHealth: Sendable {
    /// Crossed rows: newest run start first, "since at least" after dated ones, ties in figure order.
    let crossed: [IssueRow]
    let notMeasured: [IssueRow]
    /// Figures whose product is present but that no loaded day measured.
    let notCollected: [IssueFigure]
    /// False when no rule applies; the block then never reads as all clear.
    let hasApplicableRule: Bool
    /// The newest summary's day.
    let judgedDay: String?
    let summaryWrittenAt: Date?
    let cacheSource: CacheSource
    let rulesUnreadable: Bool
    let summaries: [DailySummary]

    /// `rules` are the workspace's `AlertsConfig.resolvedRules`; `alerts.enabled` is not consulted.
    static func build(
        summaries: [DailySummary], rules: [AlertRule], products: EnvironmentProducts,
        rulesUnreadable: Bool = false, summaryWrittenAt: Date? = nil, now: Date = Date()
    ) -> OverviewHealth {
        let ordered = summaries.sorted { $0.date < $1.date }
        let evaluation = IssueRules.evaluate(
            summaries: ordered, rules: IssueRules.resolve(rules, products: products),
            products: products)
        // The same derivation as `TrendStore.cacheSource`.
        let cacheSource: CacheSource = ordered.contains(where: { $0.source == "jamf-cli" })
            ? CacheSource.from(snapshotDate: summaryWrittenAt, withinHours: 36, now: now)
            : .neverFetchedLive
        return OverviewHealth(
            crossed: IssueRules.sorted(evaluation.rows.filter { $0.state == .crossed }),
            notMeasured: evaluation.rows.filter {
                if case .notMeasured = $0.state { return true } else { return false }
            },
            notCollected: evaluation.notCollected,
            hasApplicableRule: !evaluation.rows.isEmpty,
            judgedDay: ordered.last?.date, summaryWrittenAt: summaryWrittenAt,
            cacheSource: cacheSource, rulesUnreadable: rulesUnreadable, summaries: ordered)
    }
}

/// Pure resolution and judging of the watched figures. No I/O, no logging.
enum IssueRules {
    /// The levels to judge: per figure present in `products`, the admin's `below` and `above`
    /// rules on its alert figure if there are any (each a row), else the built-in level.
    static func resolve(_ rules: [AlertRule], products: EnvironmentProducts) -> [IssueRule] {
        IssueFigure.allCases.filter { $0.isPresent(in: products) }.flatMap { figure -> [IssueRule] in
            var seen: Set<String> = []
            let admin: [IssueRule] = rules.compactMap { rule in
                guard rule.resolvedMetric == figure.metric,
                      let comparison = rule.resolvedComparison, comparison != .dropsMoreThan,
                      let level = rule.threshold else { return nil }
                let resolved = IssueRule(
                    figure: figure, comparison: comparison, level: level, isShare: false)
                return seen.insert(resolved.key).inserted ? resolved : nil
            }
            if !admin.isEmpty { return admin }
            return [IssueRule(
                figure: figure, comparison: figure.comparison, level: figure.builtInLevel,
                isShare: figure.isStaleShare)]
        }
    }

    /// Every applicable rule's standing on the newest of `summaries` (oldest first).
    static func evaluate(
        summaries: [DailySummary], rules: [IssueRule], products: EnvironmentProducts
    ) -> (rows: [IssueRow], notCollected: [IssueFigure]) {
        guard !summaries.isEmpty else { return ([], []) }
        var rows: [IssueRow] = []
        var measuredFigures: Set<IssueFigure> = []
        for rule in rules {
            let measured = summaries.compactMap { summary in
                rule.reading(in: summary).map { (summary: summary, reading: $0) }
            }
            guard let newest = measured.last else { continue }
            measuredFigures.insert(rule.figure)
            rows.append(row(rule, measured: measured, judged: summaries[summaries.count - 1],
                            newest: newest, products: products))
        }
        // A workspace that never collected a mobile device is not missing its mobile figures.
        let hasMobile = summaries.contains { $0.mobile != nil }
        let notCollected = IssueFigure.allCases.filter {
            $0.isPresent(in: products) && !measuredFigures.contains($0)
                && ($0.group != .mobile || hasMobile)
        }
        return (rows, notCollected)
    }

    private static func row(
        _ rule: IssueRule, measured: [(summary: DailySummary, reading: IssueRule.Reading)],
        judged: DailySummary, newest: (summary: DailySummary, reading: IssueRule.Reading),
        products: EnvironmentProducts
    ) -> IssueRow {
        func make(
            _ state: IssueState, reading: IssueRule.Reading? = newest.reading,
            start: String? = nil, days: Int = 0, kind: IssueAgeKind? = nil
        ) -> IssueRow {
            IssueRow(
                key: rule.key, figure: rule.figure, comparison: rule.comparison, level: rule.level,
                value: reading?.value, count: reading?.count, total: reading?.total, state: state,
                runStart: start, measuredDays: days, ageKind: kind,
                link: rule.figure.link(in: products),
                query: rule.figure.query(
                    shown: reading?.count ?? reading.map { Int($0.value.rounded()) },
                    in: products))
        }
        guard newest.summary.date == judged.date else {
            return make(.notMeasured(lastMeasured: newest.summary.date), reading: nil)
        }
        guard newest.reading.crossed else { return make(.notCrossed) }
        // Newest first over the measured days only; unmeasured days are not in the walk.
        var start = measured.count - 1
        var kind = IssueAgeKind.sinceAtLeast
        var older = start - 1
        while older >= 0 {
            if !measured[older].reading.crossed { kind = .dated; break }
            if !MetricAlertEvaluator.sameBasis(
                rule.figure.metric, measured[older + 1].summary, measured[older].summary) {
                kind = .measuredDifferentlyBefore
                break
            }
            start = older
            older -= 1
        }
        return make(.crossed, start: measured[start].summary.date,
                    days: measured.count - start, kind: kind)
    }

    /// Dated runs newest first, then "since at least" rows; ties stay in figure order.
    static func sorted(_ rows: [IssueRow]) -> [IssueRow] {
        func position(_ figure: IssueFigure) -> Int {
            IssueFigure.allCases.firstIndex(of: figure) ?? Int.max
        }
        return rows.enumerated().sorted { first, second in
            let (one, two) = (first.element, second.element)
            let (oneAtLeast, twoAtLeast) = (one.ageKind == .sinceAtLeast, two.ageKind == .sinceAtLeast)
            if oneAtLeast != twoAtLeast { return twoAtLeast }
            if one.runStart != two.runStart { return (one.runStart ?? "") > (two.runStart ?? "") }
            if one.figure != two.figure { return position(one.figure) < position(two.figure) }
            return first.offset < second.offset
        }.map(\.element)
    }
}
