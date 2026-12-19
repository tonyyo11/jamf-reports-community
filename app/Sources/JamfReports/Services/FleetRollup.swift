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

    /// Aggregate `current` summaries (and `previous` for deltas). The caller
    /// passes one latest summary per profile in the group, and the matching
    /// prior-period summary per profile (yesterday for daily, ~7 days back for
    /// weekly, etc. — the rollup is agnostic to which period "previous" means).
    static func compute(
        groupName: String,
        current: [DailySummary],
        previous: [DailySummary],
        staleComparable: Bool = true,
        macsComparable: Bool = true,
        securityComparable: Bool = true
    ) -> FleetRollup {
        // A profile whose two days counted other devices has no prior for a figure that counts
        // them (`scopeComparable(pairs)`), as a changed stale rule has none.
        let macsPrevious = macsComparable ? previous : []
        let securityPrevious = securityComparable ? previous : []
        let metrics: [Metric] = [
            sumMetric("devices", "Macs", current, macsPrevious) { Double($0.totalDevices) },
            // Unknown stale counts are skipped, not coerced to 0 — a nil→measured
            // flip between periods must not fabricate a delta from a phantom 0.
            // A profile whose two days were counted under different stale rules has no prior.
            sumMetric("stale", "Stale Macs", current, staleComparable ? previous : []) {
                $0.staleCount.map(Double.init)
            },
            weightedMetric("fileVault", "FileVault %", current, securityPrevious, \.fileVaultPct,
                           reach: .security),
            weightedMetric("sip", "SIP %", current, securityPrevious, \.sipPct, reach: .security),
            weightedMetric("firewall", "Firewall %", current, securityPrevious, \.firewallPct,
                           reach: .security),
            weightedMetric("gatekeeper", "Gatekeeper %", current, securityPrevious,
                           \.gatekeeperPct, reach: .security),
            // Across the per-title mean and the device-weighted figure there is no prior. Patch
            // counts the whole fleet either way, so it weighs every Mac on both days.
            weightedMetric("patch", "Patch %", current,
                           samePatchBasis(current + previous) ? previous : [], \.patchPct,
                           reach: ScopeReach.none),
            weightedMetric("osCurrent", "OS Current %", current, macsPrevious, \.osCurrentPct),
            // A changed `score_factors` list moves the score without the fleet changing.
            weightedMetric("securityScore", "Security Score", current,
                           sameScoreBasis(current + previous) ? securityPrevious : [],
                           \.securityScore, reach: .security),
        ]
        return FleetRollup(
            groupName: groupName,
            profileCount: current.count,
            totalDevices: current.reduce(0) { $0 + $1.totalDevices },
            metrics: metrics,
            mixedScope: mixedScopeNote(current)
        )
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

    /// Whether each profile's newest day and its prior counted the Macs alike, and the
    /// `security` shares alike.
    static func scopeComparable(
        _ pairs: [(current: DailySummary, prior: DailySummary?)]
    ) -> (macs: Bool, security: Bool) {
        (pairs.allSatisfy { DailySummary.scopeComparable(.macs, $0.current, $0.prior) },
         pairs.allSatisfy { DailySummary.scopeComparable(.security, $0.current, $0.prior) })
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
        _ keyPath: KeyPath<DailySummary, Double?>, reach: ScopeReach = .macs
    ) -> Metric {
        Metric(
            key: key, label: label, unit: .percent,
            value: deviceWeighted(current, keyPath, reach: reach),
            previous: deviceWeighted(previous, keyPath, reach: reach)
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

    /// Whether every summary with a security score recorded it on one `securityScoreBasis`.
    static func sameScoreBasis(_ summaries: [DailySummary]) -> Bool {
        Set(summaries.filter { $0.securityScore != nil }.map(\.securityScoreBasis)).count <= 1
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
        reach: ScopeReach = .macs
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
