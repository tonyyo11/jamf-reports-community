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

    /// The whole-fleet Mac count: the denominator of a figure whose numerator counts every Mac
    /// (agent coverage). Not the base of the `security` counts: see `aggregate`.
    private(set) var wholeMacs: Int
    /// The `security` summary's total (else the `inventory-summary` sum), the Mac count its
    /// on-counts were taken over. A managed-only aggregate is smaller than `wholeMacs`, and a
    /// count built over `wholeMacs` would read every left-out Mac as a failure.
    let aggregate: Int

    var mobileKey: String?
    var mobileLeftOut: Int?
    var mobileUnknown: Int?
    /// The `security` shares are whole fleet because their rows could not be recounted.
    var securityWholeFleet = false

    /// The aggregate and its base from the caller's own hands: a reader that pairs them itself can
    /// disagree with the summary, so the readers use `init(scope:keys:securityTotal:...)` below.
    /// The `pairedByHand` label is the one token `UnmanagedMacTotalTests` scans the sources for,
    /// whatever the call looks like around it.
    init(
        pairedByHand scope: FleetScope, keys: UnmanagedKeys?, aggregate: Int, base: String,
        overview: [Any]?
    ) {
        self.scope = scope
        self.keys = keys
        self.base = base
        wholeMacs = aggregate
        self.aggregate = aggregate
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
    /// Of the Macs left out, those with no Jamf binary; nil when none (the marker omits a 0).
    var macsLeftOutNoBinary: Int? {
        macsScoped ? keys.flatMap { $0.unmanagedNoBinaryCount > 0 ? $0.unmanagedNoBinaryCount : nil } : nil
    }
    /// The Macs a `security` row names that the join cannot tie to a flag
    /// (`unmatchedSecurityMacs`): kept, and not in `unplacedCount`. Set by the screen that
    /// recounted the shares from them.
    var securityUnmatchedMacs = 0
    /// Not in the marker: a display count for the surfaces that build their note from the run.
    /// The Macs the join cannot place and the Macs the rows a figure used cannot be tied to a
    /// flag, each once.
    var macsUnmatched: Int? {
        macsScoped ? keys.map { $0.unplacedCount + securityUnmatchedMacs } : nil
    }

    /// The unreadable sources as the marker names them; nil when both read.
    private static func names(of sources: Set<UnmanagedKeys.Source>) -> [String]? {
        let named = UnmanagedKeys.Source.allCases.filter(sources.contains).map(\.rawValue)
        return named.isEmpty ? nil : named
    }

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
                ? base + (totals?.aggregateAlreadyExcluded == true
                    ? DailySummary.managedOnlyBaseSuffix : "") : nil,
            securityWholeFleet: securityWholeFleet,
            macsLeftOut: macsLeftOut, mobileLeftOut: mobileLeftOut, macsUnknown: macsUnknown,
            mobileUnknown: mobileUnknown,
            unreadableSources: macsScoped ? keys.flatMap { Self.names(of: $0.unreadable) } : nil,
            macsLeftOutNoBinary: macsLeftOutNoBinary, macsWholeFleet: macsScoped ? wholeMacs : nil)
    }
}

extension SummaryScopeRun {
    /// The run a screen service counts under, from the newest snapshots in `dataDir` (a screen
    /// applies no cache-age limit, as every screen read). The aggregate is the `security`
    /// summary's total, else the `inventory-summary` sum, as the summary writer takes it. nil
    /// with the switch off, which reads nothing.
    static func screen(scope: FleetScope, dataDir: URL, securityTotal: Int?) -> SummaryScopeRun? {
        guard scope.excludesUnmanaged else { return nil }
        let inventory = newestData(CoreDashboard.inventorySummaryKinds, in: dataDir).flatMap {
            try? JSONDecoder().decode([InventorySummaryRow].self, from: $0.nullAsEmptyList)
        }
        return SummaryScopeRun(
            scope: scope, keys: keys(scope: scope, dataDir: dataDir), securityTotal: securityTotal,
            inventory: inventory, overview: overviewRows(dataDir: dataDir))
    }

    /// The Mac aggregate a run counts over and the snapshot it came from, chosen here for every
    /// reader (the summary, the workbook, the HTML report, the screens). The `security` total is
    /// the base when it counts any Mac. A total of zero beside an inventory that counts some is
    /// no total, as the summary has always read it, and the base names the inventory then, so
    /// the `security` rows are recounted only when they are what the aggregate counted.
    static func macAggregate(
        securityTotal: Int?, inventory: [InventorySummaryRow]?
    ) -> (total: Int, base: String) {
        if let securityTotal, securityTotal > 0 { return (securityTotal, "security") }
        let inventoryTotal = inventory?.reduce(0) { $0 + $1.count } ?? 0
        if inventoryTotal > 0 { return (inventoryTotal, "inventory-summary") }
        return (0, securityTotal != nil ? "security" : "inventory-summary")
    }

    /// A run whose aggregate and base come from `macAggregate`, so no reader can pair one
    /// snapshot's total with the other's name.
    init(
        scope: FleetScope, keys: UnmanagedKeys?, securityTotal: Int?,
        inventory: [InventorySummaryRow]?, overview: [Any]?
    ) {
        let chosen = Self.macAggregate(securityTotal: securityTotal, inventory: inventory)
        self.init(
            pairedByHand: scope, keys: keys, aggregate: chosen.total, base: chosen.base,
            overview: overview)
    }

    /// The `security` summary's total is the aggregate, so its per-Mac rows can recount it.
    var aggregateFromSecurity: Bool { base == "security" }

    /// The newest `pro overview` rows of any age, past the digest's source record: the overview
    /// is not one of its inputs, and the scope reads it only to learn what the aggregate
    /// counted. The summary, the screens, the workbook and the HTML report all read it this way,
    /// so one run's kept Mac total is one figure everywhere.
    static func overviewRows(dataDir: URL) -> [Any]? {
        newest(["overview"], in: dataDir) as? [Any]
    }

    /// The keys alone, for a reader that has the kept Macs decided already (the score's sources).
    static func keys(scope: FleetScope, dataDir: URL) -> UnmanagedKeys? {
        scope.unmanagedKeys(
            computers: newestRows(CoreDashboard.computersKinds, in: dataDir),
            compliance: newestRows(CoreDashboard.complianceKinds, in: dataDir))
    }

    /// The rows of the newest snapshot of `kinds` of any age, by the pick the workbook makes
    /// (`CoreDashboard.newestSnapshot`); nil when none could be read.
    private static func newestRows(_ kinds: [String], in dataDir: URL) -> [[String: Any]]? {
        ReportEngine.snapshotRows(newestData(kinds, in: dataDir), kinds: kinds)
    }

    /// The bytes of that pick; an unreadable newest file is nil, never an older spelling's file.
    private static func newestData(_ kinds: [String], in dataDir: URL) -> Data? {
        CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir).flatMap {
            BoundedFile.readNewestSnapshotLogged($0, kind: kinds, inside: dataDir)
        }
    }

    private static func newest(_ kinds: [String], in dataDir: URL) -> Any? {
        kinds.lazy
            .compactMap { try? ReportEngine.loadLatestSnapshotData(kind: $0, dataDir: dataDir) }
            .compactMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
            .map { $0 is NSNull ? [Any]() : $0 }.first
    }
}

extension ReportEngine {
    /// The rows of a `computers` or `device-compliance` snapshot: a bare array, `null` (an empty
    /// list for `device-compliance`; a damaged file for `computers`, see the object form), or an
    /// envelope with `results`; nil when absent or none of those, so "unreadable" is never an
    /// empty list. A caller reading `computers` passes its kinds.
    static func snapshotRows(_ data: Data?, kinds: [String]) -> [[String: Any]]? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        else { return nil }
        return snapshotRows(object: object, kinds: kinds)
    }

    /// The same, from a snapshot already parsed. A `null` is no rows, except for a snapshot of a
    /// kind in `emptyIsNeverNullKinds` (the Jamf Pro computers, whose empty list is `[]`): that is
    /// a damaged file, nil, so a fleet is not read as 0 Macs.
    static func snapshotRows(object: Any?, kinds: [String]) -> [[String: Any]]? {
        if object is NSNull {
            return kinds.contains(where: emptyIsNeverNullKinds.contains) ? nil : []
        }
        return (object as? [[String: Any]])
            ?? (object as? [String: Any]).flatMap { $0["results"] as? [[String: Any]] }
    }

    /// The `security` counts the shares and the score are taken over. `shares` is the recounted
    /// fleet when the rows could, else the unscoped one; `whole` stays over the aggregate the
    /// on-counts cover (P0, P1 and the agent factor are a product's own counts), which is what
    /// the switch off would count.
    struct SecurityBasis {
        let shares: SecurityFleetCounts
        let whole: SecurityFleetCounts
        /// The Mac total the shares divide by.
        let total: Int
        let recounted: Bool
    }

    /// The workbook's and the HTML report's basis for a scoped run, from one decode of the
    /// `security` snapshot. Nil without a summary section or its total.
    static func securityBasis(
        items: [SecurityReportItem], run: SummaryScopeRun, hardware: [String: Bool],
        policy: SecurityControlPolicy
    ) -> SecurityBasis? {
        var summary: SecuritySummaryData?
        var devices: [SecurityDevice] = []
        for item in items {
            switch item {
            case .summary(let section): summary = section.data
            case .device(let device): devices.append(device)
            case .osVersion, .unknown: continue
            }
        }
        guard let summary, summary.totalDevices != nil else { return nil }
        let onCounts = SecurityFleetCounts.onCounts(summary)
        let whole = SecurityFleetCounts.build(
            totalDevices: run.aggregate, onCounts: onCounts, devices: devices, hardware: hardware,
            policy: policy)
        let basis = securityShareBasis(
            run: run, whole: whole, onCounts: onCounts, devices: devices, hardware: hardware,
            policy: policy)
        return SecurityBasis(
            shares: basis.fleet, whole: whole, total: basis.total, recounted: basis.recounted)
    }

    /// The counts a `security` share is taken over, and why.
    struct SecurityShareBasis {
        /// The fleet the shares and the score read; the whole fleet's when nothing was recounted.
        let fleet: SecurityFleetCounts
        /// Its Mac total: the kept Macs when recounted, else every Mac.
        let total: Int
        let onCounts: [SecurityControl: Int]
        /// The rows left the left-out Macs out of the counts (Decision 4).
        let recounted: Bool
        /// The switch is on and the Mac counts could not be taken from the rows, so every share
        /// is whole fleet and the day's marker says so.
        let wholeFleet: Bool
    }

    /// The one place the `security` shares pick their base, for the daily summary and the
    /// workbook alike. `whole` is the fleet over every Mac (P0, P1 and the agent factor stay on
    /// it, being a product's own counts). With the switch off it is returned unchanged.
    static func securityShareBasis(
        run: SummaryScopeRun, whole: SecurityFleetCounts, onCounts: [SecurityControl: Int],
        devices: [SecurityDevice], hardware: [String: Bool], policy: SecurityControlPolicy
    ) -> SecurityShareBasis {
        let unchanged = SecurityShareBasis(
            fleet: whole, total: run.aggregate, onCounts: onCounts, recounted: false,
            // With no on-count no share stayed whole fleet: a run that did not read `security`
            // must not mark the day's shares as counted over every Mac.
            wholeFleet: run.scope.excludesUnmanaged && !onCounts.isEmpty)
        guard run.macsScoped, run.aggregateFromSecurity, let kept = run.keptMacs,
              let scoped = scopedSecurity(
                run: run, onCounts: onCounts, devices: devices, policy: policy)
        else { return unchanged }
        return SecurityShareBasis(
            fleet: SecurityFleetCounts.build(
                totalDevices: kept, onCounts: scoped.onCounts, devices: scoped.devices,
                hardware: hardware, policy: policy),
            total: kept, onCounts: scoped.onCounts, recounted: true, wholeFleet: false)
    }

    /// One Mac of a `security` list: its serial and name together (two Macs can share a serial,
    /// one Mac listed twice is one Mac), or its row when it has neither.
    private static func identity(of device: SecurityDevice, at index: Int) -> String {
        // The join's own key, so a serial the join reads as one Mac is one Mac here.
        let serial = UnmanagedKeys.key(device.serial), name = UnmanagedKeys.key(device.name)
        return serial == nil && name == nil ? "row:\(index)" : "\(serial ?? "")|\(name ?? "")"
    }

    /// The Macs the `security` rows name that the join cannot tie to a flag, each once: a serial
    /// no source lists, a serial two Macs share (a row carries no Jamf ID) or no serial. The join
    /// keeps them (`.unmatched`), and the figures counted over these rows hold them. The Macs
    /// `unplacedCount` holds for a serial are not counted again, so a serial's rows add only the
    /// Macs beyond them. A row with no serial cannot be tied to a Mac the join holds, so it is
    /// counted beside them. Zero without keys, and when the rows did not recount the shares.
    static func unmatchedSecurityMacs(
        run: SummaryScopeRun, items: [SecurityReportItem], recounted: Bool
    ) -> Int {
        guard recounted, let keys = run.keys else { return 0 }
        var devices: [SecurityDevice] = []
        for case .device(let device) in items { devices.append(device) }
        var perSerial: [String: Set<String>] = [:]
        var serialless = Set<String>()
        for (index, device) in devices.enumerated()
        where run.scope.keeps(jamfID: nil, serial: device.serial, keys: keys) == .unmatched {
            let identity = identity(of: device, at: index)
            guard let serial = UnmanagedKeys.key(device.serial) else {
                serialless.insert(identity)
                continue
            }
            perSerial[serial, default: []].insert(identity)
        }
        let listed = perSerial.reduce(0) { total, entry in
            total + max(0, entry.value.count - keys.unplaced(serial: entry.key))
        }
        return listed + serialless.count
    }

    /// The `security` on-counts and device rows the shares are counted over, with the Macs the
    /// scope leaves out removed. A left-out Mac that reads a control on lowers that control's
    /// count; one that reads neither on nor off (not reported, never inventoried) lowers
    /// nothing. When the aggregate already counted managed Macs alone nothing is lowered.
    /// nil when the rows cannot recount: no per-Mac rows, or rows for fewer distinct kept Macs
    /// than the run keeps (a list that is partial, or holds one Mac twice, is not the fleet).
    static func scopedSecurity(
        run: SummaryScopeRun, onCounts: [SecurityControl: Int], devices: [SecurityDevice],
        policy: SecurityControlPolicy
    ) -> (onCounts: [SecurityControl: Int], devices: [SecurityDevice])? {
        guard let keys = run.keys, run.macsScoped, let totals = run.totals,
              let keptMacs = run.keptMacs, !devices.isEmpty else { return nil }
        var kept: [SecurityDevice] = []
        var leftOut: [SecurityDevice] = []
        for device in devices {
            if run.scope.keeps(jamfID: nil, serial: device.serial, keys: keys) == .leftOut {
                leftOut.append(device)
            } else {
                kept.append(device)
            }
        }
        // Rows for every kept Mac, or the shares would read a partial list as the fleet.
        let distinctKept = Set(kept.enumerated().map { identity(of: $1, at: $0) })
        guard distinctKept.count >= keptMacs else { return nil }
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

/// The change parts of a run, made once the run knows which scope its figures counted under.
/// A struct, so a trailing closure at a call site still means `onLine`.
struct ScopedChanges {
    let make: (FleetScope) -> FleetChangeSummary?

    init(_ make: @escaping (FleetScope) -> FleetChangeSummary?) { self.make = make }
}

extension DailySummary {
    /// Sets the change parts, taken under the scope this day's Mac figures counted under: the
    /// configured one when the day counted its Macs, the whole fleet when it could not tell
    /// which are unmanaged (its drift could not either).
    mutating func attach(_ changes: ScopedChanges?, under config: ReportConfig) {
        self.changes = changes?.make(
            fleetScope?.scopesMacs == true ? FleetScope(config: config) : .whole)
    }
}
