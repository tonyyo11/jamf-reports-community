import Foundation

// MARK: - HtmlReport+FleetScope
//
// The fleet scope (`devices.exclude_unmanaged`) as the HTML report reads it, and so the PDF,
// which renders the same page. One `SummaryScopeRun` per report holds the keys, the kept Mac
// total and the left-out count that the daily summary and the workbook record, so the three read
// one decision. With the switch off nothing here reads a snapshot and `Inputs` holds the raw
// lists it always held.

extension HtmlReport {

    var fleetScope: FleetScope { FleetScope(config: config) }

    /// The rows of the newest `kinds` snapshot that lists any, `[]` when one was read and listed
    /// none, nil when none could be read: `rows` returns `[]` for an unreadable file and an empty
    /// one alike, and the keys must tell them apart.
    private func scopeRows(_ kinds: [String]) -> [[String: Any]]? {
        var sawEmpty = false
        for kind in kinds {
            guard let rows = ReportEngine.snapshotRows(loadJSONData(kind: kind)) else { continue }
            if !rows.isEmpty { return rows }
            sawEmpty = true
        }
        return sawEmpty ? [] : nil
    }

    /// The run's scope, nil with the switch off. The aggregate and its base come from
    /// `SummaryScopeRun.macAggregate`, as the summary and the workbook take them; an overview
    /// total alone is server-wide and counts nothing here (the Macs stay whole fleet).
    func makeScopeRun(_ inputs: Inputs) -> SummaryScopeRun? {
        let scope = fleetScope
        guard scope.excludesUnmanaged else { return nil }
        let keys = scope.unmanagedKeys(
            computers: inputs.computers.isEmpty
                ? scopeRows(CoreDashboard.computersKinds) : inputs.computers,
            compliance: inputs.deviceCompliance.isEmpty
                ? scopeRows(CoreDashboard.complianceKinds) : inputs.deviceCompliance)
        let secData = inputs.security.first { $0["section"] as? String == "summary" }?["data"]
            as? [String: Any]
        let fromSecurity = secData.flatMap { asInt($0["total_devices"]) }
        let inventory = ["inventory-summary", "inventory_summary"].lazy
            .compactMap { loadJSONData(kind: $0) }
            .compactMap { try? JSONDecoder().decode(
                [InventorySummaryRow].self, from: $0.nullAsEmptyList) }
            .first
        return SummaryScopeRun(
            scope: scope, keys: keys, securityTotal: fromSecurity, inventory: inventory,
            overview: inputs.overview.isEmpty ? nil : inputs.overview)
    }

    /// Whether a Mac figure counts the `computers` row: always with the switch off, or when the
    /// Macs could not be counted.
    func keepsMac(_ item: [String: Any], run: SummaryScopeRun?) -> Bool {
        guard let run, run.macsScoped else { return true }
        let mac = ComputerDates(item: item)
        return run.scope.keeps(jamfID: mac.jamfID, serial: mac.serial, keys: run.keys).isKept
    }

    /// The same for a `device-compliance` row, which names its Mac by `id`, `jamf_id` or
    /// `device_id` and `serial` (`DeviceComplianceRow`).
    func keepsComplianceRow(_ row: [String: Any], run: SummaryScopeRun?) -> Bool {
        guard let run, run.macsScoped else { return true }
        let jamfID = ["id", "jamf_id", "device_id"].lazy.compactMap { asInt(row[$0]) }
            .first.map(String.init)
        return run.scope.keeps(jamfID: jamfID, serial: row["serial"] as? String, keys: run.keys)
            .isKept
    }

    /// The `security` counts under the run's scope: the fleet the shares divide, the whole fleet
    /// P0 and P1 count over, the Macs behind the P0 gaps (whole fleet, a product's own count),
    /// and the Mac total the shares divide by. With no run it is `securityCounts` as it was.
    func scopedSecurityCounts(run: SummaryScopeRun?) -> SecurityCounts {
        guard let run, let data = loadJSONData(kind: "security"),
              let items = try? JSONDecoder().decode(
                  [SecurityReportItem].self, from: data.nullAsEmptyList)
        else {
            let plain = securityCounts()
            return SecurityCounts(fleet: plain.fleet, whole: plain.fleet, p0Gaps: plain.p0Gaps)
        }
        let policy = config.resolvedSecurityPolicy
        let hardware = HardwareEncryption.index(dataDir: dataDir, for: policy)
        let p0Gaps = P0Gaps.build(items: items, hardware: hardware, policy: policy)
        guard let basis = ReportEngine.securityBasis(
            items: items, run: run, hardware: hardware, policy: policy) else {
            let plain = SecurityFleetCounts.build(items: items, hardware: hardware, policy: policy)
            return SecurityCounts(fleet: plain, whole: plain, p0Gaps: p0Gaps)
        }
        return SecurityCounts(
            fleet: basis.shares, whole: basis.whole, p0Gaps: p0Gaps, total: basis.total,
            recounted: basis.recounted,
            unmatchedMacs: ReportEngine.unmatchedSecurityMacs(
                run: run, items: items, recounted: basis.recounted))
    }

    /// What the scope left out of this report, from the run that decided its figures; nil with
    /// the switch off. Mobile devices are named only when the mobile section loaded some.
    func scopeNote(_ inputs: Inputs) -> FleetScopeNote? {
        guard var run = inputs.scopeRun else { return nil }
        if let recounted = inputs.securityRecounted { run.securityWholeFleet = !recounted }
        run.securityUnmatchedMacs = inputs.securityUnmatchedMacs
        let hasMobile = (inputs.mobile?.totalDevices ?? 0) > 0 || inputs.mobileLeftOut != nil
        var note = FleetScopeNote(
            run: run, hasMobile: hasMobile,
            wholeFleet: FleetScopeNote.proWholeFleetFigures()
                + (inputs.totalIsWholeFleet ? [L("Total Computers")] : [])
                + (inputs.security.contains { $0["section"] as? String == "os_version" }
                    ? [L("macOS Version Distribution")] : []))
        note?.mobileLeftOut = inputs.mobileLeftOut
        note?.mobileUnknown = hasMobile ? inputs.mobileUnknown : nil
        note?.mobileUncounted = hasMobile && inputs.mobileLeftOut == nil
        return note
    }

    /// One strip under the header saying so; empty with the switch off, so the page is the one
    /// it always was. The inline style keeps the style sheet unchanged.
    func scopeStrip(_ inputs: Inputs) -> String {
        guard let note = scopeNote(inputs), !note.sentences.isEmpty else { return "" }
        let text = HtmlSectionFormatters.escapeHTML(note.englishText)
        return "\n<div class=\"scope-strip\" role=\"note\" style=\"background:var(--bg2);"
            + "border-bottom:1px solid var(--border);padding:0.5rem 2rem;font-size:0.82rem;"
            + "color:var(--subtext)\">\(text)</div>"
    }

    struct SecurityCounts {
        let fleet: SecurityFleetCounts?
        let whole: SecurityFleetCounts?
        let p0Gaps: P0Gaps
        /// The Mac total the shares divide by; nil when the report has no scope to apply.
        var total: Int?
        /// Whether the rows recounted the shares over the kept Macs; nil with no basis to say.
        var recounted: Bool?
        /// The Macs those rows cannot tie to a flag, which the note counts.
        var unmatchedMacs = 0
    }
}
