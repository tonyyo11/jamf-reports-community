import Foundation

/// The fleet scope (`devices.exclude_unmanaged`) as the workbook reads it. One `SummaryScopeRun`
/// per report holds the keys, the kept Mac total and the left-out count the daily summary
/// records, so a tab and `summary.json` read one decision; with the switch off nothing here
/// reads a snapshot and every helper returns its input.
extension CoreDashboard {
    static let computersKinds = ["computers", "computers-list", "computers_list"]
    static let complianceKinds = ["device-compliance", "device_compliance"]

    var fleetScope: FleetScope { FleetScope(config: config) }

    /// The scope Mac figures count: whole when the run could not count the Macs (no keys, or more
    /// rows left out than the aggregate holds).
    var macScope: FleetScope { scopeRun?.macsScoped == true ? fleetScope : .whole }

    var macKeys: UnmanagedKeys? { macScope.excludesUnmanaged ? scopeRun?.keys : nil }

    /// Macs left out of the Mac figures; nil when none are (switch off, or not countable).
    var macsLeftOut: Int? { scopeRun?.macsLeftOut }

    /// The kept Mac total from the same function the summary uses; nil unless scoped.
    var keptMacTotal: Int? { scopeRun?.keptMacs }

    func makeScopeRun() -> SummaryScopeRun? {
        let scope = fleetScope
        guard scope.excludesUnmanaged else { return nil }
        func rows(_ names: [String]) -> [[String: Any]]? {
            ReportEngine.snapshotRows(object: try? loadLatestJSON(names: names))
        }
        let keys = scope.unmanagedKeys(
            computers: rows(Self.computersKinds), compliance: rows(Self.complianceKinds))
        let fromSecurity = loadLatestTyped(names: ["security"], as: [SecurityReportItem].self)?
            .compactMap { item -> Int? in
                if case .summary(let section) = item { section.data.totalDevices } else { nil }
            }.first
        let inventory = loadLatestTyped(
            names: ["inventory-summary", "inventory_summary"], as: [InventorySummaryRow].self)
        return SummaryScopeRun(
            scope: scope, keys: keys,
            aggregate: fromSecurity ?? inventory?.reduce(0) { $0 + $1.count } ?? 0,
            base: fromSecurity != nil ? "security" : "inventory-summary",
            overview: (try? loadLatestJSON(names: ["overview"])) as? [Any])
    }

    /// The `device-compliance` rows a Mac figure counts, by the `computers` flag first
    /// (Decision 5), never the row's own `managed`.
    func keptCompliance(_ rows: [DeviceComplianceRow]) -> [DeviceComplianceRow] {
        let (scope, keys) = (macScope, macKeys)
        guard scope.excludesUnmanaged else { return rows }
        return rows.filter { scope.keeps(jamfID: $0.jamfID, serial: $0.serial, keys: keys).isKept }
    }

    /// The `computers` rows a Mac figure counts.
    func keptComputers(_ rows: [[String: Any]]) -> [[String: Any]] {
        macScope.keptComputers(rows, keys: macKeys)
    }

    /// The mobile inventory rows a figure counts, by their `Managed` cell (Yes, No or blank for
    /// unknown). `leftOut` is nil with the switch off and when no row carries the flag: the
    /// count could not be made, which is not zero.
    func keptMobile(_ rows: [[String: Any]]) -> (kept: [[String: Any]], leftOut: Int?) {
        let scope = fleetScope
        guard scope.excludesUnmanaged else { return (rows, nil) }
        func managed(_ row: [String: Any]) -> Bool? {
            switch row["Managed"] as? String {
            case "Yes": true
            case "No": false
            default: nil
            }
        }
        let split = scope.partition(rows, managed: managed)
        return (split.kept, split.unknown == rows.count ? nil : split.leftOut)
    }

    /// The `security` counts the shares and the score are taken over. `shares` is the recounted
    /// fleet when the rows could, else the whole fleet's; `whole` stays over every Mac (P0, P1
    /// and the agent factor are a product's own counts). Nil without a summary section.
    struct SecurityBasis {
        let shares: SecurityFleetCounts
        let whole: SecurityFleetCounts
        /// The Mac total the shares divide by.
        let total: Int
        let recounted: Bool
    }

    func securityBasis(items: [SecurityReportItem]) -> SecurityBasis? {
        let policy = config.resolvedSecurityPolicy
        guard let reported = securityFleet(items: items) else { return nil }
        guard let run = scopeRun else {
            return SecurityBasis(
                shares: reported, whole: reported, total: reported.totalDevices, recounted: false)
        }
        var summary: SecuritySummaryData?
        var devices: [SecurityDevice] = []
        for item in items {
            switch item {
            case .summary(let section): summary = section.data
            case .device(let device): devices.append(device)
            case .osVersion, .unknown: continue
            }
        }
        guard let summary, let aggregate = summary.totalDevices else { return nil }
        let hardware = hardwareFor(policy)
        let onCounts = SecurityFleetCounts.onCounts(summary)
        let whole = SecurityFleetCounts.build(
            totalDevices: run.wholeMacs, onCounts: onCounts, devices: devices, hardware: hardware,
            policy: policy)
        let basis = ReportEngine.securityShareBasis(
            run: run, whole: whole, onCounts: onCounts, devices: devices, aggregate: aggregate,
            fromSecurity: true, hardware: hardware, policy: policy)
        return SecurityBasis(
            shares: basis.fleet, whole: whole, total: basis.total, recounted: basis.recounted)
    }
}
