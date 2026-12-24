import Foundation

/// Per-boundary EA values, supplied by `PeriodEAReader`.
struct PeriodEASnapshot: Sendable, Equatable {
    let date: Date
    /// EA name -> (device identifier -> value)
    let valuesByEA: [String: [String: String]]
}

/// Pure aggregation of a reporting window into rows a workbook can render.
struct PeriodReportModel: Sendable {

    /// Distributions are capped here. Past this many distinct values an EA is
    /// not a status worth tabulating, and the sheet stops being readable.
    static let maxDistinctValues = 25

    /// One metric across the window. Values are `Double?` uniformly so counts
    /// and percentages share a row shape; `unit` decides rendering.
    struct Row: Sendable, Equatable {
        let metricID: String
        let label: String
        let unit: PeriodMetric.Unit
        let startValue: Double?
        let endValue: Double?
        let change: Double?
        let startDate: Date
        let endDate: Date
        var startDistribution: [String: Int] = [:]
        var endDistribution: [String: Int] = [:]
        /// Distinct values the cap dropped from each end: a value absent from an end that
        /// dropped none is a known 0 there.
        var startOmitted: Int = 0
        var endOmitted: Int = 0
        /// The larger of the two, so truncation is stated rather than silently changing what
        /// the sheet appears to say.
        var omittedValueCount: Int { max(startOmitted, endOmitted) }
        /// True when both ends have a value but were recorded under different
        /// definitions of it; `change` is then nil, since the gap is the definition.
        var definitionChanged: Bool = false
        /// True when the two ends counted other devices (unmanaged devices left out at one end);
        /// `definitionChanged` is set with it.
        var scopeChanged: Bool = false
        /// True when `scopeChanged` and an end's scope could not be established (an end that
        /// recorded no count): that end is not "counted", so the note says so.
        var scopeUncounted: Bool = false
        /// True when the security score's two ends differ only by the checked-in count's mark
        /// (`SecurityScoreFactor.differOnlyByMark`): the note then says so, not that inputs
        /// changed.
        var scoreMarkOnly: Bool = false
    }

    /// The About-sheet note for a row whose `definitionChanged` is set.
    static let patchDefinitionNote = "Patch compliance changed definition during this period "
        + "(device-weighted from 2.9); the change is not shown."

    static let securityScoreDefinitionNote = "The security score changed definition during this "
        + "period (it weighs a different set of inputs at the two ends, such as the EDR agent "
        + "and mSCP compliance); the change is not shown."

    static let securityScoreMarkNote = "The security score changed how it counts \"Checked in\" "
        + "during this period (Macs with no usable date, a date in the future or no Jamf binary "
        + "were counted at one end and left out at the other); the change is not shown."

    static let staleDefinitionNote = "The stale rule (thresholds.stale_device_days or "
        + "stale_basis) changed during this period and the days at one end could not be counted "
        + "again from their snapshots; the change is not shown."

    static let scopeDefinitionNote = "Unmanaged devices were left out at one end of this period "
        + "and counted at the other, so a figure that counts devices is not compared across it; "
        + "the change is not shown."

    static let scopeUnknownNote = "The devices counted at one end of this period could not be "
        + "established (that day could not tell which devices were unmanaged), so a figure that "
        + "counts devices is not compared across it; the change is not shown."

    /// The About-sheet note for a metric whose ends were recorded under different definitions.
    static func definitionNote(for metricID: String, markOnly: Bool = false) -> String? {
        switch metricID {
        case "patchPct": return patchDefinitionNote
        case "securityScore": return markOnly ? securityScoreMarkNote : securityScoreDefinitionNote
        case "staleCount": return staleDefinitionNote
        default: return nil
        }
    }

    /// A figure whose definition on a day differs from the last day that measured it: the
    /// devices it counted (`byScope`: unmanaged devices left out or counted again, or a day
    /// that could not be counted) or its own rule (patch weighting, the score's inputs, the
    /// stale rule, compliance estimate or benchmark).
    struct DayChange: Sendable, Equatable {
        let metricID: String
        let byScope: Bool
        /// With `byScope`: one of the two days could not be counted at all, so it is not known
        /// that other devices were counted (as `Row.scopeUncounted`).
        var uncounted = false
    }

    struct DayPoint: Sendable, Equatable {
        let date: Date
        let values: [String: Double]
        /// The figures that day is not comparable with the one measured before it, in the
        /// order of the metrics; empty on the first day and on a day with no change.
        var changes: [DayChange] = []
    }

    /// The Daily sheet's note for a day: which figures it counted over other devices and which
    /// it measured by another rule. nil when nothing changed. Workbook text, English.
    static func dayChangeNote(_ day: DayPoint, labels: [String: String]) -> String? {
        func clause(_ matches: (DayChange) -> Bool, _ what: String) -> String? {
            let names = day.changes.filter(matches).map { labels[$0.metricID] ?? $0.metricID }
            return names.isEmpty ? nil : "\(names.joined(separator: ", ")) \(what)"
        }
        let clauses = [
            clause({ $0.byScope && !$0.uncounted },
                   "counted over other devices than on the previous measured day"),
            clause({ $0.uncounted },
                   "counted over devices that could not be established on this day or the "
                       + "previous measured day"),
            clause({ !$0.byScope }, "measured differently from the previous measured day"),
        ].compactMap { $0 }
        return clauses.isEmpty ? nil : clauses.joined(separator: "; ")
    }

    let period: ReportPeriod
    let profile: String
    let generatedAt: Date
    let rows: [Row]
    let days: [DayPoint]
    /// The dates of the `ea-results` files this report wanted a value from and could not read.
    var unreadEADays: [Date] = []

    static func build(
        period: ReportPeriod,
        metrics: [PeriodMetric],
        summaries: [DailySummary],
        eaSnapshots: [PeriodEASnapshot],
        profile: String,
        generatedAt: Date = Date(),
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> PeriodReportModel {
        let inPeriod = summaries
            .compactMap { s -> (Date, DailySummary)? in
                guard let d = dayDate(s.date, calendar) else { return nil }
                return (d, s)
            }
            .filter { $0.0 >= calendar.startOfDay(for: period.start.resolved)
                   && $0.0 <= calendar.startOfDay(for: period.end.resolved) }
            .sorted { $0.0 < $1.0 }

        let startSummary = inPeriod.first?.1
        let endSummary = inPeriod.last?.1

        let rows: [Row] = metrics.map { metric in
            switch metric.source {
            case .fleet:
                let s = startSummary.flatMap { fleetValue(metric.id, $0) }
                let e = endSummary.flatMap { fleetValue(metric.id, $0) }
                // nil is not zero: without both ends there is no defensible change.
                // A patch figure from before `patchPctBasis` is a per-title mean, so its
                // gap to a device-weighted end is the definition, not the fleet.
                let reach = Self.scopeReach(of: metric.id)
                let changedScope = s != nil && e != nil
                    && !DailySummary.scopeComparable(reach, startSummary, endSummary)
                let uncounted = changedScope
                    && DailySummary.scopeUncounted(reach, startSummary, endSummary)
                let changedDefinition = changedScope || s != nil && e != nil
                    && Self.definitionDiffers(metric.id, startSummary, endSummary)
                var change: Double?
                if let s, let e, !changedDefinition { change = e - s }
                return Row(metricID: metric.id, label: metric.label, unit: metric.unit,
                           startValue: s, endValue: e, change: change,
                           startDate: period.start.resolved, endDate: period.end.resolved,
                           definitionChanged: changedDefinition, scopeChanged: changedScope,
                           scopeUncounted: uncounted,
                           scoreMarkOnly: metric.id == "securityScore"
                               && SecurityScoreFactor.differOnlyByMark(
                                   [startSummary, endSummary].map { $0?.securityScoreBasis }))
            case .extensionAttribute(let name, let match):
                return eaRow(metric: metric, name: name, match: match,
                             period: period, snapshots: eaSnapshots)
            }
        }

        // Each figure is compared with the last day that measured it, as a chart's line is.
        var lastMeasured: [String: DailySummary] = [:]
        let days = inPeriod.map { (date, s) in
            var v: [String: Double] = [:]
            var changes: [DayChange] = []
            for m in metrics where m.source == .fleet {
                guard let value = fleetValue(m.id, s) else { continue }
                v[m.id] = value
                if let before = lastMeasured[m.id] {
                    let reach = Self.scopeReach(of: m.id)
                    if !DailySummary.scopeComparable(reach, before, s) {
                        changes.append(DayChange(
                            metricID: m.id, byScope: true,
                            uncounted: DailySummary.scopeUncounted(reach, before, s)))
                    } else if Self.definitionDiffers(m.id, before, s) {
                        changes.append(DayChange(metricID: m.id, byScope: false))
                    }
                }
                lastMeasured[m.id] = s
            }
            return DayPoint(date: date, values: v, changes: changes)
        }

        return PeriodReportModel(period: period, profile: profile,
                                 generatedAt: generatedAt, rows: rows, days: days)
    }

    /// Whether the two summaries recorded `metricID` under different definitions: patch
    /// compliance by `patchPctBasis`, the security score by `securityScoreBasis` (the metrics
    /// it weighs), the stale count by the stale rule it was counted under, compliance by
    /// `complianceIsProxy` (an estimate on one day, a benchmark score on the other).
    private static func definitionDiffers(
        _ metricID: String, _ start: DailySummary?, _ end: DailySummary?
    ) -> Bool {
        switch metricID {
        case "compliancePct": return start?.complianceIsProxy != end?.complianceIsProxy
        case "patchPct": return start?.patchPctBasis != end?.patchPctBasis
        case "securityScore": return start?.securityScoreBasis != end?.securityScoreBasis
        case "staleCount": return !DailySummary.staleRuleComparable(start, end)
        default: return false
        }
    }

    /// The population each fleet metric counts, by its id. A metric not listed counts the whole
    /// fleet; `PeriodReportModelTests` fails when `fleetValue` reads an id this lacks.
    static let scopeReaches: [String: ScopeReach] = [
        "totalDevices": .macs, "osCurrentPct": .macs, "staleCount": .macs,
        "fileVaultPct": .security, "sipPct": .security, "firewallPct": .security,
        "gatekeeperPct": .security, "secureBootPct": .security, "bootstrapPct": .security,
        "xprotectPct": .security, "cvePct": .security, "securityScore": .security,
        "compliancePct": ScopeReach.none, "patchPct": ScopeReach.none,
        "mscpScorePct": ScopeReach.none, "crowdstrikePct": ScopeReach.none,
    ]

    static func scopeReach(of metricID: String) -> ScopeReach {
        scopeReaches[metricID] ?? ScopeReach.none
    }

    static func fleetValue(_ id: String, _ s: DailySummary) -> Double? {
        switch id {
        // A day with no Macs measured none, whatever else the summary holds.
        case "totalDevices":   return s.totalDevices > 0 ? Double(s.totalDevices) : nil
        case "fileVaultPct":   return s.fileVaultPct
        case "compliancePct":  return s.compliancePct
        case "osCurrentPct":   return s.osCurrentPct
        case "patchPct":       return s.patchPct
        case "sipPct":         return s.sipPct
        case "firewallPct":    return s.firewallPct
        case "gatekeeperPct":  return s.gatekeeperPct
        case "secureBootPct":  return s.secureBootPct
        case "bootstrapPct":   return s.bootstrapPct
        case "xprotectPct":    return s.xprotectPct
        case "cvePct":         return s.cvePct
        case "mscpScorePct":   return s.mscpScorePct
        case "securityScore":  return s.securityScore
        case "crowdstrikePct": return s.crowdstrikePct
        case "staleCount":     return s.staleCount.map(Double.init)
        default:               return nil
        }
    }

    /// Distributions have no single figure; everything else defers to the one
    /// formatting rule the fleet reports already use, so the same quantity is
    /// not rendered two ways in one app.
    static func formatValue(
        _ v: Double?, unit: PeriodMetric.Unit, percent: PercentFormat = .standard
    ) -> String {
        guard let rollupUnit = unit.rollupUnit else { return "—" }
        return FleetReportEmitter.format(v, unit: rollupUnit, percent: percent)
    }

    /// Percentage change is in percentage points, per `formatDelta`'s existing
    /// rule — a figure quoted into a management document must not be ambiguous
    /// about which it means.
    static func formatChange(
        _ v: Double?, unit: PeriodMetric.Unit, percent: PercentFormat = .standard
    ) -> String {
        guard let rollupUnit = unit.rollupUnit else { return "—" }
        return FleetReportEmitter.formatDelta(v, unit: rollupUnit, percent: percent)
    }

    private static func dayDate(_ s: String, _ c: Calendar) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"; f.calendar = c; f.timeZone = .current
        return f.date(from: s).map(c.startOfDay(for:))
    }
}
