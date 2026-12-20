import Foundation
import os

/// Each demo workspace's history: the Trends series, the Overview score cards and Fleet
/// Overview's summaries. A series a workspace's products cannot fill is absent, never zero,
/// and every mobile, Protect and School series ends on the summary its screens describe.
extension DemoData {

    /// The series Trends and the Overview chart for `workspace`, cached per demo workspace, over
    /// the whole fleet. A screen that follows the fleet scope reads `trends(for:scope:)`.
    static func trends(for workspace: String) -> [TrendSeries.Metric: [Double]] {
        trends(for: workspace, scope: .whole)
    }

    /// The same under `scope`: the mobile, School and Security Cloud series end on the figures
    /// the scope counts, the others are the whole fleet's (every demo Mac is managed).
    static func trends(
        for workspace: String, scope: FleetScope
    ) -> [TrendSeries.Metric: [Double]] {
        let table = scope.excludesUnmanaged ? keptTrendsByWorkspace : trendsByWorkspace
        return table[workspace] ?? table[org.profile] ?? trends
    }

    private static let trendsByWorkspace = trendTable(.whole)
    private static let keptTrendsByWorkspace = trendTable(FleetScope(excludesUnmanaged: true))

    private static func trendTable(
        _ scope: FleetScope
    ) -> [String: [TrendSeries.Metric: [Double]]] {
        Dictionary(cliProfiles.map { ($0.name, buildTrends(for: $0.name, scope: scope)) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// The mobile platforms `workspace`'s demo history holds, in Trends' heading order. Built for
    /// the workspace asked about on first read and kept, so a view body never rebuilds the
    /// summaries they come from, and the first read does not build every demo workspace's.
    static func platforms(for workspace: String) -> [TrendPlatform] {
        platforms(for: workspace, scope: .whole)
    }

    /// The same over the days `scope` counts.
    static func platforms(for workspace: String, scope: FleetScope) -> [TrendPlatform] {
        let name = cliProfiles.contains { $0.name == workspace } ? workspace : org.profile
        let key = "\(name)|\(scope.excludesUnmanaged)"
        if let kept = platformCache.withLock({ $0[key] }) { return kept }
        let built = TrendPlatforms.ordered(fleetSummaries(for: name, scope: scope))
        platformCache.withLock { $0[key] = built }
        return built
    }

    private static let platformCache = OSAllocatedUnfairLock(
        initialState: [String: [TrendPlatform]]())

    private static func buildTrends(
        for workspace: String, scope: FleetScope
    ) -> [TrendSeries.Metric: [Double]] {
        let environment = environmentProducts(for: workspace)
        let history = scope.excludesUnmanaged ? keptHistory : wholeHistory
        if environment.isSchool {
            return history.school.merging(history.schoolPlatform) { $1 }
        }
        var series = trends
        if environment.composition != .macsOnly {
            series.merge(history.mobile) { $1 }
            series.merge(history.mobilePlatform) { $1 }
        }
        if environment.has(.protect) { series.merge(protectTrends) { $1 } }
        if environment.has(.jamfPro) { series.merge(managementTrends) { $1 } }
        if environment.has(.securityCloud) { series.merge(history.securityCloud) { $1 } }
        return series
    }

    /// The series that end on a figure the fleet scope changes (mobile, School, Security Cloud),
    /// built once per scope.
    private struct ScopedHistory {
        let mobile: [TrendSeries.Metric: [Double]]
        let mobilePlatform: [TrendSeries.Metric: [Double]]
        let school: [TrendSeries.Metric: [Double]]
        let schoolPlatform: [TrendSeries.Metric: [Double]]
        let securityCloud: [TrendSeries.Metric: [Double]]
    }

    private static let wholeHistory = makeHistory(.whole)
    private static let keptHistory = makeHistory(FleetScope(excludesUnmanaged: true))

    private static func makeHistory(_ scope: FleetScope) -> ScopedHistory {
        let mobile = scoped(scope).mobileSummary
        let platform = platformTrends(of: mobile, specs: mobileSpecs)
        let school = scopedSchoolSummary(scope)
        let schoolPlatform = platformTrends(of: school?.mobile, specs: schoolMobileSpecs)
        return ScopedHistory(
            mobile: poolSummingPlatforms(
                endingOn(mobileDay(mobile), mobileSpecs, relative: true),
                of: mobile, platformSeries: platform, specs: mobileSpecs),
            mobilePlatform: platform, school: schoolTrends(school, platform: schoolPlatform),
            schoolPlatform: schoolPlatform,
            securityCloud: securityCloudSeries(scope))
    }

    // MARK: - Protect

    /// The Protect figures a summary records from the Protect screen's own demo rows: the
    /// fleet's computers matched by the Protect screen's calculator, and its open alerts.
    static func protectFigures(for workspace: String) -> ProtectSummaryFigures? {
        guard environmentProfiles(for: workspace).protect != nil else { return nil }
        let computers = protectSnapshot.computers
        let matched = ProtectProCorrelation.load(
            protect: computers, profile: workspace, demoMode: true)?.matchedShare
        let agent = protectSnapshot.agentHealth.map { health in
            ProtectSummaryFigures.Agent(
                signaturesBehind: .init(health.signaturesBehind.share),
                agentBehind: .init(health.agentBehind.share),
                disconnected: .init(health.disconnected.share))
        }
        return ProtectSummaryFigures(
            computers: .init(count: computers.count, matched: matched),
            alerts: ReportEngine.protectAlertFigures(protectSnapshot.alerts), agent: agent)
    }

    /// The summary fields Protect fills, on the newest day only.
    private static var protectSummary: DailySummary {
        DailySummary(date: "", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                     staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
            .withEnvironment(products: nil, protect: protectFigures(for: org.profile))
    }

    /// The rollout reached the fleet from a 6-Mac pilot; the last week is the Protect screen's.
    private static let protectTrends: [TrendSeries.Metric: [Double]] = endingOn(
        protectSummary, [
            .protectComputers: (start: 380, jitter: 3, isCount: true),
            .protectMatched: (start: 92, jitter: 1.5, isCount: false),
            .protectOpenAlerts: (start: 5, jitter: 1.2, isCount: true),
            .protectSignaturesBehind: (start: 5, jitter: 1.0, isCount: true),
            .protectAgentBehind: (start: 6, jitter: 1.0, isCount: true),
            .protectDisconnected: (start: 2, jitter: 0.8, isCount: true),
        ])

    /// Management Health's four shares: the managed Macs' MDM profile, user approval, automated
    /// enrollment and attestation, ending on the Health Audit card's own figures.
    private static let managementTrends: [TrendSeries.Metric: [Double]] = endingOn(
        DailySummary(date: "", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                     staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
            .withEnvironment(
                products: nil, protect: nil,
                management: ManagementSummaryFigures(
                    management: ManagementSummary(health: managementHealth))), [
            .mdmProfileNotExpired: (start: 93, jitter: 1.2, isCount: false),
            .userApprovedMdm: (start: 90, jitter: 1.2, isCount: false),
            .automatedEnrollment: (start: 62, jitter: 1.5, isCount: false),
            .attested: (start: 70, jitter: 1.5, isCount: false),
        ])

    // MARK: - Security Cloud

    /// The device count grew with the rollout; the share of rows with a device and the HIGH count
    /// settled. The last week is `securityRiskRows`, matched against the devices `scope` counts.
    private static func securityCloudSeries(
        _ scope: FleetScope
    ) -> [TrendSeries.Metric: [Double]] {
        endingOn(
            DailySummary(date: "", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                         staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
                .withEnvironment(
                    products: nil, protect: nil,
                    securityCloud: securityCloudFigures(for: org.profile, scope: scope)),
            [
                .securityCloudDevices: (start: 410, jitter: 3, isCount: true),
                .securityCloudMatched: (start: 90, jitter: 1.2, isCount: false),
                .securityCloudHighRisk: (start: 31, jitter: 2, isCount: true),
                .securityCloudMediumRisk: (start: 11, jitter: 1.5, isCount: true),
            ])
    }

    /// The Security Cloud figures of the three days before the newest: four fewer devices a day
    /// back, all of them SECURE, and one more HIGH on the odd ones (one fewer SECURE), so the
    /// risk counts still sum to the count. Older than that none was recorded.
    private static func olderSecurityCloud(
        _ newest: SecurityCloudSummaryFigures, back: Int
    ) -> SecurityCloudSummaryFigures? {
        guard back <= 3 else { return nil }
        var older = newest
        let high = back % 2
        older.count = newest.count - back * 4
        older.riskCounts?["high", default: 0] += high
        older.riskCounts?["secure", default: 0] -= back * 4 + high
        return older
    }

    // MARK: - Mobile

    private typealias SeriesSpec = (start: Double, jitter: Double, isCount: Bool)

    private static let mobileSpecs: [TrendSeries.Metric: SeriesSpec] = [
        .mobileManaged: (start: -4, jitter: 0.8, isCount: true),
        .mobileOSCurrent: (start: -22, jitter: 4, isCount: false),
        .mobilePasscode: (start: -10, jitter: 2, isCount: false),
        .mobileSupervised: (start: -6, jitter: 1.5, isCount: false),
        .mobileDataProtection: (start: -8, jitter: 2, isCount: false),
        .mobileStale: (start: 3, jitter: 0.8, isCount: true),
        .mobileJailbroken: (start: 0, jitter: 0, isCount: true),
    ]

    private static func mobileDay(_ mobile: MobileSummary?) -> DailySummary {
        DailySummary(date: "", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                     staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                     mobile: mobile)
    }

    /// `pool` with each count figure replaced by the sum of its platform lines, week by week.
    /// Each line rounds on its own, so a pool built alone drifted a device from the lines under
    /// it (all mobile stale -1 beside iOS -1 and iPadOS -1). A figure a platform lacks stays as
    /// built, since there is nothing to add up.
    private static func poolSummingPlatforms(
        _ pool: [TrendSeries.Metric: [Double]], of mobile: MobileSummary?,
        platformSeries: [TrendSeries.Metric: [Double]], specs: [TrendSeries.Metric: SeriesSpec]
    ) -> [TrendSeries.Metric: [Double]] {
        var pool = pool
        let words = Array((mobile?.platforms ?? [:]).keys)
        for (metric, spec) in specs where spec.isCount {
            guard let figure = TrendSeries.MobileFigure(metric: metric), !words.isEmpty else {
                continue
            }
            let lines = words.compactMap { platformSeries[.mobilePlatform($0, figure)] }
            guard lines.count == words.count, let weeks = lines.first?.count else { continue }
            pool[metric] = (0..<weeks).map { week in lines.reduce(0) { $0 + $1[week] } }
        }
        return pool
    }

    /// `specs` for each platform entry of `mobile`, as `.mobilePlatform` series. A figure the
    /// entry lacks (an Apple TV has no tvOS feed) gets no series.
    private static func platformTrends(
        of mobile: MobileSummary?, specs: [TrendSeries.Metric: SeriesSpec]
    ) -> [TrendSeries.Metric: [Double]] {
        let perPlatform: [TrendSeries.Metric: SeriesSpec] = (mobile?.platforms ?? [:]).keys
            .reduce(into: [:]) { out, word in
                for figure in TrendSeries.MobileFigure.allCases {
                    out[.mobilePlatform(word, figure)] = specs[figure.metric]
                }
            }
        return endingOn(mobileDay(mobile), perPlatform, relative: true)
    }

    // MARK: - Jamf School

    /// meridianedu's history: Macs, stale Macs and the mobile figures School rows carry,
    /// ending on the School summary the scope counts. No SOFA feed is cached, so no OS currency
    /// series.
    private static func schoolTrends(
        _ summary: DailySummary?, platform: [TrendSeries.Metric: [Double]]
    ) -> [TrendSeries.Metric: [Double]] {
        guard let summary else { return [:] }
        var series: [TrendSeries.Metric: [Double]] = [
            .managedDevices: rounded(trend(
                start: Double(summary.totalDevices - 41), end: Double(summary.totalDevices),
                jitter: 3, pinnedLast: Double(summary.totalDevices))),
        ]
        if let stale = summary.staleCount {
            series[.stale] = rounded(trend(
                start: Double(stale + 9), end: Double(stale), jitter: 2,
                pinnedLast: Double(stale))).map { max($0, 0) }
        }
        return series.merging(poolSummingPlatforms(
            endingOn(summary, schoolMobileSpecs, relative: true), of: summary.mobile,
            platformSeries: platform, specs: schoolMobileSpecs)) { $1 }
    }

    private static let schoolMobileSpecs: [TrendSeries.Metric: SeriesSpec] = [
        .mobileManaged: (start: -28, jitter: 2, isCount: true),
        .mobileSupervised: (start: -5, jitter: 1, isCount: false),
        .mobileStale: (start: 6, jitter: 1.5, isCount: true),
    ]

    /// The School summary under `scope`, as the School writer records it.
    static func scopedSchoolSummary(_ scope: FleetScope) -> DailySummary? {
        scope.excludesUnmanaged ? keptSchoolSummary : schoolSummary
    }

    private static let keptSchoolSummary = schoolSummary(scope: FleetScope(excludesUnmanaged: true))

    // MARK: - Helpers

    /// A series per metric that has a value in `summary`, ending exactly on it. `start` is the
    /// first week's value, or its distance from the last when `relative`. Shares stay within
    /// 0-100, counts are whole and never negative.
    private static func endingOn(
        _ summary: DailySummary,
        _ specs: [TrendSeries.Metric: SeriesSpec],
        relative: Bool = false
    ) -> [TrendSeries.Metric: [Double]] {
        specs.reduce(into: [:]) { series, entry in
            guard let last = TrendStore.environmentValue(entry.key, in: summary) else { return }
            let start = relative ? last + entry.value.start : entry.value.start
            let points = trend(start: start, end: last, jitter: entry.value.jitter,
                               pinnedLast: last)
            series[entry.key] = entry.value.isCount
                ? rounded(points).map { max($0, 0) }
                : Array(points.map { min(max($0, 0), 100) }.dropLast()) + [last]
        }
    }

    private static func rounded(_ values: [Double]) -> [Double] { values.map { $0.rounded() } }

    // MARK: - Fleet

    /// `workspace`'s daily summaries, oldest first, for Fleet. meridian-prod's are the
    /// Overview's fleet; each later Jamf Pro workspace is a smaller variation with one week
    /// less history. The newest day carries the device maps, mobile figures, products and
    /// Protect figures its environment has; meridianedu's are its School summaries.
    static func fleetSummaries(for workspace: String) -> [DailySummary] {
        fleetSummaries(for: workspace, scope: .whole)
    }

    /// The same under `scope`: every day that holds mobile figures counts the devices the scope
    /// keeps and carries the marker a live summary would, so the days compare with each other.
    static func fleetSummaries(for workspace: String, scope: FleetScope) -> [DailySummary] {
        let environment = environmentProducts(for: workspace)
        if environment.isSchool { return schoolFleetSummaries(scope) }
        let fleet = scoped(scope)
        let idx = cliProfiles.firstIndex { $0.name == workspace } ?? 0
        let offset = Double(idx * 4)
        let lastIndex = max(trendDates.count - 1 - idx, 0)
        let series = trends(for: workspace)
        func value(_ metric: TrendSeries.Metric, at i: Int) -> Double {
            series[metric]?[safe: i] ?? series[metric]?.last ?? 0
        }
        let mixed = environment.composition != .macsOnly
        let protect = protectFigures(for: workspace)
        let securityCloud = securityCloudFigures(for: workspace, scope: scope)
        return (0...lastIndex).map { i in
            let newest = i == lastIndex
            let back = lastIndex - i
            let olderMobile = mixed && !newest ? olderMobileSummary(back: back, of: fleet) : nil
            let maps = newest ? deviceMaps(forProfileAt: idx, mobile: mixed, scope: scope) : .init()
            let hasMobile = newest && mixed || olderMobile != nil
            let summary = DailySummary(
                date: trendDates[safe: i] ?? "2026-04-20",
                totalDevices: deviceCount(forProfileAt: idx),
                fileVaultPct: value(.fileVault, at: i) - offset,
                compliancePct: max(value(.compliance, at: i) - offset, 0),
                staleCount: Int(value(.stale, at: i).rounded()) + idx * 4,
                osCurrentPct: value(.osCurrent, at: i) - offset,
                crowdstrikePct: value(.edrAgent, at: i) - offset,
                patchPct: value(.patch, at: i) - offset,
                mobileDeviceCount: hasMobile ? fleet.mobileCount : nil,
                mobile: newest && mixed ? fleet.mobileSummary : olderMobile,
                osMajorCounts: maps.osMajor,
                modelFamilyCounts: maps.modelFamily,
                mobileFormFactorCounts: maps.formFactor,
                lastSeenBuckets: maps.lastSeen,
                osVersionCounts: maps.osVersion,
                fleetScope: fleet.marker(hasMobile: hasMobile))
            guard newest else {
                return summary.withEnvironment(
                    products: nil, protect: protect.flatMap { olderProtect($0, back: back) },
                    securityCloud: securityCloud.flatMap { olderSecurityCloud($0, back: back) })
            }
            // The main workspace's newest run could not judge the agents' last contact (a baseline
            // under a day old, `ProtectSummaryFigures.Measured`), so that figure is not measured.
            var figures = protect
            if idx == 0 { figures?.agent?.disconnected = nil }
            return summary.withEnvironment(
                products: environment.products.map(\.slotName).sorted(), protect: figures,
                securityCloud: securityCloud)
        }
    }

    /// The mobile figures of the nine measured days before the newest: OS currency was 21 of
    /// 25 devices until five days before it and has been under the built-in level since, so
    /// that row has a dated start. The other figures are the newest day's; the per-platform
    /// split is only the newest day's.
    private static func olderMobileSummary(back: Int, of fleet: ScopedFleet) -> MobileSummary? {
        guard back <= 9, var older = fleet.mobileSummary, let current = older.osCurrent else {
            return nil
        }
        older.osCurrent = .init(met: back <= 4 ? current.met + back % 2 : 21, of: current.of)
        older.platforms = nil
        return older
    }

    /// The Protect figures of the three days before the newest: one more open high alert on the
    /// odd ones. Older than that no Protect figure was recorded, so those rows read "since at
    /// least".
    private static func olderProtect(
        _ newest: ProtectSummaryFigures, back: Int
    ) -> ProtectSummaryFigures? {
        guard back <= 3 else { return nil }
        var older = newest
        if var alerts = older.alerts, back % 2 == 1 {
            alerts.open += 1
            alerts.counts?["high", default: 0] += 1
            older.alerts = alerts
        }
        return older
    }

    private static func schoolFleetSummaries(_ scope: FleetScope) -> [DailySummary] {
        scope.excludesUnmanaged ? keptSchoolFleetSummaries : wholeSchoolFleetSummaries
    }

    private static let wholeSchoolFleetSummaries = makeSchoolFleetSummaries(.whole)
    private static let keptSchoolFleetSummaries =
        makeSchoolFleetSummaries(FleetScope(excludesUnmanaged: true))

    /// meridianedu's weekly summaries: Macs and stale Macs from its trend, then the newest
    /// written by the School writer from `schoolSnapshot` under `scope`. Under a scope every
    /// day carries the newest day's marker, as the mobile days of the Jamf Pro fleet do.
    private static func makeSchoolFleetSummaries(_ scope: FleetScope) -> [DailySummary] {
        let history = scope.excludesUnmanaged ? keptHistory : wholeHistory
        let newest = scopedSchoolSummary(scope)
        let macs = history.school[.managedDevices] ?? []
        let stale = history.school[.stale] ?? []
        let older = trendDates.indices.dropLast().map { i in
            DailySummary(
                date: trendDates[i], totalDevices: Int((macs[safe: i] ?? 0).rounded()),
                fileVaultPct: nil, compliancePct: nil,
                staleCount: stale[safe: i].map { Int($0.rounded()) }, osCurrentPct: nil,
                crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
                mobile: olderSchoolMobile(back: trendDates.count - 1 - i, of: newest),
                fleetScope: newest?.fleetScope)
        }
        return older + [newest].compactMap { $0 }
    }

    /// The School summary of `back` weeks before the newest: its mobile figures with fewer stale
    /// iPads, so the stale-device share crossed the built-in level only two weeks ago.
    private static func olderSchoolMobile(back: Int, of newest: DailySummary?) -> MobileSummary? {
        guard back <= 8, var older = newest?.mobile, let current = older.stale else {
            return nil
        }
        older.stale = back <= 2 ? current - back : current - 4
        older.platforms = nil
        return older
    }

    /// The device maps of the profile at `index`: meridian-prod's are `summaryDeviceMaps`;
    /// each later one is those Mac maps scaled to its own Mac count, each map summing to it. The
    /// mobile part counts the devices `scope` keeps.
    static func deviceMaps(
        forProfileAt index: Int, mobile: Bool, scope: FleetScope
    ) -> SummaryDeviceMaps.Fields {
        let maps = scoped(scope).deviceMaps
        guard index > 0 else { return maps }
        let total = deviceCount(forProfileAt: index)
        let macOS = maps.osMajor?.filter { $0.key.hasPrefix("macOS ") }
        let mobileOS = mobile ? maps.osMajor?.filter { !$0.key.hasPrefix("macOS ") } : nil
        let macMajors = scaled(macOS, to: total)
        let mobileVersions = mobile ? maps.osVersion?.filter { !$0.key.hasPrefix("macOS ") } : nil
        // Each scaled major's versions are scaled to that major, so versions still sum to it.
        let macVersions = macMajors?.reduce(into: [String: Int]()) { out, major in
            let versions = maps.osVersion?.filter {
                SummaryDeviceMaps.majorKey(ofVersionKey: $0.key) == major.key
            }
            out.merge(scaled(versions, to: major.value) ?? [:], uniquingKeysWith: +)
        }
        return SummaryDeviceMaps.Fields(
            osMajor: macMajors.map {
                $0.merging(mobileOS ?? [:], uniquingKeysWith: +)
            },
            modelFamily: scaled(maps.modelFamily, to: total),
            formFactor: mobile ? maps.formFactor : nil,
            lastSeen: maps.lastSeen.map { seen in
                LastSeenBuckets(
                    computers: seen.computers.map { scaled($0, to: total) },
                    mobile: mobile ? seen.mobile : nil)
            },
            osVersion: macVersions.map { $0.merging(mobileVersions ?? [:], uniquingKeysWith: +) })
    }

    /// Largest-remainder scaling of `counts` to sum to `total`; ties go to the larger bucket.
    private static func scaled(_ counts: [String: Int]?, to total: Int) -> [String: Int]? {
        guard let counts, !counts.isEmpty else { return nil }
        let sum = counts.values.reduce(0, +)
        guard sum > 0 else { return counts }
        let exact = counts.map { ($0.key, Double($0.value) * Double(total) / Double(sum)) }
        var result = Dictionary(uniqueKeysWithValues: exact.map { ($0.0, Int($0.1)) })
        let left = total - result.values.reduce(0, +)
        let order = exact.sorted {
            let (a, b) = ($0.1 - $0.1.rounded(.down), $1.1 - $1.1.rounded(.down))
            return a != b ? a > b : ($0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0)
        }
        for (key, _) in order.prefix(left) { result[key, default: 0] += 1 }
        return result.filter { $0.value > 0 }
    }

    private static func scaled(
        _ counts: LastSeenBuckets.Counts, to total: Int
    ) -> LastSeenBuckets.Counts {
        let keys = ["under", "week", "older", "never"]
        let values = [counts.underOneDay, counts.underSevenDays, counts.sevenDaysOrMore,
                      counts.never].map { $0 ?? 0 }
        let out = scaled(Dictionary(uniqueKeysWithValues: zip(keys, values)), to: total) ?? [:]
        return LastSeenBuckets.Counts(
            underOneDay: out["under"], underSevenDays: out["week"],
            sevenDaysOrMore: out["older"], never: out["never"])
    }
}

extension DemoData {
    /// The demo fleet's "Since last collect": 524 Macs yesterday and today (1 enrolled,
    /// 1 removed). Each count is how many of the 8 listed Macs `demoChangeMacs` picks, so
    /// the Computers list a count opens has that many rows.
    static let fleetChanges = FleetChangeSummary(computers: ComputerChanges(
        currentStamp: demoStamp(daysBefore: 0), baselineStamp: demoStamp(daysBefore: 1),
        currentCount: totalDevices,
        priorCount: totalDevices - demoChangeMacs(.joined).count + demoLeftMacs.count,
        staleDays: 30, staleBasis: [StaleBasis.checkIn.rawValue],
        joined: demoChangeMacs(.joined).count, left: demoLeftMacs.count,
        osChanged: demoChangeMacs(.osChanged).count,
        becameStale: demoChangeMacs(.becameStale).count,
        noLongerStale: demoChangeMacs(.noLongerStale).count,
        fileVaultOff: demoChangeMacs(.fileVaultOff).count,
        fileVaultStoppedReporting: demoChangeMacs(.fileVaultStoppedReporting).count,
        unidentified: 0, ambiguous: 0),
        patch: PatchChanges(
            currentStamp: demoStamp(daysBefore: 0), baselineStamp: demoStamp(daysBefore: 7),
            startedFailing: demoPatchFailures(.patchStarted),
            stoppedFailing: demoPatchFailures(.patchNoLongerListed),
            leftOut: 0, notInComputers: 0, computersStamp: demoStamp(daysBefore: 0)))

    /// The Macs each demo count stands for, by a fixed rule over `deviceInventory` in fleet
    /// order. FileVault stopped reporting picks none.
    static func demoChangeMacs(_ kind: ChangeKind) -> [DeviceInventoryRecord] {
        let macs = deviceInventory
        let newest = macs.map(\.osVersion)
            .max { JamfCLIInstaller.compareVersions($0, $1) == .orderedAscending }
        let stale = macs.filter { ($0.daysSinceContact ?? 0) > 14 }
        let fileVaultOff = macs.filter {
            SecurityControlPolicy.default.reading($0.fileVault, for: .fileVault) == false
        }
        let osChanged = macs.filter { $0.osVersion == newest }
        let picked = Set((stale + fileVaultOff + osChanged).map(\.serial))
        let checkingIn = macs.filter { !picked.contains($0.serial) }
            .min { ($0.daysSinceContact ?? 0) < ($1.daysSinceContact ?? 0) }
        let pickedAgain = picked.union([checkingIn?.serial].compactMap { $0 })
        let failing = macs.filter { $0.patchFailureCount > 0 }
        switch kind {
        case .becameStale: return stale
        case .fileVaultOff: return fileVaultOff
        case .osChanged: return osChanged
        case .noLongerStale: return checkingIn.map { [$0] } ?? []
        case .fileVaultStoppedReporting, .left: return []
        case .joined: return macs.first { !pickedAgain.contains($0.serial) }.map { [$0] } ?? []
        case .patchStarted: return failing
        case .patchNoLongerListed:
            return macs.first { $0.patchFailureCount == 0 }.map { [$0] } ?? []
        }
    }

    /// The demo's removed Mac: an invented name no listed Mac has.
    static let demoLeftMacs = [
        ComputerDates(jamfID: "1187", serial: "C02DEMORMV01", name: "MERIDIAN-OLD-MBP"),
    ]

    private static func demoPatchFailures(_ kind: ChangeKind) -> Int {
        let macs = demoChangeMacs(kind)
        return kind == .patchStarted ? macs.map(\.patchFailureCount).reduce(0, +) : macs.count
    }

    /// What the screens show for a demo count; reads no disk.
    static func changeFilterResult(for kind: ChangeKind) -> ChangeFilterResult {
        if kind == .left { return ChangeFilterResult(outcome: .left(demoLeftMacs)) }
        let keys = demoChangeMacs(kind).map { MacKey(jamfID: $0.jamfID, serial: $0.serial) }
        return ChangeFilterResult(
            outcome: .macs(keys), failures: kind.isPatch ? demoPatchFailures(kind) : nil)
    }

    /// A snapshot stamp on `referenceDate` or before, so no demo date passes it.
    private static func demoStamp(daysBefore days: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'060000"
        return formatter.string(from: referenceDate.addingTimeInterval(-Double(days) * 86_400))
    }

    /// `workspace`'s card: the Mac counts below with its own mobile days; a School workspace's
    /// summaries carry mobile figures only.
    static func overviewChanges(for workspace: String, format: PercentFormat) -> OverviewChanges? {
        overviewChanges(for: workspace, format: format, scope: .whole)
    }

    /// The same over the days `scope` counts.
    static func overviewChanges(
        for workspace: String, format: PercentFormat, scope: FleetScope
    ) -> OverviewChanges? {
        let summaries = fleetSummaries(for: workspace, scope: scope)
        if environmentProducts(for: workspace).isSchool {
            return OverviewChanges.build(summaries: summaries, format: format)
        }
        var changes = overviewChanges
        changes.mobile = MobileChanges.build(summaries: summaries, format: format)
        return changes
    }

    static let overviewChanges: OverviewChanges = {
        OverviewChanges(
            day: SummaryJSONParser.dateFormatter.string(from: referenceDate),
            computers: fleetChanges.computers, benchmarks: nil, patch: fleetChanges.patch,
            agents: [])
    }()
}
