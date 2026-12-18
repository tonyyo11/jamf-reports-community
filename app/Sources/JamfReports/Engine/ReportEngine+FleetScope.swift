import Foundation

/// What one summary run counts under `devices.exclude_unmanaged`, decided once from the run's
/// own snapshots: the keys that name the unmanaged Macs, the Mac counts, and the marker the day
/// records. With the switch off nothing here is built and `recorded` is nil, so the summary
/// carries no marker and every figure is the whole fleet's.
struct SummaryScopeRun {
    let scope: FleetScope
    /// nil with the switch off, or when neither `computers` nor `device-compliance` was readable.
    let keys: UnmanagedKeys?
    /// The Mac counts; nil unless the keys exist and the aggregate holds at least one Mac.
    private(set) var totals: FleetScope.MacTotals?
    /// Which total the Mac count was made from: "security" or "inventory-summary".
    private(set) var base = "security"

    /// The whole-fleet Mac count: the denominator of a figure whose numerator counts every Mac.
    private(set) var wholeMacs: Int

    var mobileKey: String?
    var mobileLeftOut: Int?
    /// The `security` shares are whole fleet because their rows could not be recounted.
    var securityWholeFleet = false

    init(
        scope: FleetScope, keys: UnmanagedKeys?, aggregate: Int, base: String, overview: [Any]?
    ) {
        self.scope = scope
        self.keys = keys
        self.base = base
        wholeMacs = aggregate
        guard scope.excludesUnmanaged, let keys, aggregate > 0 else { return }
        let made = FleetScope.keptMacTotal(
            aggregate: aggregate, macsLeftOut: keys.unmanagedCount, overview: overview)
        totals = made
        wholeMacs = made.wholeFleet
    }

    /// Mac figures count the kept Macs. False when the switch is off, the keys could not be
    /// built, or more rows are left out than the aggregate holds (then every Mac figure stays
    /// whole fleet and the marker says the Macs could not be counted).
    var macsScoped: Bool { totals?.kept != nil }
    var keptMacs: Int? { totals?.kept }
    /// Every Mac was left out: a measured day with no Mac figure, never an unmeasured one.
    var allMacsLeftOut: Bool { keptMacs == 0 && (keys?.unmanagedCount ?? 0) > 0 }
    var macsLeftOut: Int? { macsScoped ? keys?.unmanagedCount : nil }
    var macsUnknown: Int? { macsScoped ? keys?.unknownCount : nil }

    /// The day's marker; nil with the switch off. A population this run could not scope has a
    /// nil key, which is its own basis.
    var recorded: RecordedFleetScope? {
        guard scope.excludesUnmanaged else { return nil }
        let macsKey = macsScoped ? RecordedFleetScope.unmanagedOut : nil
        let anyScoped = macsKey != nil || mobileKey != nil
        return RecordedFleetScope(
            key: anyScoped ? RecordedFleetScope.unmanagedOut : nil, macsKey: macsKey,
            mobileKey: mobileKey,
            macsBase: macsScoped
                ? base + (totals?.aggregateAlreadyExcluded == true ? ":managed-only" : "") : nil,
            securityWholeFleet: securityWholeFleet,
            macsLeftOut: macsLeftOut, mobileLeftOut: mobileLeftOut, macsUnknown: macsUnknown)
    }
}

extension ReportEngine {
    /// The rows of a `computers` or `device-compliance` snapshot: a bare array, or an envelope
    /// with `results`; nil when absent or neither, so "unreadable" is never an empty list.
    static func snapshotRows(_ data: Data?) -> [[String: Any]]? {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        return (object as? [[String: Any]])
            ?? (object as? [String: Any]).flatMap { $0["results"] as? [[String: Any]] }
    }

    /// The newest `pro overview` rows, read past the digest's source record: the overview is
    /// not one of its inputs, and the scope reads it only to learn what the aggregate counted.
    static func overviewRows(dataDir: URL, maxCacheAgeHours: Int, now: Date) -> [Any]? {
        (try? loadLatestSnapshotData(
            kind: "overview", dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours, now: now))
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [Any] }
    }

    /// The `security` on-counts and device rows the shares are counted over, with the Macs the
    /// scope leaves out removed. A left-out Mac that reads a control on lowers that control's
    /// count; one that reads neither on nor off (not reported, never inventoried) lowers
    /// nothing. When the aggregate already counted managed Macs alone nothing is lowered.
    /// nil when the rows cannot recount: no per-Mac rows, or fewer rows than Macs.
    static func scopedSecurity(
        run: SummaryScopeRun, onCounts: [SecurityControl: Int], devices: [SecurityDevice],
        aggregate: Int, policy: SecurityControlPolicy
    ) -> (onCounts: [SecurityControl: Int], devices: [SecurityDevice])? {
        guard let keys = run.keys, run.macsScoped, let totals = run.totals,
              !devices.isEmpty,
              totals.aggregateAlreadyExcluded || devices.count >= aggregate else { return nil }
        var kept: [SecurityDevice] = []
        var leftOut: [SecurityDevice] = []
        for device in devices {
            if run.scope.keeps(jamfID: nil, serial: device.serial, keys: keys) == .leftOut {
                leftOut.append(device)
            } else {
                kept.append(device)
            }
        }
        // Every Mac the scope leaves out must be a row here, or a left-out Mac that reads a
        // control on would stay in its on-count and the share could pass its own kept total.
        guard totals.aggregateAlreadyExcluded || leftOut.count == keys.unmanagedCount
        else { return nil }
        var lowered = onCounts
        if !totals.aggregateAlreadyExcluded {
            for (control, reported) in onCounts {
                let onAmongLeftOut = leftOut.filter {
                    $0.reading(of: control, policy: policy) == true
                }.count
                lowered[control] = max(reported - onAmongLeftOut, 0)
            }
        }
        return (lowered, kept)
    }
}
