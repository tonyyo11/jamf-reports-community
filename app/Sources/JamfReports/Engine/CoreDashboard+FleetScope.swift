import Foundation

/// The fleet scope (`devices.exclude_unmanaged`) as the workbook reads it. One `SummaryScopeRun`
/// per report holds the keys, the kept Mac total and the left-out count the daily summary
/// records, so a tab and `summary.json` read one decision; with the switch off nothing here
/// reads a snapshot and every helper returns its input.
extension CoreDashboard {
    static let computersKinds = ["computers", "computers-list", "computers_list"]
    static let complianceKinds = ["device-compliance", "device_compliance"]
    static let inventorySummaryKinds = ["inventory-summary", "inventory_summary"]
    /// The workbook and the HTML report read these two scans under every spelling either has
    /// used, so a day saved under any of them is the one both read.
    static let patchFailureKinds = [
        "patch-device-failures", "patch_device_failures", "patch-failures"]
    static let updateFailureKinds = [
        "update-device-failures", "update_device_failures", "update-failures"]

    /// The spellings one report is saved under: the set `kind` belongs to, else `kind` alone. A
    /// reader of one of them reads the newest file of all of them (`newestSnapshot`).
    static func spellings(of kind: String) -> [String] {
        [computersKinds, complianceKinds, inventorySummaryKinds, patchFailureKinds,
         updateFailureKinds].first { $0.contains(kind) } ?? [kind]
    }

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
            ReportEngine.snapshotRows(object: try? loadLatestJSON(names: names), kinds: names)
        }
        let keys = scope.unmanagedKeys(
            computers: rows(Self.computersKinds), compliance: rows(Self.complianceKinds))
        let fromSecurity = loadLatestTyped(names: ["security"], as: [SecurityReportItem].self)?
            .compactMap { item -> Int? in
                if case .summary(let section) = item { section.data.totalDevices } else { nil }
            }.first
        let inventory = loadLatestTyped(
            names: Self.inventorySummaryKinds, as: [InventorySummaryRow].self)
        return SummaryScopeRun(
            scope: scope, keys: keys, securityTotal: fromSecurity, inventory: inventory,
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

    /// The mobile inventory rows split by their `Managed` cell (Yes, No or blank for unknown).
    private func mobileSplit(
        _ rows: [[String: Any]]
    ) -> (kept: [[String: Any]], leftOut: Int, unknown: Int) {
        func managed(_ row: [String: Any]) -> Bool? {
            switch row["Managed"] as? String {
            case "Yes": true
            case "No": false
            default: nil
            }
        }
        return fleetScope.partition(rows, managed: managed)
    }

    /// The mobile inventory rows a figure counts. `leftOut` is nil with the switch off and when
    /// no row carries the flag: the count could not be made, which is not zero.
    func keptMobile(_ rows: [[String: Any]]) -> (kept: [[String: Any]], leftOut: Int?) {
        guard fleetScope.excludesUnmanaged else { return (rows, nil) }
        let split = mobileSplit(rows)
        return (split.kept, split.unknown == rows.count ? nil : split.leftOut)
    }

    /// What the scope left out of this report's figures: the Mac counts the summary records,
    /// and the mobile rows split as the mobile tabs split them. nil with the switch off.
    func makeScopeNote() -> FleetScopeNote? {
        guard var run = scopeRun else { return nil }
        // The shares are whole fleet when the rows could not recount them, as the summary marks.
        if let items = loadLatestTyped(names: ["security"], as: [SecurityReportItem].self),
           let basis = securityBasis(items: items) {
            run.securityWholeFleet = !basis.recounted
            run.securityUnmatchedMacs = ReportEngine.unmatchedSecurityMacs(
                run: run, items: items, recounted: basis.recounted)
        }
        let rows = normalizeMobileInventory()
        var note = FleetScopeNote(
            run: run, hasMobile: !rows.isEmpty, wholeFleet: FleetScopeNote.proWholeFleetFigures())
        let mobile = keptMobile(rows)
        note?.mobileLeftOut = mobile.leftOut
        note?.mobileUnknown = rows.isEmpty ? nil : mobileSplit(rows).unknown
        note?.mobileUncounted = !rows.isEmpty && mobile.leftOut == nil
        return note
    }

    /// The note for a sheet whose figures count every device whatever the switch says (design
    /// Decision 4); nil with the switch off. The names are the sheet's own, in English.
    func wholeFleetSheetNote(_ figures: [String]) -> String? {
        scopeRun == nil ? nil : FleetScopeNote.wholeFleet(figures).englishText
    }

    /// OS Currency counts its mobile rows under the scope and its macOS row over every Mac, so
    /// the note says what it left out of the first and names the second as the exception.
    var osCurrencyScopeNote: String? {
        guard var note = scopeNote else { return nil }
        note.macsAbsent = true
        // The run's whole-fleet figures (agent coverage, patch compliance) are not this sheet's.
        note.wholeFleetFigures = []
        let mobile = note.englishText
        let macRow = "the macOS row, which counts every Mac, unmanaged ones included."
        return mobile.isEmpty ? "The macOS row counts every Mac, unmanaged ones included."
            : "\(mobile) The exception is \(macRow)"
    }

    typealias SecurityBasis = ReportEngine.SecurityBasis

    func securityBasis(items: [SecurityReportItem]) -> SecurityBasis? {
        let policy = config.resolvedSecurityPolicy
        guard let reported = securityFleet(items: items) else { return nil }
        guard let run = scopeRun else {
            return SecurityBasis(
                shares: reported, whole: reported, total: reported.totalDevices, recounted: false)
        }
        return ReportEngine.securityBasis(
            items: items, run: run, hardware: hardwareFor(policy), policy: policy)
    }
}
