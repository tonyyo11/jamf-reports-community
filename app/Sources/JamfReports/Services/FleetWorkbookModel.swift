import Foundation

/// Pure aggregator behind the consolidated fleet **workbook** (v2.4.0). Mirrors
/// `FleetRollup` (pure) → `FleetWorkbookEmitter` (IO), but produces the richer
/// model the multi-sheet xlsx needs: the universal aggregate, per-profile rows,
/// baseline-grouped mSCP bands, and a date-aligned trend.
///
/// Aggregation honesty: universal KPIs (device count, FileVault/SIP/Firewall/
/// Gatekeeper/Patch/OS-Current %, Security Score) are device-weighted across
/// profiles via `FleetRollup`. Compliance % and mSCP bands are baseline-dependent
/// — they are NOT blended into the universal aggregate; bands are summed only
/// within a shared baseline (`bandGroups`), never across different frameworks.
struct FleetWorkbookModel: Sendable, Equatable {

    let groupName: String
    let generatedAt: String
    /// Universal aggregate from `FleetRollup` (compliance excluded by design).
    let universal: [FleetRollup.Metric]
    let perProfile: [ProfileRow]
    /// mSCP bands grouped by baseline name; summed only within a shared baseline.
    let bandGroups: [BandGroup]
    /// Universal KPIs aggregated by date across the group's profiles.
    let trend: [TrendPoint]
    /// The rollup's "mixed basis" note, when some workspaces leave unmanaged devices out; its
    /// "scope unknown" note when some could not say.
    var mixedScope: String? = nil
    /// `FleetRollup.withheld`: why a figure shows no Previous.
    var withheld: [String] = []
    /// The days a Fleet Trend line was defined differently than on the day before it: a
    /// workspace's own day for the scope and the security score, the group's own drawn day for
    /// patch compliance (`TrendStore.definitionChangeDates`); the line breaks there.
    var definitionBreaks: [DefinitionBreak] = []
    /// The days the group Security Score has no figure because the workspaces that scored them
    /// used different definitions; nil when every day with a score has one.
    var scoreGap: ScoreGap? = nil
    /// The days the group Patch % has no figure because the workspaces that recorded it used
    /// different definitions; nil when every day with a patch figure has one.
    var patchGap: PatchGap? = nil

    /// The days the group Patch % is left out, oldest first, and whether that is every day with a
    /// patch figure, so the line is gone.
    struct PatchGap: Sendable, Equatable {
        let days: [String]
        let drawsNothing: Bool
    }

    /// The days a group figure is left out, oldest first, and whether that is every day with a
    /// score (a fleet whose workspaces are scored differently for good), so the line is gone.
    struct ScoreGap: Sendable, Equatable {
        let days: [String]
        let drawsNothing: Bool
        /// Whether on every one of those days the workspaces differ only in how "Checked in"
        /// counts, so the note names that and not a changed factor.
        let markOnly: Bool
    }

    struct ProfileRow: Sendable, Equatable {
        let profile: String
        /// Nil for a Protect-only workspace, which has no Macs to count.
        let devices: Int?
        let fileVaultPct, sipPct, firewallPct, gatekeeperPct: Double?
        let patchPct, osCurrentPct, securityScore: Double?
        let staleCount: Int?
        /// Baseline names this profile reports (sorted `mscpBands` keys).
        let baselineNames: [String]
        /// This profile's own (baseline-dependent) compliance %.
        let compliancePct: Double?
        /// This profile's own per-baseline band split.
        let bands: [String: MSCPBandCounts]
    }

    struct BandGroup: Sendable, Equatable, Identifiable {
        let baseline: String
        /// Member profiles whose latest summary reports this baseline.
        let profiles: [String]
        /// Band counts summed across members (same baseline only).
        let bands: MSCPBandCounts
        /// Device-weighted compliance % across members.
        let compliancePct: Double?
        /// Band-over-time across members; empty unless ≥2 distinct dates exist.
        let series: [BandPoint]
        var id: String { baseline }
    }

    struct BandPoint: Sendable, Equatable {
        let date: String
        let bands: MSCPBandCounts
    }

    /// A day `date` on which `metric`'s group line was defined differently than on the day before
    /// it, and what changed (`TrendStore.definitionChangeReason`, English; nil where it has none
    /// to give, as for a score day that recorded no basis).
    struct DefinitionBreak: Sendable, Equatable {
        let metric: TrendSeries.Metric
        let date: String
        let reason: String?
    }

    struct TrendPoint: Sendable, Equatable {
        let date: String
        let devices: Int
        let fileVaultPct, sipPct, firewallPct, gatekeeperPct: Double?
        let patchPct, osCurrentPct, securityScore: Double?
    }

    /// Build the model from each profile's summary list (oldest→newest, as
    /// `SummaryJSONParser.parseDirectory` returns). nil when no member profile
    /// has any data — matching `FleetReportEmitter`'s no-workbook behavior.
    static func build(
        groupName: String,
        summariesByProfile: [(profile: String, summaries: [DailySummary])],
        lookbackDays: Int,
        timestamp: String,
        protectOnly: Set<String> = []
    ) -> FleetWorkbookModel? {
        let members = summariesByProfile.filter { !$0.summaries.isEmpty }
        guard !members.isEmpty else { return nil }
        // A Protect-only workspace keeps its row and adds nothing to a Jamf Pro figure: its days
        // hold none, and any older one is from before it dropped Jamf Pro.
        let pro = members.filter { !protectOnly.contains($0.profile) }

        let latest: [(profile: String, summary: DailySummary)] = members.compactMap {
            guard let last = $0.summaries.last else { return nil }
            return (profile: $0.profile, summary: last)
        }
        let current = pro.compactMap(\.summaries.last)
        let previous = pro.compactMap {
            FleetReportEmitter.priorSummary($0.summaries, lookbackDays: lookbackDays)
        }
        let pairs = pro.compactMap { member in
            member.summaries.last.map {
                ($0, FleetReportEmitter.priorSummary(member.summaries, lookbackDays: lookbackDays))
            }
        }
        let scope = FleetRollup.scopeComparable(pairs)
        let rollup = FleetRollup.compute(
            groupName: groupName, current: current, previous: previous,
            staleComparable: FleetRollup.staleComparable(pairs),
            scope: scope)
        let universal = rollup.metrics

        return FleetWorkbookModel(
            groupName: groupName,
            generatedAt: timestamp,
            universal: pro.isEmpty ? [] : universal,
            perProfile: latest.map {
                protectOnly.contains($0.profile)
                    ? protectOnlyRow($0.profile)
                    : profileRow(profile: $0.profile, latest: $0.summary)
            },
            bandGroups: bandGroups(pro),
            trend: trend(pro),
            mixedScope: rollup.mixedScope,
            withheld: rollup.withheld,
            definitionBreaks: definitionBreaks(pro),
            scoreGap: scoreGap(pro),
            patchGap: patchGap(pro)
        )
    }

    // MARK: - Per-profile rows

    private static func protectOnlyRow(_ profile: String) -> ProfileRow {
        ProfileRow(
            profile: profile, devices: nil, fileVaultPct: nil, sipPct: nil, firewallPct: nil,
            gatekeeperPct: nil, patchPct: nil, osCurrentPct: nil, securityScore: nil,
            staleCount: nil, baselineNames: [], compliancePct: nil, bands: [:])
    }

    private static func profileRow(profile: String, latest: DailySummary) -> ProfileRow {
        let bands = latest.mscpBands ?? [:]
        return ProfileRow(
            profile: profile,
            devices: latest.totalDevices,
            fileVaultPct: latest.fileVaultPct,
            sipPct: latest.sipPct,
            firewallPct: latest.firewallPct,
            gatekeeperPct: latest.gatekeeperPct,
            patchPct: latest.patchPct,
            osCurrentPct: latest.osCurrentPct,
            securityScore: latest.securityScore,
            staleCount: latest.staleCount,
            baselineNames: bands.keys.sorted(),
            compliancePct: latest.compliancePct,
            bands: bands
        )
    }

    // MARK: - Baseline-grouped bands

    private static func bandGroups(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) -> [BandGroup] {
        var membersByBaseline: [String: [(profile: String, latest: DailySummary)]] = [:]
        for entry in members {
            guard let latest = entry.summaries.last, let bands = latest.mscpBands else { continue }
            for baseline in bands.keys {
                membersByBaseline[baseline, default: []].append((entry.profile, latest))
            }
        }
        return membersByBaseline.keys.sorted().map { baseline in
            let group = membersByBaseline[baseline] ?? []
            let summed = group.reduce(MSCPBandCounts.zero) {
                $0.adding($1.latest.mscpBands?[baseline] ?? .zero)
            }
            return BandGroup(
                baseline: baseline,
                profiles: group.map(\.profile).sorted(),
                bands: summed,
                // The benchmark's own figure counts every Mac, scope or not.
                compliancePct: FleetRollup.deviceWeighted(
                    group.map(\.latest), \.compliancePct,
                    reach: TrendSeries.Metric.compliance.scopeReach),
                series: bandSeries(baseline: baseline, members: members)
            )
        }
    }

    /// Summed band distribution per date across members reporting this baseline.
    /// Empty unless ≥2 distinct dates exist (a single point isn't a trend).
    private static func bandSeries(
        baseline: String, members: [(profile: String, summaries: [DailySummary])]
    ) -> [BandPoint] {
        var byDate: [String: MSCPBandCounts] = [:]
        for entry in members {
            for summary in entry.summaries {
                guard let band = summary.mscpBands?[baseline] else { continue }
                byDate[summary.date] = (byDate[summary.date] ?? .zero).adding(band)
            }
        }
        guard byDate.count >= 2 else { return [] }
        return byDate.keys.sorted().map { BandPoint(date: $0, bands: byDate[$0] ?? .zero) }
    }

    // MARK: - Trend

    /// Each day the group line of a figure was defined differently than on the day before it,
    /// by the one calculator the Trends screen, the Charts sheet and the slides use. Every break
    /// falls on a day the line has a point. Patch has no scope and breaks only where its
    /// definition changes; the security score breaks on a workspace's own scope change, as the
    /// Mac figures do, and where its definition changes. A definition change is read on the
    /// group's own drawn days (`groupBreaks`), not on a workspace's switch, which can land on a
    /// day the line mixes definitions and has no point. A workspace that stops counting
    /// devices in a figure (every Mac left out), or counts them again, while another workspace
    /// still plots changes the group point with no basis to compare, so the first day the line
    /// gains or loses it breaks too (`countChanges`).
    private static func definitionBreaks(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) -> [DefinitionBreak] {
        let metrics: [TrendSeries.Metric] = [
            .fileVault, .sip, .firewall, .gatekeeper, .patch, .osCurrent, .securityScore]
        return metrics.flatMap { metric -> [DefinitionBreak] in
            // The days each workspace has a point on the group line, and how many do per day.
            let plotted = members.map { Set($0.summaries.filter { plots($0, metric) }.map(\.date)) }
            var membersPlotting: [String: Int] = [:]
            for dates in plotted { for date in dates { membersPlotting[date, default: 0] += 1 } }
            let ofMembers = members.indices.flatMap { index -> [DefinitionBreak] in
                // The days another workspace puts a point on the line, oldest first.
                let others = membersPlotting.keys.filter {
                    membersPlotting[$0, default: 0] - (plotted[index].contains($0) ? 1 : 0) > 0
                }.sorted()
                return memberBreaks(members[index].summaries, metric, otherDays: others)
            }
            // A break belongs on a day the group line has a point, which the trend itself says
            // (`FleetRollup.groupPatch` and `groupScore` are nil on a day whose workspaces mix
            // definitions).
            let drawn: Set<String>
            switch metric {
            case .patch:
                drawn = Set(daysByDate(members)
                    .filter { FleetRollup.groupPatch($0.value) != nil }.keys)
            case .securityScore:
                drawn = Set(daysByDate(members)
                    .filter { FleetRollup.groupScore($0.value) != nil }.keys)
            default:
                drawn = Set(membersPlotting.filter { $0.value > 0 }.keys)
            }
            return onDrawnDays(ofMembers, drawn: drawn, metric: metric)
                + groupBreaks(members, metric)
        }
    }

    /// The breaks that fall on a day the line has a point. The score line has none on a day its
    /// workspaces mix definitions, so a workspace's own scope change on such a day breaks the
    /// line where it draws again: dropped, the line would rejoin across it. Another figure's
    /// workspace that plots on its flip day always has a point there. A break on the line's
    /// first drawn day, carried or not, has no day before it to differ from and is dropped.
    private static func onDrawnDays(
        _ found: [DefinitionBreak], drawn: Set<String>, metric: TrendSeries.Metric
    ) -> [DefinitionBreak] {
        let ahead = drawn.sorted()
        return found.compactMap { entry in
            let date = drawn.contains(entry.date) ? entry.date
                : metric == .securityScore ? ahead.first(where: { $0 > entry.date }) : nil
            guard let date, date != ahead.first else { return nil }
            return DefinitionBreak(metric: metric, date: date, reason: entry.reason)
        }
    }

    /// Whether a day puts a point on the group line for `metric`: the workspace counted devices
    /// for it (`rollupWeight`) and recorded the figure (`FleetRollup.deviceWeighted` skips a nil
    /// one).
    private static func plots(_ summary: DailySummary, _ metric: TrendSeries.Metric) -> Bool {
        summary.rollupWeight(metric.scopeReach) > 0
            && TrendStore.trendValue(metric, in: summary) != nil
    }

    private static func memberBreaks(
        _ summaries: [DailySummary], _ metric: TrendSeries.Metric, otherDays: [String]
    ) -> [DefinitionBreak] {
        // A day the group line has no point for (a weight of 0) is no "day before" and cannot
        // carry a basis break. Patch's and the score's definition days are the group's, not a
        // workspace's: a workspace's switch can land on a day the line mixes definitions and has
        // no point. The score's scope is still each workspace's own, as the Mac figures' is.
        let days = summaries.filter { $0.rollupWeight(metric.scopeReach) > 0 }
        var found: [DefinitionBreak]
        switch metric {
        case .patch: found = []
        case .securityScore: found = ownBasisBreaks(days, metric, comparing: .scopeOnly)
        default: found = ownBasisBreaks(days, metric)
        }
        for change in countChanges(summaries, metric, otherDays: otherDays)
        where !found.contains(where: { $0.date == change.date }) {
            found.append(DefinitionBreak(
                metric: metric, date: change.date,
                reason: change.counts ? Self.countsAgainReason : Self.stopsCountingReason))
        }
        return found
    }

    /// The days `days` (oldest first, one line's days) changed definition, with what changed.
    private static func ownBasisBreaks(
        _ days: [DailySummary], _ metric: TrendSeries.Metric,
        comparing part: TrendStore.BasisPart = .all
    ) -> [DefinitionBreak] {
        TrendStore.definitionChangeDates(of: metric, in: days, comparing: part).compactMap {
            changed in
            guard let day = days.first(where: { $0.parsedDate == changed })?.date else {
                return nil
            }
            // The reason names the latest change, so it reads the days up to this one.
            let upToDay = days.filter { $0.date <= day }
            return DefinitionBreak(
                metric: metric, date: day,
                reason: Localization.english {
                    TrendStore.definitionChangeReason(of: metric, in: upToDay, comparing: part)
                })
        }
    }

    /// The group patch or score line changes definition where two days it draws, one after the
    /// other, were recorded on different bases: a day whose workspaces mix them has no point, so
    /// the break belongs to the next day that has one and not to a workspace's own switch, which
    /// can land on a day that still draws the old definition (another workspace alone has a
    /// point there). One contributing summary stands for each drawn day, so only the definition
    /// it was recorded under is compared: its scope is its workspace's, whichever one stands
    /// for the day (`memberBreaks` breaks on a workspace's own scope change). Other figures have
    /// no group basis of their own.
    private static func groupBreaks(
        _ members: [(profile: String, summaries: [DailySummary])], _ metric: TrendSeries.Metric
    ) -> [DefinitionBreak] {
        let drawn: [DailySummary]
        switch metric {
        case .patch:
            drawn = daysByDate(members).sorted { $0.key < $1.key }.compactMap { _, onDate in
                FleetRollup.groupPatch(onDate) == nil
                    ? nil : onDate.first { plots($0, .patch) }
            }
        case .securityScore:
            drawn = daysByDate(members).sorted { $0.key < $1.key }.compactMap { _, onDate in
                FleetRollup.groupScore(onDate) == nil
                    ? nil : onDate.first { plots($0, .securityScore) }
            }
        default:
            return []
        }
        return ownBasisBreaks(drawn, metric, comparing: .metricOnly)
    }

    private static let stopsCountingReason =
        "A workspace counts no devices in this figure from this day, so it covers the other "
        + "workspaces only."
    private static let countsAgainReason =
        "A workspace counts devices in this figure again from this day, so it covers that "
        + "workspace again."

    /// The days a scoped workspace went from having a point on the group line for `metric` to
    /// none, or back, while another workspace still had one: the line joins the two
    /// compositions with nothing to say they cover different sets. A workspace with no figure for
    /// `metric` never had a point to lose. The break falls where the line changes: a workspace
    /// that stops is gone from the first day another workspace plots after its last point, which
    /// can be a day it recorded nothing; one that returns is back on its first day with a point.
    private static func countChanges(
        _ summaries: [DailySummary], _ metric: TrendSeries.Metric, otherDays: [String]
    ) -> [(date: String, counts: Bool)] {
        let days = summaries.sorted { $0.date < $1.date }
        return zip(days, days.dropFirst()).compactMap { before, day in
            let counted = plots(day, metric)
            guard counted != plots(before, metric),
                  before.fleetScope != nil || day.fleetScope != nil
            else { return nil }
            if counted {
                return otherDays.contains { $0 >= before.date && $0 < day.date }
                    ? (day.date, true) : nil
            }
            return otherDays.first { $0 > before.date && $0 <= day.date }.map { ($0, false) }
        }
    }

    /// Every member's summaries by day.
    private static func daysByDate(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) -> [String: [DailySummary]] {
        var byDate: [String: [DailySummary]] = [:]
        for entry in members {
            for summary in entry.summaries { byDate[summary.date, default: []].append(summary) }
        }
        return byDate
    }

    /// The days `FleetRollup.groupScore` leaves out, from the days that have a score at all.
    private static func scoreGap(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) -> ScoreGap? {
        let scoredDays = daysByDate(members).filter {
            $0.value.contains { plots($0, .securityScore) }
        }
        let left = scoredDays.filter { FleetRollup.groupScore($0.value) == nil }.keys.sorted()
        guard !left.isEmpty else { return nil }
        return ScoreGap(
            days: left, drawsNothing: left.count == scoredDays.count,
            markOnly: left.allSatisfy {
                FleetRollup.scoreGroupDiffersByMarkOnly(scoredDays[$0] ?? [])
            })
    }

    /// The days `FleetRollup.groupPatch` leaves out, from the days that have a patch figure at
    /// all: a day no workspace recorded it on is an absence, not a mix of definitions.
    private static func patchGap(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) -> PatchGap? {
        let patchDays = daysByDate(members).filter { $0.value.contains { plots($0, .patch) } }
        let left = patchDays.filter { FleetRollup.groupPatch($0.value) == nil }.keys.sorted()
        guard !left.isEmpty else { return nil }
        return PatchGap(days: left, drawsNothing: left.count == patchDays.count)
    }

    private static func trend(
        _ members: [(profile: String, summaries: [DailySummary])]
    ) -> [TrendPoint] {
        let byDate = daysByDate(members)
        return byDate.keys.sorted().map { date in
            let onDate = byDate[date] ?? []
            return TrendPoint(
                date: date,
                devices: onDate.reduce(0) { $0 + $1.totalDevices },
                fileVaultPct: FleetRollup.deviceWeighted(
                    onDate, \.fileVaultPct, reach: TrendSeries.Metric.fileVault.scopeReach),
                sipPct: FleetRollup.deviceWeighted(
                    onDate, \.sipPct, reach: TrendSeries.Metric.sip.scopeReach),
                firewallPct: FleetRollup.deviceWeighted(
                    onDate, \.firewallPct, reach: TrendSeries.Metric.firewall.scopeReach),
                gatekeeperPct: FleetRollup.deviceWeighted(
                    onDate, \.gatekeeperPct, reach: TrendSeries.Metric.gatekeeper.scopeReach),
                patchPct: FleetRollup.groupPatch(onDate),
                osCurrentPct: FleetRollup.deviceWeighted(
                    onDate, \.osCurrentPct, reach: TrendSeries.Metric.osCurrent.scopeReach),
                securityScore: FleetRollup.groupScore(onDate)
            )
        }
    }
}


extension MSCPBandCounts {
    static let zero = MSCPBandCounts(pass: 0, low: 0, medLow: 0, medium: 0, high: 0, noData: 0)

    func adding(_ other: MSCPBandCounts) -> MSCPBandCounts {
        MSCPBandCounts(
            pass: pass + other.pass, low: low + other.low, medLow: medLow + other.medLow,
            medium: medium + other.medium, high: high + other.high, noData: noData + other.noData
        )
    }
}
