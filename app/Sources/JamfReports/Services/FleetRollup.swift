import Foundation

/// Consolidated fleet KPIs across a report group's profiles, with
/// period-over-period deltas (v2.2.0 Phase 4).
///
/// Pure and unit-tested: the emitter loads each profile's current and
/// prior-period `DailySummary` and feeds them here. Percentage KPIs are
/// **device-weighted** across profiles (a 1000-device tenant at 90% outweighs a
/// 10-device tenant at 50%); counts are summed.
struct FleetRollup: Sendable, Equatable {

    enum Unit: Sendable, Equatable { case count, percent }

    struct Metric: Sendable, Equatable {
        let key: String
        let label: String
        let unit: Unit
        /// Current aggregated value; nil when no profile reports the KPI.
        let value: Double?
        /// Prior-period aggregated value; nil when unavailable.
        let previous: Double?

        /// current − previous, when both are present.
        var delta: Double? {
            guard let value, let previous else { return nil }
            return value - previous
        }
    }

    let groupName: String
    let profileCount: Int
    let totalDevices: Int
    let metrics: [Metric]
    /// Set when some of the group's workspaces leave unmanaged devices out and others do not,
    /// or some could not say: the figures then mix bases. Nil when every workspace counts alike.
    var mixedScope: String? = nil
    /// Why a figure shows no Previous or change, one note per reason: a scope change, a changed
    /// stale rule, a patch or score recorded under two definitions. Empty when every Previous is
    /// kept. English, as the CSV and workbook that carry it.
    var withheld: [String] = []

    /// The rows a scope withhold took the Previous of: the Mac figures, the security shares and
    /// score, or both, by which of the two reaches the cause behind the note touched.
    static func scopeRows(of reaches: Set<ScopeReach>) -> String {
        switch (reaches.contains(.macs), reaches.contains(.security)) {
        case (true, true): "the figures that count devices"
        case (true, false): "Macs, Stale Macs and OS Current %"
        default: "the security shares and the security score"
        }
    }

    static func scopeChangedNote(rows: String) -> String {
        "Unmanaged devices were left out on one of the two days compared and counted on the "
            + "other in at least one workspace, so \(rows) show no previous value or change."
    }

    static func scopeUnknownNote(rows: String) -> String {
        "The devices counted on one of the two days compared could not be established in at "
            + "least one workspace (that day could not tell which devices were unmanaged), so "
            + "\(rows) show no previous value or change."
    }
    static let staleRuleNote =
        "The stale rule changed between the two days compared in at least one workspace, so "
        + "Stale Macs shows no previous value or change."
    static let patchBasisNote =
        "Patch compliance was recorded under different definitions across the workspaces or "
        + "days compared (device-weighted from 2.9), so it shows no previous value or change."
    /// The group's patch figure itself is absent, as the score's is (`groupPatch`).
    static let patchGroupNote =
        "Patch compliance is not shown for the group: its workspaces recorded it on different "
        + "definitions (device-weighted from 2.9)."
    /// Why the Fleet Trend's patch line has no point on a day: the figure's two definitions.
    static let patchGroupCause = "its workspaces measured it differently (per device since 2.9, "
        + "a mean across patch titles before)"
    static let scoreBasisNote =
        "The security score was recorded under different definitions across the workspaces or "
        + "days compared (its factors or their weights changed), so it shows no previous value "
        + "or change."
    /// The group's score itself is absent: the workspaces that scored it recorded different
    /// bases, and a mean of them is a level no workspace was scored on (`groupScore`). Each note
    /// and the Fleet Trend footnote end on one cause, the same factors counted two ways being
    /// said apart from a changed factor or weight (`scoreGroupDiffersByMarkOnly`).
    static let scoreGroupCause = "its workspaces are scored on different factors or weights"
    static let scoreGroupMarkCause = "its workspaces count \"Checked in\" two ways"
    static let scoreGroupNote =
        "The security score is not shown for the group: " + FleetRollup.scoreGroupCause + "."
    static let scoreGroupMarkNote =
        "The security score is not shown for the group: " + FleetRollup.scoreGroupMarkCause
        + " (Macs with no usable date, a date in the future or no Jamf binary are counted at "
        + "one end and left out at the other)."
    /// The same factors at the same weights, counted two ways
    /// (`SecurityScoreFactor.differOnlyByMark`).
    static let scoreMarkNote =
        "The security score counted \"Checked in\" two ways across the workspaces or days "
        + "compared (Macs with no usable date, a date in the future or no Jamf binary were "
        + "counted at one end and left out at the other), so it shows no previous value or "
        + "change."

    /// Aggregate `current` summaries (and `previous` for deltas). The caller
    /// passes one latest summary per profile in the group, and the matching
    /// prior-period summary per profile (yesterday for daily, ~7 days back for
    /// weekly, etc. — the rollup is agnostic to which period "previous" means).
    static func compute(
        groupName: String,
        current: [DailySummary],
        previous: [DailySummary],
        staleComparable: Bool = true,
        scope: ScopeComparison = ScopeComparison()
    ) -> FleetRollup {
        // A profile whose two days counted other devices has no prior for a figure that counts
        // them (`scopeComparable(pairs)`), as a changed stale rule has none.
        let macsPrevious = scope.macs ? previous : []
        let securityPrevious = scope.security ? previous : []
        // A figure's population is `TrendSeries.Metric.scopeReach`, the one table: it decides both
        // the weight of each day and which days' Previous the scope can withhold.
        func previousOf(_ metric: TrendSeries.Metric) -> [DailySummary] {
            switch metric.scopeReach {
            case .macs: macsPrevious
            case .security: securityPrevious
            case .none: previous
            case .mobile, .macsAndMobile:
                preconditionFailure("FleetRollup has no Previous for a \(metric.scopeReach) figure")
            }
        }
        let metrics: [Metric] = [
            sumMetric("devices", "Macs", current, previousOf(.managedDevices)) {
                Double($0.totalDevices)
            },
            // Unknown stale counts are skipped, not coerced to 0 — a nil→measured
            // flip between periods must not fabricate a delta from a phantom 0.
            // A profile whose two days were counted under different stale rules has no prior.
            sumMetric("stale", "Stale Macs", current,
                      staleComparable ? previousOf(.stale) : []) {
                $0.staleCount.map(Double.init)
            },
            weightedMetric("fileVault", "FileVault %", current, previousOf(.fileVault),
                           \.fileVaultPct, metric: .fileVault),
            weightedMetric("sip", "SIP %", current, previousOf(.sip), \.sipPct, metric: .sip),
            weightedMetric("firewall", "Firewall %", current, previousOf(.firewall),
                           \.firewallPct, metric: .firewall),
            weightedMetric("gatekeeper", "Gatekeeper %", current, previousOf(.gatekeeper),
                           \.gatekeeperPct, metric: .gatekeeper),
            // Absent where the workspaces that have a figure recorded different definitions (the
            // per-title mean and the device-weighted one): the mean of them is no patch figure
            // (`groupPatch`). Patch counts the whole fleet either way, so it weighs every Mac.
            Metric(
                key: "patch", label: "Patch %", unit: .percent,
                value: groupPatch(current),
                previous: deviceWeighted(
                    samePatchBasis(patchContributors(current + previous))
                        ? previousOf(.patch) : [],
                    \.patchPct, reach: TrendSeries.Metric.patch.scopeReach)),
            weightedMetric("osCurrent", "OS Current %", current, previousOf(.osCurrent),
                           \.osCurrentPct, metric: .osCurrent),
            // A changed `score_factors` list moves the score without the fleet changing.
            // Absent where the workspaces that scored it recorded different bases: the mean of
            // them is no score (`groupScore`).
            Metric(
                key: "securityScore", label: "Security Score", unit: .percent,
                value: groupScore(current),
                previous: deviceWeighted(
                    sameScoreBasis(scoreContributors(current + previous))
                        ? previousOf(.securityScore) : [],
                    \.securityScore, reach: TrendSeries.Metric.securityScore.scopeReach)),
        ]
        return FleetRollup(
            groupName: groupName,
            profileCount: current.count,
            totalDevices: current.reduce(0) { $0 + $1.totalDevices },
            metrics: metrics,
            mixedScope: mixedScopeNote(current),
            withheld: withheldNotes(
                current: current, previous: previous, staleComparable: staleComparable,
                scope: scope)
        )
    }

    /// The reason each withheld Previous has, mirroring the period report's definition notes.
    /// The scope note comes first and wins over a stale-rule note, as the stale count is
    /// withheld by a scope change too.
    private static func withheldNotes(
        current: [DailySummary], previous: [DailySummary], staleComparable: Bool,
        scope: ScopeComparison
    ) -> [String] {
        var notes: [String] = []
        // Each cause names the rows it took: an unknown scope on the Mac count and a confirmed
        // change on the shares are two notes with two row lists, not one list for both.
        if !scope.changed.isEmpty {
            notes.append(scopeChangedNote(rows: scopeRows(of: scope.changed)))
        }
        if !scope.unknown.isEmpty {
            notes.append(scopeUnknownNote(rows: scopeRows(of: scope.unknown)))
        }
        if scope.macs, !staleComparable { notes.append(staleRuleNote) }
        notes += basisNotes(current: current, previous: previous)
        return notes
    }

    /// A patch figure or score recorded under two definitions has no Previous.
    private static func basisNotes(
        current: [DailySummary], previous: [DailySummary]
    ) -> [String] {
        var notes: [String] = []
        if !samePatchBasis(patchContributors(current)) {
            notes.append(patchGroupNote)
        } else if previous.contains(where: { $0.patchPct != nil }),
                  !samePatchBasis(patchContributors(current + previous)) {
            notes.append(patchBasisNote)
        }
        if !sameScoreBasis(scoreContributors(current)) {
            notes.append(
                scoreGroupDiffersByMarkOnly(current) ? scoreGroupMarkNote : scoreGroupNote)
        } else if previous.contains(where: { $0.securityScore != nil }),
                  !sameScoreBasis(scoreContributors(current + previous)) {
            notes.append(scoreGroupDiffersByMarkOnly(current + previous)
                ? scoreMarkNote : scoreBasisNote)
        }
        return notes
    }

    /// "mixed basis: N of M workspaces leave unmanaged devices out", when some do and some do
    /// not; nil when all of them count alike (a confirmed marker on every day, or on none). A
    /// marker that does not confirm exclusion is an unknown scope, never counted as leaving
    /// devices out: it is said apart, as ", K could not say".
    static func mixedScopeNote(_ current: [DailySummary]) -> String? {
        let total = current.count
        let leaving = current.filter { $0.fleetScope?.confirmsExclusion == true }.count
        let unknown = current.filter { $0.fleetScope?.confirmsExclusion == false }.count
        if leaving > 0, leaving < total {
            let apart = unknown > 0 ? ", \(unknown) could not say" : ""
            return "mixed basis: \(leaving) of \(total) workspaces leave unmanaged devices out"
                + apart
        }
        guard leaving == 0, unknown > 0, unknown < total else { return nil }
        return "scope unknown: \(unknown) of \(total) workspaces could not say whether "
            + "unmanaged devices were left out"
    }

    /// Whether the Mac figures and the `security` shares compared across each profile's newest
    /// day and its prior, and which reaches each cause took: `unknown` where a day could not be
    /// counted at all (`DailySummary.uncountedScope`), `changed` where a day had its devices
    /// counted differently from the other, so the notes can say which cause took which rows.
    struct ScopeComparison: Sendable, Equatable {
        var changed: Set<ScopeReach> = []
        var unknown: Set<ScopeReach> = []

        /// A reach compares when neither cause took it, so the flags and the notes cannot differ.
        var macs: Bool { !changed.contains(.macs) && !unknown.contains(.macs) }
        var security: Bool { !changed.contains(.security) && !unknown.contains(.security) }
    }

    static func scopeComparable(
        _ pairs: [(current: DailySummary, prior: DailySummary?)]
    ) -> ScopeComparison {
        var result = ScopeComparison()
        for pair in pairs {
            for reach in [ScopeReach.macs, .security]
            where !DailySummary.scopeComparable(reach, pair.current, pair.prior) {
                let uncounted = DailySummary.scopeUncounted(reach, pair.current, pair.prior)
                if uncounted { result.unknown.insert(reach) } else { result.changed.insert(reach) }
            }
        }
        return result
    }

    // MARK: - Aggregators

    /// Sum a count KPI over the profiles that report it. `value` returns nil for
    /// a profile that lacks the metric; those contributors are skipped. nil when
    /// no profile reports it — matching `weightedMetric`'s all-nil behavior (CSV
    /// renders "—"), so an unmeasured period never sums to a phantom 0.
    private static func sumMetric(
        _ key: String, _ label: String,
        _ current: [DailySummary], _ previous: [DailySummary],
        _ value: (DailySummary) -> Double?
    ) -> Metric {
        Metric(
            key: key, label: label, unit: .count,
            value: sum(current, value), previous: sum(previous, value)
        )
    }

    private static func sum(
        _ summaries: [DailySummary], _ value: (DailySummary) -> Double?
    ) -> Double? {
        let contributors = summaries.compactMap(value)
        return contributors.isEmpty ? nil : contributors.reduce(0, +)
    }

    private static func weightedMetric(
        _ key: String, _ label: String,
        _ current: [DailySummary], _ previous: [DailySummary],
        _ keyPath: KeyPath<DailySummary, Double?>, metric: TrendSeries.Metric
    ) -> Metric {
        Metric(
            key: key, label: label, unit: .percent,
            value: deviceWeighted(current, keyPath, reach: metric.scopeReach),
            previous: deviceWeighted(previous, keyPath, reach: metric.scopeReach)
        )
    }

    /// Whether each profile's newest day and its prior counted stale under one rule.
    static func staleComparable(_ pairs: [(current: DailySummary, prior: DailySummary?)]) -> Bool {
        pairs.allSatisfy { DailySummary.staleComparable($0.current, $0.prior) }
    }

    /// Whether every summary with a patch figure recorded it on one basis
    /// (`patchPctBasis`): the per-title mean before it, device-weighted after.
    static func samePatchBasis(_ summaries: [DailySummary]) -> Bool {
        Set(summaries.filter { $0.patchPct != nil }.map(\.patchPctBasis)).count <= 1
    }

    /// The summaries that put a point on the group's patch figure: one, and a Mac count it
    /// weighs by. A workspace with no Macs adds nothing to the mean and so no definition to it.
    private static func patchContributors(_ summaries: [DailySummary]) -> [DailySummary] {
        summaries.filter {
            $0.patchPct != nil && $0.rollupWeight(TrendSeries.Metric.patch.scopeReach) > 0
        }
    }

    /// The group's patch figure from one day's summaries, one per workspace: none where the
    /// workspaces that have one recorded different definitions, as a weighted mean of them is a
    /// level no workspace was measured on. The roll-up's current figure and each day of the Fleet
    /// Trend line are this one rule, as for `groupScore`.
    static func groupPatch(_ summaries: [DailySummary]) -> Double? {
        let reporting = patchContributors(summaries)
        return samePatchBasis(reporting)
            ? deviceWeighted(
                reporting, \.patchPct, reach: TrendSeries.Metric.patch.scopeReach)
            : nil
    }

    /// Whether every summary with a security score recorded it on one `securityScoreBasis`.
    static func sameScoreBasis(_ summaries: [DailySummary]) -> Bool {
        Set(summaries.filter { $0.securityScore != nil }.map(\.securityScoreBasis)).count <= 1
    }

    /// The summaries that put a point on the group's Security Score: a score, and a Mac count it
    /// weighs by. A workspace that counts no devices in the score adds nothing to the mean and so
    /// no definition to it.
    private static func scoreContributors(_ summaries: [DailySummary]) -> [DailySummary] {
        summaries.filter {
            $0.securityScore != nil
                && $0.rollupWeight(TrendSeries.Metric.securityScore.scopeReach) > 0
        }
    }

    /// Whether the contributors' bases differ only in how "Checked in" counts
    /// (`SecurityScoreFactor.differOnlyByMark`): the upgrade rolling out, not a changed factor.
    static func scoreGroupDiffersByMarkOnly(_ summaries: [DailySummary]) -> Bool {
        SecurityScoreFactor.differOnlyByMark(
            scoreContributors(summaries).map(\.securityScoreBasis))
    }

    /// The group's Security Score from one day's summaries, one per workspace: none where the
    /// workspaces that scored it recorded different bases (factors, weights or a Checked in
    /// mark), as a weighted mean of them is a level no workspace was scored on. The roll-up's
    /// current figure and each day of the Fleet Trend line are this one rule.
    static func groupScore(_ summaries: [DailySummary]) -> Double? {
        let scored = scoreContributors(summaries)
        return sameScoreBasis(scored)
            ? deviceWeighted(
                scored, \.securityScore, reach: TrendSeries.Metric.securityScore.scopeReach)
            : nil
    }

    /// Device-weighted average of a percent KPI: Σ(pct × devices) / Σ(devices)
    /// over profiles that report it. nil when no profile reports the KPI (or all
    /// reporting profiles have zero devices). Internal (not private) — reused by
    /// `FleetWorkbookModel` for per-date and per-baseline weighting.
    ///
    /// Each day weighs by the Macs its figure was measured over (`DailySummary.rollupWeight`):
    /// the kept Macs for a scoped figure (`.macs`), every Mac for a whole-fleet one (`.none`),
    /// and for a `.security` share the Macs its aggregate held.
    static func deviceWeighted(
        _ summaries: [DailySummary], _ keyPath: KeyPath<DailySummary, Double?>,
        reach: ScopeReach
    ) -> Double? {
        var weightedSum = 0.0
        var weight = 0
        for summary in summaries {
            guard let pct = summary[keyPath: keyPath] else { continue }
            let devices = summary.rollupWeight(reach)
            weightedSum += pct * Double(devices)
            weight += devices
        }
        return weight > 0 ? weightedSum / Double(weight) : nil
    }
}
