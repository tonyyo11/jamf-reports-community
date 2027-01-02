import Foundation

// MARK: - HtmlReport+Sections
//
// The detail-section renderers. Each is a pure instance method that takes the snapshot rows
// `HtmlReport.loadInputs` read and returns an `HtmlBlock`: markup for a block inside a detail
// group, or the reason the section left none (it is listed in the audit appendix).
//
// All user-controlled strings MUST go through `HtmlSectionFormatters.escapeHTML(_:)`
// before interpolation. No exceptions.

extension HtmlReport {

    // MARK: - 0. aiNarrative (F3 — GUI-generate only)

    /// AI-generated executive narrative, rendered above the figures. Model output is
    /// untrusted dynamic text — always escaped.
    func buildAINarrativeSection(_ narrative: String) -> String {
        let f = HtmlSectionFormatters.self
        return """
        <section class="summary-block" id="ai-narrative">
          <h2>AI Fleet Summary</h2>
          <p>\(f.escapeHTML(narrative))</p>
          <p class="ai-note">AI-generated summary — verify against the metrics below.</p>
        </section>
        """
    }

    /// The security sentence of the Security and compliance group, worded from the counts its
    /// tiles show (`SecurityFleetCounts`, under the workspace's security policy). A gap is a Mac
    /// measured off for a control at the `fail` level; the counts are per control, so a Mac
    /// missing two controls appears in both. device-compliance rows carry no failure count,
    /// so they cannot say how many Macs meet a requirement.
    static func securityGapSentence(_ fleet: SecurityFleetCounts?) -> String {
        guard let fleet, fleet.totalDevices > 0 else {
            return "No security control counts are available in the current snapshot."
        }
        let evaluated = SecurityControl.allCases.filter {
            guard let control = fleet.controls[$0] else { return false }
            return control.level != .ignore
        }
        guard !evaluated.isEmpty else {
            return "No security control is counted under this workspace's security policy."
        }
        let gaps = evaluated.compactMap { control -> String? in
            let n = fleet.controls[control]?.fail ?? 0
            guard n > 0 else { return nil }
            return "\(CompliancePostureService.label(control)) off on \(n) Mac\(n == 1 ? "" : "s")"
        }
        // A control most Macs did not report is not one no Mac fails: it is named apart.
        let silent = fleet.mostlyUnreportedControls.filter(evaluated.contains)
        let measured = evaluated.filter { !silent.contains($0) }
        var parts: [String] = []
        if !gaps.isEmpty {
            parts.append("Security gaps to remediate: " + gaps.joined(separator: ", ") + ".")
        } else if !measured.isEmpty {
            parts.append("No Mac has a gap in "
                + measured.map(CompliancePostureService.label).joined(separator: ", ") + ".")
        }
        if !silent.isEmpty { parts.append(mostlyUnreportedSentence(silent)) }
        var sentence = parts.joined(separator: " ")
        let unreported = evaluated.reduce(0) { $0 + (fleet.controls[$1]?.notReported ?? 0) }
        if unreported > 0 {
            sentence += " \(unreported) control value\(unreported == 1 ? " was" : "s were") not "
                + "reported by Jamf and not counted as gaps."
        }
        return sentence
    }

    /// "Most Macs did not report SIP, so a gap there cannot be ruled out."
    static func mostlyUnreportedSentence(_ controls: [SecurityControl]) -> String {
        "Most Macs did not report "
            + controls.map(CompliancePostureService.label).joined(separator: ", ")
            + ", so a gap there cannot be ruled out."
    }

    /// The Needs attention section's line when no rule fires. It says "measured" when most Macs
    /// left a security control unreported, since nothing was seen to need attention there.
    static func attentionClearSentence(
        _ fleet: SecurityFleetCounts?, notRead: String? = nil
    ) -> String {
        let silent = fleet?.mostlyUnreportedControls ?? []
        // A snapshot that was refused is not a fleet with nothing to report: say what was left out.
        let lead = notRead == nil ? "right now." : "in the data that was read."
        let clear = silent.isEmpty
            ? "Nothing needs attention \(lead)"
            : "Nothing measured needs attention \(lead) " + mostlyUnreportedSentence(silent)
        return notRead.map { clear + " Left out of this report: \($0)." } ?? clear
    }

    // MARK: - recentFailures

    /// The `update-device-failures` snapshot is one envelope (`[{error_devices, failed_plans,
    /// ...}]`, either list `null` when empty), not a list of failures. This returns its
    /// failure rows. The reader has already refused a document that is not a scan
    /// (`CoreDashboard.isUpdateScan`), flat rows included, so every element carries its lists.
    /// Only the first envelope counts, as on the Updates screen and in the workbook.
    static func updateFailureRows(from snapshot: [[String: Any]]) -> [[String: Any]] {
        snapshot.prefix(1).flatMap { element in
            (element["error_devices"] as? [[String: Any]] ?? [])
                + (element["failed_plans"] as? [[String: Any]] ?? [])
        }
    }

    private static func ageRank(_ daysAgo: Int?) -> Int { daysAgo ?? Int.max }

    /// Device-level patch and update failures, newest first: ten shown, the rest behind
    /// "Show all". A row with no readable date is not the newest; it sorts last.
    func buildRecentFailures(
        patchFailures: [[String: Any]],
        updateFailures: [[String: Any]],
        unreadableScans: [String]
    ) -> HtmlBlock {
        struct FailureRow {
            let device: String
            let serial: String
            let title: String
            let source: String
            let daysAgo: Int?
        }

        var rows: [FailureRow] = []

        for item in patchFailures {
            let device = item["device"] as? String ?? item["name"] as? String ?? ""
            let serial = item["serial"] as? String ?? item["serial_number"] as? String ?? ""
            let title = item["policy"] as? String ?? item["title"] as? String ?? ""
            let date = item["status_date"] as? String ?? ""
            rows.append(FailureRow(
                device: device, serial: serial, title: title,
                source: "Patch", daysAgo: daysAgo(from: date)
            ))
        }

        for item in updateFailures {
            let device = item["name"] as? String ?? ""
            let serial = item["serial"] as? String ?? ""
            let title = item["version"] as? String ?? item["product_key"] as? String ?? ""
            let date = item["updated"] as? String ?? item["last_event"] as? String ?? ""
            rows.append(FailureRow(
                device: device, serial: serial, title: title,
                source: "Update", daysAgo: daysAgo(from: date)
            ))
        }

        // A scan that could not be read is said in the section, not read as no failures.
        let notes = unreadableScans.map {
            "<p class=\"block-note\">" + HtmlSectionFormatters.escapeHTML(
                "The \($0) failure scan could not be read, so its failures are not listed.")
                + "</p>"
        }.joined()
        guard !rows.isEmpty else {
            guard !notes.isEmpty else {
                return .omitted("no patch or update failures in the snapshots")
            }
            return .shown(HtmlSectionFormatters.block(
                id: "recent-failures", title: "Recent failures", body: notes))
        }

        let tableRows = rows.sorted { Self.ageRank($0.daysAgo) < Self.ageRank($1.daysAgo) }
            .map { row -> [String] in
                let daysLabel = row.daysAgo.map { "\($0)d ago" } ?? "—"
                return [row.device, row.serial, row.title, row.source, daysLabel]
            }

        return .shown(HtmlSectionFormatters.block(
            id: "recent-failures",
            title: "Recent failures (\(rows.count))",
            body: notes + HtmlSectionFormatters.renderCappedTable(
                headers: ["Device", "Serial", "Title", "Source", "Age"],
                rows: tableRows, maxRows: HtmlSectionFormatters.maxFailureRows,
                expanded: expandAll)))
    }

    // MARK: - interventionList

    /// The Macs that are stale under the stale rule (`thresholds.stale_device_days` and
    /// `stale_basis`), oldest first, each with its stale age. A Mac without a date the rule
    /// counts has never had it, so it is the oldest of all, unless it is unmanaged and has
    /// never checked in: that is `binaryMissingComputers`, not stale.
    func staleComputers(
        _ computers: [[String: Any]], judging: JudgingDate,
        interventions: ManagementReport.Interventions = .none
    ) -> [(item: [String: Any], age: StaleAge)] {
        computers.compactMap { item -> (item: [String: Any], age: StaleAge)? in
            let facts = interventions.facts(of: item)
            guard !facts.binaryMissing,
                  let age = staleRuleAge(
                      facts.dates, checkInDays: facts.checkInDays, judging: judging),
                  isStale(age) else { return nil }
            return (item, age)
        }.sorted { $0.age > $1.age }
    }

    /// The stale rule's age of a Mac, whether or not it is past the threshold.
    private func staleRuleAge(
        _ dates: ComputerDates, checkInDays: Int? = nil, judging: JudgingDate
    ) -> StaleAge? {
        config.staleRule.age(
            of: StaleInputs(
                checkInDays: checkInDays, checkIn: dates.checkIn, inventory: dates.inventory,
                contact: dates.contact, carriesDates: true),
            judging: judging)
    }

    private func isStale(_ age: StaleAge) -> Bool { age > .days(config.staleRule.days) }

    /// The gap a Mac shows (`ContactGap`), nil when none: the one place the report reads it, so
    /// the attention sentences, the group headline and the intervention list agree.
    func contactGap(
        of item: [String: Any], judging: JudgingDate,
        interventions: ManagementReport.Interventions = .none
    ) -> ContactGap? {
        let facts = interventions.facts(of: item)
        guard !facts.binaryMissing else { return nil }
        let dates = facts.dates
        return ContactGap.of(
            checkIn: dates.checkIn, checkInDays: facts.checkInDays,
            checkInDaysAsOf: facts.checkInDaysAsOf, inventory: dates.inventory,
            contact: dates.contact, staleDays: config.staleRule.days,
            gapDays: config.contactGapDays, now: judging.day)
    }

    /// The Macs MDM reaches whose check-in or inventory lags (`ContactGap`), counted by kind.
    func contactGapCounts(
        _ computers: [[String: Any]], judging: JudgingDate,
        interventions: ManagementReport.Interventions = .none
    ) -> [ContactGap: Int] {
        var counts: [ContactGap: Int] = [:]
        for item in computers {
            if let gap = contactGap(of: item, judging: judging, interventions: interventions) {
                counts[gap, default: 0] += 1
            }
        }
        return counts
    }

    /// The Macs enrolled but without the Jamf binary (`BinaryMissing`), in snapshot order.
    func binaryMissingComputers(
        _ computers: [[String: Any]], interventions: ManagementReport.Interventions = .none
    ) -> [[String: Any]] {
        computers.filter { interventions.facts(of: $0).binaryMissing }
    }

    /// One row of the intervention list: a Mac that is stale under the stale rule, shows a
    /// contact gap, or both; or one whose Jamf binary is missing, which is neither.
    struct InterventionMac {
        let item: [String: Any]
        /// The stale rule's age; nil only for a Mac the rule has no date for.
        let age: StaleAge?
        let isStale: Bool
        let gap: ContactGap?
        let contact: Date?
        var binaryMissing = false
        /// The management findings that list the Mac (`ManagementReport.interventionFindings`).
        var management: [ManagementHealth.Finding] = []

        /// The row's reason cell.
        var reason: String {
            if binaryMissing { return BinaryMissing.shortLabel }
            let parts = (gap.map { [$0.label] } ?? []) + management.map(\.title)
            return parts.isEmpty ? "—" : parts.joined(separator: "; ")
        }
    }

    /// The Macs with a reason first, so the row cap never hides the Macs the binary and
    /// contact-gap lines lead to: without the Jamf binary, then a contact gap (Jamf binary
    /// silent before inventory not updating, the longest silence first, stale or not), then
    /// the Macs a management finding lists (`interventions`), then the Macs that are only stale,
    /// oldest first. One row per Mac: of the rows of one Mac, the one that checked in last.
    func interventionMacs(
        _ computers: [[String: Any]], judging: JudgingDate,
        interventions: ManagementReport.Interventions = .none
    ) -> [InterventionMac] {
        let perMac = interventions.onePerMac(computers) {
            staleRuleAge(ComputerDates(item: $0), judging: judging)
        }
        let rows = perMac.compactMap { entry -> InterventionMac? in
            let item = entry.item
            let facts = interventions.facts(of: item)
            let age = staleRuleAge(
                facts.dates, checkInDays: facts.checkInDays, judging: judging)
            if facts.binaryMissing {
                return InterventionMac(
                    item: item, age: age, isStale: false, gap: nil,
                    contact: facts.dates.contact, binaryMissing: true)
            }
            let isStale = age.map(isStale) ?? false
            let gap = contactGap(of: item, judging: judging, interventions: interventions)
            let findings = entry.owner.flatMap { interventions.findings[$0] } ?? []
            guard isStale || gap != nil || !findings.isEmpty else { return nil }
            return InterventionMac(
                item: item, age: age, isStale: isStale, gap: gap,
                contact: facts.dates.contact, management: findings)
        }
        func rank(_ gap: ContactGap?) -> Int {
            gap.flatMap(ContactGap.allCases.firstIndex(of:)) ?? 0
        }
        let missing = rows.filter(\.binaryMissing)
        let gaps = rows.filter { $0.gap != nil }.sorted {
            rank($0.gap) != rank($1.gap)
                ? rank($0.gap) < rank($1.gap)
                : ($0.age ?? .days(0)) > ($1.age ?? .days(0))
        }
        func byAge(_ lhs: InterventionMac, _ rhs: InterventionMac) -> Bool {
            (lhs.age ?? .days(0)) > (rhs.age ?? .days(0))
        }
        let managed = rows.filter { $0.gap == nil && !$0.management.isEmpty }.sorted(by: byAge)
        let staleOnly = rows.filter { $0.isStale && $0.gap == nil && $0.management.isEmpty }
            .sorted(by: byAge)
        return missing + gaps + managed + staleOnly
    }

    /// The rows with each Mac once, the rows `interventionMacs` lists, for the counts that sit
    /// beside the list.
    func rowsOnePerMac(
        _ rows: [[String: Any]], interventions: ManagementReport.Interventions,
        judging: JudgingDate
    ) -> [[String: Any]] {
        interventions.onePerMac(rows) { staleRuleAge(ComputerDates(item: $0), judging: judging) }
            .map(\.item)
    }

    /// The Macs the "Needs attention" stale, contact-gap and Jamf-binary lines count: stale
    /// under the stale rule, with the oldest counted date's age and the primary user; the Macs
    /// MDM reaches whose Jamf binary or inventory lags, with their Last Contact and which gap;
    /// and the Macs enrolled without the Jamf binary (`BinaryMissing`). A Mac that is both
    /// stale and a gap has one row with both. Titled by the stale rule alone when no other
    /// reason applies.
    func buildInterventionList(
        computersInventory: [[String: Any]], judging: JudgingDate,
        interventions: ManagementReport.Interventions = .none
    ) -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let rule = config.staleRule
        guard !computersInventory.isEmpty else {
            return .omitted(Self.omission(
                "no computers snapshot", refused: CoreDashboard.computersKinds))
        }
        let macs = interventionMacs(
            computersInventory, judging: judging, interventions: interventions)
        guard !macs.isEmpty else {
            return .omitted(
                "no Mac has gone more than \(rule.days) days without a \(rule.basisPhrase)")
        }
        let tableRows = macs.map { mac -> [String] in
            [inventoryName(mac.item), inventorySerial(mac.item), inventoryUsername(mac.item),
             mac.age.map { $0.days.map(String.init) ?? "never" } ?? "—",
             mac.contact.map { CoreDashboard.dayText($0) } ?? "—", mac.reason]
        }
        let staleTitle = "Macs with no \(rule.basisPhrase) for more than \(rule.days) days"
        let plain = macs.allSatisfy {
            $0.gap == nil && !$0.binaryMissing && $0.management.isEmpty
        }
        let title = plain
            ? "\(staleTitle) (\(macs.count))" : "Macs to follow up (\(macs.count))"
        return .shown(f.block(
            id: "intervention-list", title: title,
            body: countedNote(judging) + interventionNote(macs, rule: rule) + f.renderCappedTable(
                headers: ["Computer", "Serial", "Primary User", "Days Since \(rule.basisHeading)",
                          "Last Contact", "Reason"],
                rows: tableRows, maxRows: f.maxInterventionRows, expanded: expandAll)))
    }

    /// The day the list's ages are counted to, as the workbook's subtitle names it.
    private func countedNote(_ judging: JudgingDate) -> String {
        let text = judging.isDated
            ? "Ages as of \(CoreDashboard.dayText(judging.day))."
            : "Collect date unknown, ages counted to the report's date."
        return "<p class=\"block-note\">\(HtmlSectionFormatters.escapeHTML(text))</p>\n"
    }

    /// The paragraph above the intervention list that splits its rows by reason; empty when
    /// every row is stale alone.
    private func interventionNote(_ macs: [InterventionMac], rule: StaleRule) -> String {
        let gaps = macs.filter { $0.gap != nil }.count
        let missing = macs.filter(\.binaryMissing).count
        let managed = macs.filter { !$0.management.isEmpty }.count
        guard gaps > 0 || missing > 0 || managed > 0 else { return "" }
        var parts = ["\(macs.filter(\.isStale).count) with no \(rule.basisPhrase) for more "
                     + "than \(rule.days) days"]
        if gaps > 0 { parts.append("\(gaps) with a contact gap") }
        if missing > 0 { parts.append("\(missing) enrolled without the Jamf binary") }
        if managed > 0 { parts.append("\(managed) with a management finding") }
        var text = parts.joined(separator: ", ") + "."
        if gaps > 0 { text += " A Mac that is both has one row." }
        if managed > 0 { text += " A Mac with several reasons has one row." }
        if missing > 0 {
            text += " Macs without the binary are not counted as stale. The fleet totals and "
                + "percentages in this report come from Jamf's own summaries and may still "
                + "include them."
        }
        return "\n<p class=\"block-note\">" + HtmlSectionFormatters.escapeHTML(text) + "</p>"
    }

    // MARK: - patchQueue

    /// A patch title's share of devices on its latest version: `on_latest` over `total`, since a
    /// row's rounded `compliance_pct` ("50%") can sit on the wrong side of a threshold; that
    /// text is the fallback when the counts do not read. Nil when neither does, and for a
    /// title with no devices, so it is not a 0%.
    func patchTitlePct(_ item: [String: Any]) -> Double? {
        if let total = asInt(item["total"]) {
            guard total > 0 else { return nil }
            if let onLatest = asInt(item["on_latest"]) {
                return Double(onLatest) / Double(total) * 100
            }
        }
        guard let text = item["compliance_pct"] as? String else { return nil }
        return Double(text.trimmingCharacters(in: CharacterSet(charactersIn: "% ")))
    }

    /// Patch titles with devices on another version, largest gap first.
    func buildPatchQueue(patchStatus: [[String: Any]]) -> HtmlBlock {
        guard !patchStatus.isEmpty else {
            return .omitted(Self.omission("no patch-status snapshot", refused: ["patch-status"]))
        }
        // A row without `on_other` is not behind; the Patching summary reads it the same way.
        let pending = patchStatus.filter { (asInt($0["on_other"]) ?? 0) > 0 }
            .sorted { (asInt($0["on_other"]) ?? 0) > (asInt($1["on_other"]) ?? 0) }
        guard !pending.isEmpty else {
            // A title with no measured share is not known to be on its latest version.
            let measured = patchStatus.filter { patchTitlePct($0) != nil }.count
            if measured == 0 { return .omitted("no patch title has a measured share") }
            return .omitted(measured == patchStatus.count
                ? "every tracked patch title is on its latest version"
                : "every measured patch title is on its latest version")
        }
        let tableRows = pending.map { item -> [String] in
            [item["title"] as? String ?? "", item["latest"] as? String ?? "—",
             "\(asInt(item["on_other"]) ?? 0)", asInt(item["total"]).map(String.init) ?? "\u{2014}",
             item["compliance_pct"] as? String ?? "—"]
        }
        return .shown(HtmlSectionFormatters.block(
            id: "patch-queue",
            title: "Patch titles behind (\(pending.count))",
            body: HtmlSectionFormatters.renderCappedTable(
                headers: ["Title", "Latest Version", "Behind", "Total", "Compliance"],
                rows: tableRows, expanded: expandAll)))
    }

    // MARK: - patchVersionHistory

    /// The fleet figure for the last 90 days, then the windows that reached 90% in the period,
    /// slowest first. A missing or unreadable release-dates file is named, never shown as
    /// counts; the section is left out only when the file was read and no window reached 90%.
    func buildPatchVersionHistory(
        _ versions: [VersionVelocity], dates: VersionDatesRead, now: Date
    ) -> HtmlBlock {
        guard !versions.isEmpty else {
            return .omitted(Self.omission("no patch-status history", refused: ["patch-status"]))
        }
        let summary = PatchVelocityBuilder.summary(versions, now: now)
        var note = ""
        switch dates {
        case .absent:
            note = "Release dates not read: the patch definitions have not been collected yet."
        case .unreadable: note = "Release dates could not be read."
        case .rows:
            guard summary.crossed + summary.noReleaseDate > 0 else {
                return .omitted("no version window reached 90% in the last 90 days")
            }
        }
        // The summary's own period, so the list and the figure above it count the same windows.
        let since = summary.since ?? now
        let slow = versions.flatMap { version in
            version.windows.compactMap { window -> (VersionVelocity, Int)? in
                guard window.outcome == .crossed, let days = window.daysTo90,
                      let crossed = window.crossedAt90, crossed >= since, crossed <= now
                else { return nil }
                return (version, days)
            }
        }
        .sorted { $0.1 > $1.1 }
        let lines = ([note].filter { !$0.isEmpty } + CoreDashboard.fleetVersionLines(summary))
            .map { "<p>\(HtmlSectionFormatters.escapeHTML($0))</p>" }
            .joined()
        // The house capped table shows ten, then "Show all"; a PDF (`expandAll`) prints all.
        let table = slow.isEmpty ? "" : "<h3>Slowest to 90% in the last 90 days "
            + "(\(slow.count))</h3>"
            + HtmlSectionFormatters.renderCappedTable(
                headers: ["Title", "Version", "Days to 90%"],
                rows: slow.map { [$0.0.title, $0.0.version, "\($0.1)"] }, expanded: expandAll)
        return .shown(HtmlSectionFormatters.block(
            id: "patch-version-history", title: "Patch version history", body: lines + table))
    }

    // MARK: - auditEvidence

    /// Audit findings grouped by severity. A finding is `{name, category, severity, affected,
    /// recommendation}` from `pro audit`; the older `check`, `policy` and `detail` spellings
    /// still read.
    func buildAuditEvidence(
        auditFindings: [[String: Any]], platformNotRead: Bool = false,
        platformStamp: AuditRows.PlatformStamp? = nil, auditNotRead: Bool = false,
        platformOnly: Bool = false
    ) -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        guard !auditFindings.isEmpty else {
            var why = [auditNotRead
                ? "the audit snapshot was not read" : "no audit findings in the snapshot"]
            if platformNotRead { why.append("the Platform API checks were not read") }
            return .omitted(why.joined(separator: "; "))
        }

        // Group by severity, preserving severity display order
        let severityOrder = ["critical", "high", "error", "medium", "moderate",
                             "warning", "warn", "info", "low"]
        var grouped: [String: [[String: Any]]] = [:]
        for finding in auditFindings {
            let sev = (finding["severity"] as? String ?? "unknown").lowercased()
            grouped[sev, default: []].append(finding)
        }

        var parts: [String] = []
        let orderedKeys = severityOrder.filter { grouped[$0] != nil }
            + grouped.keys.filter { !severityOrder.contains($0) }.sorted()

        for sev in orderedKeys {
            guard let items = grouped[sev], !items.isEmpty else { continue }
            let pill = f.renderSeverityPill(sev)

            // Collect invisible device anchors for every unique device named in findings.
            var seenDeviceSlugs: Set<String> = []
            var deviceAnchors = ""
            for item in items {
                let device = item["device"] as? String
                    ?? item["computer_name"] as? String ?? ""
                guard !device.isEmpty else { continue }
                let slug = deviceAnchorSlug(device)
                if seenDeviceSlugs.insert(slug).inserted {
                    deviceAnchors += "<div class=\"device-anchor\" " +
                        "id=\"audit-dev-\(f.escapeHTML(slug))\"></div>\n"
                }
            }

            let showsAffected = items.contains { $0["affected"] != nil }
            let tableRows = items.map { item -> [String] in
                let check = item["check"] as? String
                    ?? item["rule_id"] as? String
                    ?? AuditFinding.label(forAuditName: item["name"] as? String ?? "")
                let detail = item["detail"] as? String
                    ?? item["message"] as? String ?? item["recommendation"] as? String ?? ""
                let resource = item["policy"] as? String
                    ?? item["resource"] as? String ?? item["category"] as? String ?? ""
                let row = [check, resource, detail]
                return showsAffected ? row + [item["affected"].map { "\($0)" } ?? ""] : row
            }
            let headers = ["Check", "Policy / Resource", "Detail"]
                + (showsAffected ? ["Affected"] : [])
            parts.append("""
            <div class="audit-severity-group">
              \(deviceAnchors)<h4>\(pill) \(f.escapeHTML(sev.capitalized)) (\(items.count))</h4>
              \(f.renderCappedTable(headers: headers, rows: tableRows, expanded: expandAll))
            </div>
            """)
        }

        if platformNotRead {
            parts.insert("<p class=\"note\">\(f.escapeHTML(AuditRows.platformNotReadNote))</p>", at: 0)
        }
        if auditNotRead {
            parts.insert("<p class=\"note\">\(f.escapeHTML(AuditRows.auditNotReadNote))</p>", at: 0)
        }
        if platformOnly {
            parts.insert("<p class=\"note\">\(f.escapeHTML(AuditRows.auditInDashboardNote))</p>", at: 0)
        }
        if let platformStamp {
            parts.insert("<p class=\"note\">\(f.escapeHTML(platformStamp.note))</p>", at: 0)
        }
        return .shown(f.block(
            id: "audit-evidence",
            title: "\(platformOnly ? "Platform API checks" : "Audit findings") (\(auditFindings.count))",
            body: parts.joined(separator: "\n")))
    }

    // MARK: - exceptionList

    /// Compliance exceptions from `config.yaml`'s `exceptions:` list. Omitted when none are
    /// configured: custom EAs are not exceptions, and an older build listed them here.
    func buildExceptionList() -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let exceptions = config.exceptions ?? []
        guard !exceptions.isEmpty else {
            return .omitted("not configured: no exceptions: block in config.yaml")
        }
        let framework = config.compliance?.displayFramework ?? "Not configured"

        let today = Calendar.current.startOfDay(for: now)

        let tableRows: [String] = exceptions.map { ex -> String in
            let isExpired = ex.expiryDay().map { $0 < today } ?? false
            let typed = f.escapeHTML(ex.expiresDate ?? "")

            let expiresCell: String
            if ex.hasUnreadExpiry {
                expiresCell = "<td><span class=\"sev-pill sev-error\">Not valid</span> \(typed)</td>"
            } else if isExpired {
                expiresCell = "<td><span class=\"sev-pill sev-error\">Expired</span></td>"
            } else {
                expiresCell = "<td>\(typed.isEmpty ? "—" : typed)</td>"
            }

            let notInForce = isExpired || ex.hasUnreadExpiry
            let rowClass = notInForce ? " class=\"exception-expired\"" : ""
            return """
            <tr\(rowClass)>
              <td>\(f.escapeHTML(f.isBlank(ex.id) ? "\u{2014}" : ex.id))</td>
              <td>\(f.escapeHTML(f.isBlank(ex.description) ? "\u{2014}" : ex.description))</td>
              <td>\(f.escapeHTML(f.isBlank(ex.signedOffBy) ? "\u{2014}" : ex.signedOffBy))</td>
              <td>\(f.escapeHTML(f.isBlank(ex.signedOffDate) ? "\u{2014}" : ex.signedOffDate))</td>
              \(expiresCell)
              <td>\(ex.linkedFinding.map { f.escapeHTML($0) } ?? "—")</td>
            </tr>
            """
        }

        let headers = ["ID", "Description", "Signed off by", "Signed off", "Expires",
                       "Linked finding"]
        return .shown(f.block(
            id: "exception-list",
            title: "Exceptions — \(framework) (\(exceptions.count))",
            body: f.renderCappedRows(headers: headers, rowHTML: tableRows, expanded: expandAll)))
    }

    // MARK: - purchaseCohorts

    /// Macs grouped by the year of their PO date, as bars. Jamf Pro holds a PO date only where
    /// the organization entered one, so the title says how much of the inventory the bars cover.
    func buildPurchaseCohorts(computersInventory: [[String: Any]]) -> HtmlBlock {
        let dates = computersInventory.map { inventoryPurchaseDate($0) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !dates.isEmpty else {
            return .omitted(Self.omission(
                "no PO dates in the inventory", refused: CoreDashboard.computersKinds))
        }

        var byYear: [String: Int] = [:]
        for raw in dates {
            let year = String(raw.prefix(4))
            guard !year.isEmpty, year.allSatisfy(\.isNumber) else { continue }
            byYear[year, default: 0] += 1
        }
        guard !byYear.isEmpty else { return .omitted("no PO date with a readable year") }

        let rows = byYear.keys.sorted().map { (label: $0, count: byYear[$0] ?? 0) }
        let dated = byYear.values.reduce(0, +)
        return .shown(HtmlSectionFormatters.block(
            id: "purchase-cohorts",
            title: "Purchase cohorts (\(dated) of \(computersInventory.count) Macs with a PO date)",
            body: HtmlSectionFormatters.renderBars(rows, expanded: expandAll)))
    }

    // MARK: - buildingBreakdown

    /// Macs per building, as bars.
    func buildBuildingBreakdown(computersInventory: [[String: Any]]) -> HtmlBlock {
        buildGroupBreakdown(
            computersInventory: computersInventory, sectionID: "building-breakdown",
            title: "Buildings", kind: "buildings", value: inventoryBuilding)
    }

    // MARK: - departmentBreakdown

    /// Macs per department, as bars.
    func buildDepartmentBreakdown(computersInventory: [[String: Any]]) -> HtmlBlock {
        buildGroupBreakdown(
            computersInventory: computersInventory, sectionID: "department-breakdown",
            title: "Departments", kind: "departments", value: inventoryDepartment)
    }

    /// Shared bars for building / department, largest first. Omitted when no Mac is assigned
    /// to any: a single "(unassigned)" bar says nothing. Rows that name none because the `kind`
    /// list that names them was refused say it was not read, not that every Mac is unassigned.
    private func buildGroupBreakdown(
        computersInventory: [[String: Any]],
        sectionID: String,
        title: String,
        kind: String,
        value: ([String: Any]) -> String
    ) -> HtmlBlock {
        guard !computersInventory.isEmpty else {
            return .omitted(Self.omission(
                "no computers snapshot", refused: CoreDashboard.computersKinds))
        }
        var counts: [String: Int] = [:]
        for item in computersInventory {
            let name = value(item)
            counts[name == "—" || name.isEmpty ? "(unassigned)" : name, default: 0] += 1
        }
        guard counts.keys.contains(where: { $0 != "(unassigned)" }) else {
            return .omitted(Self.omission("every Mac is unassigned", refused: [kind]))
        }
        let sorted = counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { (label: $0.key, count: $0.value) }
        return .shown(HtmlSectionFormatters.block(
            id: sectionID, title: "\(title) (\(sorted.count))",
            body: HtmlSectionFormatters.renderBars(sorted, expanded: expandAll)))
    }

    // MARK: - protectAlerts

    /// Open Protect alerts (not Resolved or AutoResolved) grouped by severity, capped by
    /// `html.section_limits.protect_alerts` (default 25, bounded [1, 200]). Reads jamf-cli's
    /// flattened alert rows from the `protect-alerts` kind directory `ReportEngine.protectCollect`
    /// writes.
    func buildProtectAlerts(protectDataDir: URL?, read: ProtectAlertsRead? = nil) -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let cap = config.html?.sectionLimits?.resolvedProtectAlerts ?? 25

        guard let dir = protectDataDir else {
            return .omitted("not configured: protect.enabled is off in config.yaml")
        }
        let alerts: [[String: Any]]
        switch read ?? readProtectAlerts(dataDir: dir,
                                         reading: newestProtectAlerts(dataDir: dir)) {
        case .notCollected: return .omitted("no protect-alerts snapshot collected")
        case .unreadable: return .omitted("the newest protect-alerts file could not be read")
        case .rows(let rows): alerts = rows
        }
        guard !alerts.isEmpty else { return .omitted("no Protect alerts in the snapshot") }
        let open = alerts.filter { ProtectAlertRow.isOpen(status: $0["status"] as? String) }
        let closed = alerts.count - open.count
        guard !open.isEmpty else {
            return .omitted("no open Protect alerts (\(closed) Resolved or AutoResolved)")
        }

        var bySeverity: [String: [[String: Any]]] = [:]
        for alert in open {
            let sev = (alert["severity"] as? String ?? "unknown").lowercased()
            bySeverity[sev, default: []].append(alert)
        }

        // Protect's severity enum: High, Medium, Low, Informational (no Critical).
        let severityOrder = ["high", "medium", "low", "informational"]
        let orderedKeys = severityOrder.filter { bySeverity[$0] != nil }
            + bySeverity.keys.filter { !severityOrder.contains($0) }.sorted()

        var parts: [String] = []
        var totalShown = 0
        for sev in orderedKeys {
            guard let sevAlerts = bySeverity[sev], !sevAlerts.isEmpty else { continue }
            let take = max(0, min(sevAlerts.count, cap - totalShown))
            guard take > 0 else { continue }

            let alertRows = sevAlerts.prefix(take).map { alert -> String in
                // jamf-cli's flattened row: `computer` is the host name (string,
                // absent when the alert has no computer); `eventType` names the
                // alert, falling back to the comma-joined `analytics` list.
                let rawDevice = alert["computer"] as? String ?? ""
                let eventType = alert["eventType"] as? String ?? ""
                let description = !eventType.isEmpty
                    ? eventType
                    : ((alert["analytics"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                let date = (alert["created"] as? String).map { raw in
                    ISO8601Time.parse(raw).map(ServerHealth.day) ?? String(raw.prefix(10))
                } ?? "—"
                let status = (alert["status"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "—"

                // Wrap device cell in a link to its audit-evidence anchor when known.
                let deviceCell: String
                if rawDevice.isEmpty {
                    deviceCell = "<td>—</td>"
                } else {
                    let slug = deviceAnchorSlug(rawDevice)
                    deviceCell = "<td><a href=\"#audit-dev-\(f.escapeHTML(slug))\" " +
                        "class=\"device-link\">\(f.escapeHTML(rawDevice))</a></td>"
                }
                return "<tr>\(deviceCell)" +
                    "<td>\(f.escapeHTML(description))</td>" +
                    "<td>\(f.escapeHTML(date))</td><td>\(f.escapeHTML(status))</td></tr>"
            }
            totalShown += take
            parts.append("""
            <div class="audit-severity-group">
              <h4>\(f.renderSeverityPill(sev)) (\(sevAlerts.count))</h4>
              \(f.renderCappedRows(
                  headers: ["Computer", "Alert", "Date", "Status"], rowHTML: Array(alertRows),
                  expanded: expandAll))
            </div>
            """)
        }

        return .shown(f.block(
            id: "protect-alerts",
            title: "Open Protect alerts (showing \(totalShown) of \(open.count))"
                + (closed > 0 ? "; \(closed) Resolved or AutoResolved not listed" : ""),
            body: parts.joined(separator: "\n")))
    }

    // MARK: - protectAgents

    /// Signatures behind, agent behind the installer and disconnected over a day, each with the
    /// baseline it was measured against or why it was not evaluated (`ProtectAgentHealth`).
    func buildProtectAgents(_ input: ProtectAgentsInput) -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let health: ProtectAgentHealth
        switch input {
        case .notConfigured:
            return .omitted("not configured: protect.enabled is off in config.yaml")
        case .notCollected: return .omitted("no protect-computers snapshot collected")
        case .unreadable: return .omitted("the newest protect-computers file could not be read")
        case .noComputers: return .omitted("no Protect computers in the snapshot")
        case .health(let value): health = value
        }
        let rows = health.reportRows.map { line in
            "<tr><td>\(f.escapeHTML(line.finding))</td><td>\(f.escapeHTML(line.value))</td>"
                + "<td>\(f.escapeHTML(f.isBlank(line.detail) ? "\u{2014}" : line.detail))</td></tr>"
        }
        let notes = health.reportNotesWithHeldBack
            .map { "<p class=\"block-note\">\(f.escapeHTML($0))</p>" }
        return .shown(f.block(
            id: "protect-agents", title: "Protect agents",
            body: f.renderCappedRows(
                headers: ["Finding", "Macs", "Compared with / why not evaluated"],
                rowHTML: rows, expanded: true) + "\n" + notes.joined(separator: "\n")))
    }

    // MARK: - agentHealth

    /// Per-security-agent (CrowdStrike, etc.) installed/missing/unknown counts from the
    /// `ea-results` snapshot, through `SecurityAgentCoverage` like the Overview card and the
    /// daily summary's EDR figure. Coverage is over `fleet` Macs, so a Mac with no value
    /// counts as unknown; `fleet` falls back to the Macs ea-results knows when it is 0.
    func buildAgentHealth(eaRows: [EAResultRow]?, fleet: Int) -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let agents = config.securityAgents ?? []
        guard !agents.isEmpty else {
            return .omitted("not configured: no security_agents in config.yaml")
        }
        guard let eaRows, !eaRows.isEmpty else {
            return .omitted(BoundedFile.refusalSentence(forAnyOf: ["ea-results"])
                ?? "no extension attribute results in the snapshot")
        }

        let coverage = SecurityAgentCoverage.compute(rows: eaRows, agents: agents)
        guard coverage.contains(where: { $0.reporting > 0 }) else {
            return .omitted("no Mac reports the extension attribute of any configured agent ("
                + coverage.map(\.column).joined(separator: ", ") + ")")
        }
        let total = fleet > 0 ? fleet : MSCPComplianceService.allDistinctDeviceIds(in: eaRows).count
        var tableRows: [[String]] = []
        var barCards: [HtmlSectionFormatters.SectionCard] = []
        for agent in coverage {
            // An agent no Mac reports (a column that matches no EA) has no coverage to state.
            let pct = agent.reporting > 0
                ? SecurityAgentCoverage.percent(installed: agent.installed, fleet: total) : nil
            tableRows.append([
                agent.name,
                "\(agent.installed)",
                "\(max(agent.reporting - agent.installed, 0))",
                "\(max(total - agent.reporting, 0))",
                config.percentFormat.text(pct),
            ])
            barCards.append(HtmlSectionFormatters.SectionCard(
                name: agent.name,
                value: pct.map { PercentFormat.whole.text($0) } ?? "\u{2014}",
                sublabel: agent.reporting > 0
                    ? "\(agent.installed) of \(total) installed"
                    : "no Mac reports \(agent.column)"
            ))
        }
        let cutOff = BoundedFile.partialSentence(kind: "ea-results").map { sentence in
            let shown = sentence.prefix(1).uppercased() + sentence.dropFirst()
            return "<p class=\"note\">" + f.escapeHTML(shown) + ".</p>"
        } ?? ""
        return .shown(f.block(id: "agent-health", title: "Security agent health", body: """
            \(cutOff)
            \(f.renderCardGrid(cards: barCards))
            \(f.renderTable(
                headers: ["Agent", "Installed", "Missing", "Unknown", "Coverage"],
                rows: tableRows
            ))
            \(agentGapTable(SecurityAgentCoverage.missing(
                rows: eaRows,
                agents: agents.filter { agent in
                    coverage.contains { $0.name == agent.name && $0.reporting > 0 }
                })))
            """))
    }

    /// The Macs the "Security agents are not on every Mac" line counts: one row per Mac and
    /// agent without a connected value, as the extension attribute results name them. A row
    /// with no serial or computer ID is marked "name only", since a name can repeat.
    private func agentGapTable(_ macs: [SecurityAgentCoverage.MissingMac]) -> String {
        let f = HtmlSectionFormatters.self
        guard !macs.isEmpty else { return "" }
        let rows = macs.map { mac -> [String] in
            let identity = mac.serial.isEmpty
                ? (mac.computerId.isEmpty ? "name only" : "ID \(mac.computerId)") : mac.serial
            return [mac.device.isEmpty ? "—" : mac.device, identity, mac.agent,
                    mac.value ?? "no value"]
        }
        var note = "\(f.plural(macs.count, "Mac")) without a connected agent, from the "
            + "extension attribute results."
        if macs.contains(where: \.nameOnly) {
            note += " A row marked name only carries no serial or ID; it is listed as reported."
        }
        return "<p class=\"block-note\">\(f.escapeHTML(note))</p>\n" + f.renderCappedTable(
            headers: ["Computer", "Serial", "Agent", "Value seen"], rows: rows,
            maxRows: f.maxAgentGapRows, expanded: expandAll)
    }

    // MARK: - Protect helpers

    /// The newest `protect-alerts` file, for `readProtectAlerts`.
    func newestProtectAlerts(dataDir: URL) -> URL? {
        CoreDashboard.newestSnapshot(names: ["protect-alerts"], dataDir: dataDir)
    }

    /// The caller's pick, read once; nil means it found none, and it is not picked again.
    func readProtectAlerts(dataDir: URL, reading picked: URL?) -> ProtectAlertsRead {
        guard let picked else {
            // No file at all, as against a folder or file that was refused.
            return BoundedFile.refusalSentence(forAnyOf: ["protect-alerts"]) == nil
                ? .notCollected : .unreadable
        }
        return loadProtectJSON(kind: "protect-alerts", dataDir: dataDir, reading: picked)
            .map(ProtectAlertsRead.rows) ?? .unreadable
    }

    /// Load JSON for a Protect kind (e.g. `protect-alerts`) from the file `newest`, which the
    /// caller picked. Nil when it cannot be read or parsed.
    func loadProtectJSON(
        kind: String, dataDir: URL, reading newest: URL
    ) -> [[String: Any]]? {
        guard let data = BoundedFile.readNewestSnapshotLogged(
            newest, kind: [kind], inside: dataDir) else { return nil }
        guard let result = (try? JSONSerialization.jsonObject(
            with: data, options: .fragmentsAllowed)).flatMap(ReportEngine.recordRows(of:)) else {
            AppLogger.platform.debug(
                "loadProtectJSON: JSON parse failed for '\(newest.path, privacy: .private)'"
            )
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
            return nil
        }
        AttentionLog.noteReadable([kind])
        return result
    }

    // MARK: - cleanupAnalysis

    /// Jamf instance hygiene: disabled policies, unscoped policies/profiles,
    /// unused packages, and unused scripts.
    ///
    /// Requires per-policy detail fields (`general.enabled`, `scope.*`,
    /// `package_configuration.packages`, `scripts`) that are only present when
    /// jamf-cli collects individual policy detail records. The flat
    /// `classic-policies` list snapshot (id + name only) cannot satisfy these
    /// requirements, so the section is left out with that reason instead of reporting
    /// "none found". It is also left out when the detail is present and nothing needs
    /// cleaning up.
    func buildCleanupAnalysis(
        classicPolicies: [[String: Any]],
        classicProfiles: [[String: Any]],
        packages: [[String: Any]],
        scripts: [[String: Any]]
    ) -> HtmlBlock {
        let f = HtmlSectionFormatters.self

        // Detect whether any record carries the per-policy detail fields needed.
        let hasDetailFields = classicPolicies.contains { policy in
            policy["general"] != nil || policy["scope"] != nil
                || policy["package_configuration"] != nil
                || policy["scripts"] != nil
        }
        let hasProfileDetailFields = classicProfiles.contains { profile in
            profile["general"] != nil || profile["scope"] != nil
        }

        // When no detail is present the section must say so honestly.
        guard hasDetailFields || hasProfileDetailFields else {
            return .omitted(classicPolicies.isEmpty
                ? Self.omission(
                    "no classic-policies snapshot", refused: ["policies", "classic-policies"])
                : "the classic-policies snapshot lists id and name only; the per-policy detail "
                    + "this analysis needs is not in it")
        }

        let disabled = cleanupDisabledPolicies(classicPolicies)
        let unscopedPolicies = cleanupUnscopedPolicies(classicPolicies)
        let unscopedProfiles = cleanupUnscopedProfiles(classicProfiles)
        let unusedPackages = cleanupUnusedPackages(packages, policies: classicPolicies)
        let unusedScripts = cleanupUnusedScripts(scripts, policies: classicPolicies)

        // Each category gets its own presence flag so a pane never renders
        // "None found — good!" when its specific detail type is absent, even
        // when other detail types are present on the same policy records.
        let hasPolicyGeneralDetail = classicPolicies.contains { $0["general"] != nil }
        // A refused packages or scripts list is not an empty one: "None found" would be a count.
        let packagesRefused = BoundedFile.refusalSentence(forAnyOf: ["packages"])
        let scriptsRefused = BoundedFile.refusalSentence(forAnyOf: ["scripts"])
        let hasPackageDetail = packagesRefused == nil
            && classicPolicies.contains { $0["package_configuration"] != nil }
        let hasScriptDetail = scriptsRefused == nil
            && classicPolicies.contains { $0["scripts"] != nil }

        let categories: [(String, String, [String], Bool)] = [
            ("Disabled Policies",  "disabled-policies",   disabled,         hasPolicyGeneralDetail),
            ("Unscoped Policies",  "unscoped-policies",   unscopedPolicies, hasPolicyGeneralDetail),
            ("Unscoped Profiles",  "unscoped-profiles",   unscopedProfiles, hasProfileDetailFields),
            ("Unused Packages",    "unused-packages",     unusedPackages,   hasPackageDetail),
            ("Unused Scripts",     "unused-scripts",      unusedScripts,    hasScriptDetail),
        ]
        // "Nothing to clean up" counts the packages and scripts lists; a refused one was not counted.
        guard categories.contains(where: { $0.3 && !$0.2.isEmpty }) else {
            return .omitted(Self.omission(
                "nothing to clean up: no disabled or unscoped policies, unscoped "
                    + "profiles, or unused packages or scripts",
                refused: ["packages", "scripts"]))
        }

        let tabs = categories.enumerated().map { idx, tuple -> String in
            let (label, tabID, items, hasData) = tuple
            let badge = hasData ? "\(items.count)" : "?"
            let activeAttr = idx == 0 ? " active" : ""
            return """
            <button type="button"
              class="cleanup-tab\(activeAttr)"
              id="ctab-\(f.escapeHTML(tabID))"
              role="tab"
              aria-controls="cpane-\(f.escapeHTML(tabID))"
              aria-selected="\(idx == 0 ? "true" : "false")"
              data-target="cpane-\(f.escapeHTML(tabID))">
              \(f.escapeHTML(label))
              <span class="cleanup-badge">\(f.escapeHTML(badge))</span>
            </button>
            """
        }.joined(separator: "\n")

        let panes = categories.enumerated().map { idx, tuple -> String in
            let (label, tabID, items, hasData) = tuple
            let activeAttr = idx == 0 ? " active" : ""
            let printed = "\(label) (\(hasData ? "\(items.count)" : "?"))"
            let body: String
            if !hasData {
                body = f.emptyState(
                    (tabID == "unused-packages" ? packagesRefused : nil)
                        ?? (tabID == "unused-scripts" ? scriptsRefused : nil)
                        ?? "Per-policy/profile detail not present in this snapshot."
                )
            } else if items.isEmpty {
                body = "<p class=\"cleanup-ok\">None found — good!</p>"
            } else {
                body = f.renderCappedList(items: items, expanded: expandAll)
            }
            return """
            <div class="cleanup-pane\(activeAttr)"
              id="cpane-\(f.escapeHTML(tabID))"
              role="tabpanel"
              aria-labelledby="ctab-\(f.escapeHTML(tabID))"
              data-label="\(f.escapeHTML(printed))"
              tabindex="0">
              \(body)
            </div>
            """
        }.joined(separator: "\n")

        let policiesWithDetail = classicPolicies.filter { $0["general"] != nil }.count
        let profilesWithDetail = classicProfiles.filter { $0["general"] != nil }.count
        let detailNote = policiesWithDetail > 0 || profilesWithDetail > 0
            ? "Based on \(policiesWithDetail) "
                + "polic\(policiesWithDetail == 1 ? "y" : "ies") and "
                + "\(profilesWithDetail) profile\(profilesWithDetail == 1 ? "" : "s") "
                + "with cached detail."
            : ""

        return .shown(f.block(id: "cleanup-analysis", title: "Cleanup analysis", body: """
            \(detailNote.isEmpty ? "" : "<p class=\"cleanup-note\">\(f.escapeHTML(detailNote))</p>")
            <div class="cleanup-tabs" role="tablist" aria-label="Cleanup categories">
              \(tabs)
            </div>
            \(panes)
            """))
    }

    // MARK: Cleanup helpers — field-presence aware

    /// Names of disabled policies (requires `general.enabled` field).
    func cleanupDisabledPolicies(_ policies: [[String: Any]]) -> [String] {
        policies.compactMap { policy -> String? in
            guard let general = policy["general"] as? [String: Any] else { return nil }
            guard general["enabled"] as? Bool == false else { return nil }
            return general["name"] as? String ?? policy["name"] as? String
        }.sorted()
    }

    /// Names of enabled policies with no scope targets (requires `general` + `scope`).
    func cleanupUnscopedPolicies(_ policies: [[String: Any]]) -> [String] {
        policies.compactMap { policy -> String? in
            guard let general = policy["general"] as? [String: Any] else { return nil }
            // Skip disabled policies — they are reported separately.
            if general["enabled"] as? Bool == false { return nil }
            guard let scope = policy["scope"] as? [String: Any] else { return nil }
            // "All Computers" scoped policies are not unscoped.
            if scope["all_computers"] as? Bool == true { return nil }
            let computers = (scope["computers"] as? [[String: Any]])?.isEmpty != false
            let groups = (scope["computer_groups"] as? [[String: Any]])?.isEmpty != false
            let buildings = (scope["buildings"] as? [[String: Any]])?.isEmpty != false
            let departments = (scope["departments"] as? [[String: Any]])?.isEmpty != false
            guard computers && groups && buildings && departments else { return nil }
            return general["name"] as? String ?? policy["name"] as? String
        }.sorted()
    }

    /// Names of macOS config profiles with no scope targets (requires `general` + `scope`).
    func cleanupUnscopedProfiles(_ profiles: [[String: Any]]) -> [String] {
        profiles.compactMap { profile -> String? in
            guard let scope = profile["scope"] as? [String: Any] else { return nil }
            if scope["all_computers"] as? Bool == true { return nil }
            let computers = (scope["computers"] as? [[String: Any]])?.isEmpty != false
            let groups = (scope["computer_groups"] as? [[String: Any]])?.isEmpty != false
            let buildings = (scope["buildings"] as? [[String: Any]])?.isEmpty != false
            let departments = (scope["departments"] as? [[String: Any]])?.isEmpty != false
            guard computers && groups && buildings && departments else { return nil }
            let general = profile["general"] as? [String: Any]
            return general?["name"] as? String ?? profile["name"] as? String
        }.sorted()
    }

    /// Package names not referenced in any policy's `package_configuration`.
    ///
    /// Returns an empty array when no policy carries `package_configuration` data — this
    /// prevents falsely reporting every package as unused when detail is absent.
    func cleanupUnusedPackages(
        _ packages: [[String: Any]],
        policies: [[String: Any]]
    ) -> [String] {
        let referencedIDs: Set<String> = {
            var ids: Set<String> = []
            for policy in policies {
                guard let pkgCfg = policy["package_configuration"] as? [String: Any],
                      let pkgs = pkgCfg["packages"] as? [[String: Any]] else { continue }
                for pkg in pkgs {
                    let idStr = pkg["id"].map { "\($0)" } ?? ""
                    if !idStr.isEmpty { ids.insert(idStr) }
                }
            }
            return ids
        }()
        // When no policy carries package_configuration, we have no evidence to
        // determine which packages are unused — return empty rather than all.
        let hasPackageDetail = policies.contains { $0["package_configuration"] != nil }
        guard hasPackageDetail else { return [] }
        return packages.compactMap { pkg -> String? in
            let idStr = pkg["id"].map { "\($0)" } ?? ""
            let name = pkg["packageName"] as? String ?? pkg["name"] as? String ?? ""
            guard !idStr.isEmpty, !name.isEmpty, !referencedIDs.contains(idStr) else {
                return nil
            }
            return name
        }.sorted()
    }

    /// Script names not referenced in any policy's `scripts` list.
    ///
    /// Returns an empty array when no policy carries script reference data — this
    /// prevents falsely reporting every script as unused when detail is absent.
    func cleanupUnusedScripts(
        _ scripts: [[String: Any]],
        policies: [[String: Any]]
    ) -> [String] {
        let referencedIDs: Set<String> = {
            var ids: Set<String> = []
            for policy in policies {
                guard let scriptsList = policy["scripts"] as? [[String: Any]] else { continue }
                for scr in scriptsList {
                    let idStr = scr["id"].map { "\($0)" } ?? ""
                    if !idStr.isEmpty { ids.insert(idStr) }
                }
            }
            return ids
        }()
        let hasScriptDetail = policies.contains { $0["scripts"] != nil }
        guard hasScriptDetail else { return [] }
        return scripts.compactMap { scr -> String? in
            let idStr = scr["id"].map { "\($0)" } ?? ""
            let name = scr["name"] as? String ?? ""
            guard !idStr.isEmpty, !name.isEmpty, !referencedIDs.contains(idStr) else {
                return nil
            }
            return name
        }.sorted()
    }

    // MARK: - timeline

    /// OS adoption and security metric trends from workspace `summary_*.json` snapshots.
    ///
    /// Reads from `<dataDir>/../snapshots/summaries/summary_*.json` — the same
    /// directory `TrendStore` reads. The plotted values are read here; each file is also
    /// decoded as a full summary, only so `TrendStore`'s calculator can say where a figure's
    /// definition changed. Plots available scalar series: FileVault %, SIP %, and
    /// compliance %. The chart is visible; the daily values sit in a nested block of their
    /// own, since a year of days is a table nobody scrolls.
    ///
    /// Note: Python's `_render_timeline_section` renders per-OS-version lines from a
    /// `{ts, versions:[{v,c}]}` history file. Summary snapshots carry only aggregate
    /// scalars (no per-version counts), so per-version trend lines cannot be reproduced
    /// from this data source; scalar metric trends are rendered instead.
    func buildTimelineSection() -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let (summaries, skipped) = loadSummarySnapshots()
        guard !summaries.isEmpty else { return .omitted("no daily summaries yet") }
        let skippedNote = skipped > 0
            ? "<p class=\"timeline-warn\">\(skipped) snapshot file\(skipped == 1 ? "" : "s") "
                + "could not be parsed.</p>"
            : ""

        // One snapshot a day, as the chart draws it, so the table's marker is the chart's break.
        let drawn = HtmlSectionFormatters.newestPerDay(summaries) { String($0.date.prefix(10)) }
        let breaks = Self.timelineBreaks(drawn)
        let breakNote = Self.timelineBreakNote(drawn)
        // Date + key metrics, oldest first.
        let tableRows: [[String]] = summaries.map { s in
            let fvStr = config.percentFormat.text(s.fileVaultPct)
            let sipStr = config.percentFormat.text(s.sipPct)
            let compStr = config.percentFormat.text(s.compliancePct)
            let macs = s.hasMacs ? "\(s.totalDevices)" : "—"
            let day = String(s.date.prefix(10))
            let changed = Self.timelineLines.filter { breaks[$0.metric]?.contains(day) == true }
                .map(\.label).joined(separator: ", ")
            return [s.date, macs, fvStr, sipStr, compStr] + (breakNote == nil ? [] : [changed])
        }
        let daily = f.disclosure(
            label: "Daily values (\(summaries.count))",
            body: f.renderTable(
                headers: ["Date", "Macs", "FileVault", "SIP", "Compliance"]
                    + (breakNote == nil ? [] : ["Measured differently"]),
                rows: tableRows),
            expanded: expandAll)
        let breakParagraph = breakNote.map {
            "<p class=\"timeline-note\">\(f.escapeHTML($0)).</p>"
        } ?? ""

        if summaries.count == 1 {
            return .shown(f.block(id: "timeline", title: "Historical trends", body: """
                <p class="empty-note">Only 1 snapshot available — collect more runs to see
                trends.</p>
                \(skippedNote)
                \(daily)
                """))
        }
        let count = summaries.count
        return .shown(f.block(id: "timeline", title: "Historical trends", body: """
            <p class="timeline-note">\(HtmlSectionFormatters.plural(count, "snapshot")) &middot; metrics from workspace
            summaries</p>
            \(skippedNote)
            \(renderTimelineSVG(summaries: summaries))
            \(breakParagraph)
            \(daily)
            """))
    }

    // MARK: Timeline helpers

    /// Minimal summary snapshot — only the fields needed for trend rendering.
    struct SummarySnapshot: Sendable {
        let date: String
        let totalDevices: Int
        let fileVaultPct: Double?
        let sipPct: Double?
        let compliancePct: Double?
        /// The Macs the day's scope left out (its marker); nil for a whole-fleet day.
        var macsLeftOut: Int?
        /// The same file read as a `DailySummary`, which the Trends rule for a changed definition
        /// takes. nil for a hand-written file the decoder refuses: such a day has no basis, so
        /// no line breaks at it.
        var summary: DailySummary?

        /// A day whose kept count is zero still has the Macs it left out, and counts them as 0.
        var hasMacs: Bool {
            EnvironmentComposition.hasMacs(kept: totalDevices, leftOut: macsLeftOut)
        }
    }

    /// Load and parse `summary_*.json` files from `<dataDir>/../snapshots/summaries/`.
    ///
    /// Parses only the scalar fields needed for timeline rendering. Accepts both
    /// camelCase (Swift/Python-emitted) and snake_case key spellings for each field.
    /// Returns entries sorted oldest-first by date string (ISO format sorts correctly).
    /// The `skipped` count reports files that were present but could not be decoded.
    func loadSummarySnapshots() -> (snapshots: [SummarySnapshot], skipped: Int) {
        guard let (summariesDir, summariesRoot) = summariesFolder else { return ([], 0) }
        let fm = FileManager.default
        guard let files = FileManager.snapshotFolderEntries(
            in: summariesDir, includingPropertiesForKeys: nil
        ) else { return ([], 0) }

        let candidates = files
            .filter { CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent) }

        var skipped = 0
        var undecoded = 0
        var snapshots: [SummarySnapshot] = []
        let newest = FileManager.newestSnapshot(among: candidates)
        for url in candidates {
            guard let data = BoundedFile.readLogged(
                    url, inside: summariesRoot, record: url == newest),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let dict = obj as? [String: Any],
                  let date = dict["date"] as? String
            else { skipped += 1; continue }

            // Accept both camelCase (current Swift + Python writers) and snake_case
            // (defensive: hand-authored or third-party summaries). Both writers emit camelCase.
            // A Double outside Int's range (1e30) reads as absent: `Int(_:)` would trap.
            func intVal(_ camel: String, _ snake: String) -> Int? {
                for key in [camel, snake] {
                    if let n = dict[key] as? Int { return n }
                    if let d = dict[key] as? Double,
                       let n = Int(exactly: d.rounded(.towardZero)) { return n }
                }
                return nil
            }
            func dblVal(_ camel: String, _ snake: String) -> Double? {
                if let n = dict[camel] as? Double { return n }
                if let n = dict[camel] as? Int { return Double(n) }
                if let n = dict[snake] as? Double { return n }
                if let n = dict[snake] as? Int { return Double(n) }
                return nil
            }

            guard let total = intVal("totalDevices", "total_devices") else {
                skipped += 1; continue
            }
            let decoded = try? SummaryJSONParser.decode(data)
            if decoded == nil { undecoded += 1 }
            snapshots.append(SummarySnapshot(
                date: date,
                totalDevices: total,
                fileVaultPct: dblVal("fileVaultPct", "filevault_pct"),
                sipPct:       dblVal("sipPct",       "sip_pct"),
                compliancePct: dblVal("compliancePct", "compliance_pct"),
                macsLeftOut: (dict["fleetScope"] as? [String: Any])?["macsLeftOut"] as? Int,
                summary: decoded
            ))
        }

        if skipped > 0 {
            AppLogger.report.warning(
                "loadSummarySnapshots: \(skipped, privacy: .public) snapshot file(s) could not be parsed and were skipped"
            )
        }
        if undecoded > 0 {
            AppLogger.report.warning(
                "loadSummarySnapshots: \(undecoded, privacy: .public) snapshot file(s) are drawn but could not be read as a full summary; a changed definition on those days is not marked"
            )
        }

        return (snapshots: snapshots.sorted { $0.date < $1.date }, skipped: skipped)
    }

    /// Series up to this many days get a dot on every point.
    static let timelineDotLimit = 31

    /// The chart's lines: label, the metric whose definition the Trends rule compares, and the
    /// figure read from a snapshot.
    static var timelineLines: [(label: String, metric: TrendSeries.Metric,
                                value: (SummarySnapshot) -> Double?)] {
        [("FileVault %", .fileVault, { $0.fileVaultPct }),
         ("SIP %", .sip, { $0.sipPct }),
         ("Compliance %", .compliance, { $0.compliancePct })]
    }

    /// The days (`yyyy-MM-dd`) on which each line was measured differently from the day before
    /// it, by the rule the Trends screen and the workbook's Charts sheet use
    /// (`TrendStore.definitionChangeDates`): the line starts a new stroke there. `summaries` is
    /// one snapshot a day, oldest first.
    static func timelineBreaks(
        _ summaries: [SummarySnapshot]
    ) -> [TrendSeries.Metric: Set<String>] {
        let full = summaries.compactMap(\.summary)
        let dayOf = Dictionary(
            summaries.compactMap { snapshot in
                snapshot.summary.map { ($0.parsedDate, String(snapshot.date.prefix(10))) }
            }, uniquingKeysWith: { _, last in last })
        return Dictionary(uniqueKeysWithValues: timelineLines.map { line in
            let dates = TrendStore.definitionChangeDates(of: line.metric, in: full)
            return (line.metric, Set(dates.compactMap { dayOf[$0] }))
        })
    }

    /// "FileVault %, SIP % measured differently from Dec 2, 2026: <reason>", the sentence the
    /// workbook's charts print, English; nil when no line broke. Without a full stop.
    static func timelineBreakNote(_ summaries: [SummarySnapshot]) -> String? {
        let full = summaries.compactMap(\.summary)
        let lines = timelineLines.compactMap { line -> ChartSeries? in
            let dates = TrendStore.definitionChangeDates(of: line.metric, in: full)
            guard !dates.isEmpty else { return nil }
            var series = ChartSeries(
                label: line.label, color: ChartPalette.cgColor(forMetric: line.metric),
                points: [], definitionChanges: dates)
            series.definitionChangeReason = Localization.english {
                TrendStore.definitionChangeReason(of: line.metric, in: full)
            }
            return series
        }
        let note = Localization.english {
            ChartRenderer.definitionChangeNote(lines, calendar: ChartRenderer.chartCalendar())
        }
        return note.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
    }

    /// The timeline chart's frame: its size, its padding and the two coordinate maps. The y-axis
    /// is a 0-100 percent scale.
    fileprivate struct TimelineFrame {
        let width: Double = 620
        let height: Double = 220
        let left: Double = 48
        let top: Double = 16
        let right: Double = 16
        // Room for the date row and, below it, the legend.
        let bottom: Double = 56
        /// The days drawn.
        let n: Int

        var plotW: Double { width - left - right }
        var plotH: Double { height - top - bottom }

        func x(_ i: Int) -> Double { left + Double(i) / Double(n - 1) * plotW }
        func y(_ pct: Double) -> Double {
            top + plotH - (min(max(pct, 0), 100) / 100.0) * plotH
        }
    }

    fileprivate typealias TimelineSeries =
        (label: String, metric: TrendSeries.Metric, values: [Double?])

    /// Render an inline SVG multi-series line chart for summary trends.
    ///
    /// Plots up to 3 percentage series (FileVault, SIP, Compliance) on a 0–100 scale
    /// on the left y-axis. Total devices is omitted from the SVG to keep the y-axis
    /// coherent; it appears in the accompanying table.
    func renderTimelineSVG(summaries rawSummaries: [SummarySnapshot]) -> String {
        // Oldest first; two runs on one day draw one point, the newest.
        let summaries = HtmlSectionFormatters.newestPerDay(rawSummaries) { String($0.date.prefix(10)) }
        guard summaries.count >= 2 else {
            return "<p class=\"empty-note\">Not enough data for a trend chart.</p>"
        }
        let frame = TimelineFrame(n: summaries.count)
        let n = frame.n
        let f = HtmlSectionFormatters.self

        // Series definitions: (label, metric, values). Only those with at least one non-nil
        // value are drawn.
        let allSeries: [TimelineSeries] = Self.timelineLines.map { line in
            (line.label, line.metric, summaries.map(line.value))
        }
        let activeSeries = allSeries.filter { $0.values.contains(where: { $0 != nil }) }
        let breaks = Self.timelineBreaks(summaries)
        let breakNote = Self.timelineBreakNote(summaries)
        let days = summaries.map { String($0.date.prefix(10)) }

        let seriesHTML = activeSeries.map {
            timelineSeriesHTML($0, days: days, brokenAt: breaks[$0.metric] ?? [], frame: frame)
        }.joined()

        // The Daily values table below the chart holds every point; the label says so.
        let seriesNames = activeSeries.map(\.label).joined(separator: ", ")
        let summary = "Historical metric trends: \(seriesNames) from "
            + "\(summaries[0].date.prefix(10)) to \(summaries[n - 1].date.prefix(10)). "
            + "The values by date are in the Daily values table below."
            + (breakNote.map { " \($0)." } ?? "")
        return """
        <svg viewBox="0 0 \(Int(frame.width)) \(Int(frame.height))" class="history-svg"
          role="img" aria-label="\(f.escapeHTML(summary))">
          \(Self.timelineGridHTML(frame))
          \(seriesHTML)
          \(Self.timelineXLabelsHTML(days: days, frame: frame))
          \(Self.timelineLegendHTML(activeSeries, frame: frame))
        </svg>
        """
    }

    /// The colour of a series, the metric's palette colour on the light and the dark theme
    /// (`.chart-series`).
    private static func timelineTint(_ metric: TrendSeries.Metric) -> String {
        String(format: "--c:#%06X;--c-dark:#%06X",
               ChartPalette.hex(forMetric: metric, scheme: .light),
               ChartPalette.hex(forMetric: metric, scheme: .dark))
    }

    /// Y-axis grid lines (0, 25, 50, 75, 100).
    private static func timelineGridHTML(_ frame: TimelineFrame) -> String {
        let f = HtmlSectionFormatters.self
        var gridLines = ""
        for tick in stride(from: 0, through: 100, by: 25) {
            let yCoord = frame.y(Double(tick))
            let label = "\(tick)%"
            gridLines += """
            <line x1="\(String(format: "%.1f", frame.left))" \
            y1="\(String(format: "%.1f", yCoord))" \
            x2="\(String(format: "%.1f", frame.width - frame.right))" \
            y2="\(String(format: "%.1f", yCoord))" \
            stroke="var(--border)" stroke-width="1"/>
            <text x="\(String(format: "%.1f", frame.left - 4))" \
            y="\(String(format: "%.1f", yCoord + 4))" \
            text-anchor="end" \
            style="font-size:9px;fill:var(--subtext)">\(f.escapeHTML(label))</text>
            """
        }
        return gridLines
    }

    /// X-axis labels: at most 6, the first and last date always among them.
    private static func timelineXLabelsHTML(days: [String], frame: TimelineFrame) -> String {
        let f = HtmlSectionFormatters.self
        var xLabels = ""
        for i in HtmlSectionFormatters.labelIndices(count: frame.n) {
            let xCoord = frame.x(i)
            let dateLabel = days[i]
            xLabels += """
            <text x="\(String(format: "%.1f", xCoord))" \
            y="\(String(format: "%.1f", frame.top + frame.plotH + 14))" \
            text-anchor="middle" \
            style="font-size:9px;fill:var(--subtext)">\(f.escapeHTML(dateLabel))</text>
            """
        }
        return xLabels
    }

    /// One series as polylines and dots. A day measured differently from the one before it
    /// (`brokenAt`, by its date) starts a new stroke, and so does a day with no value.
    fileprivate func timelineSeriesHTML(
        _ series: TimelineSeries, days: [String], brokenAt: Set<String>, frame: TimelineFrame
    ) -> String {
        let f = HtmlSectionFormatters.self
        let n = frame.n
        var seriesHTML = "<g class=\"chart-series\" style=\"\(Self.timelineTint(series.metric))\">"
        // Build point list; skip nil values by breaking the polyline.
        var segments: [[Int]] = []
        var current: [Int] = []
        func closeStroke() {
            if !current.isEmpty { segments.append(current) }
            current = []
        }
        for i in 0 ..< n {
            if series.values[i] != nil {
                if brokenAt.contains(days[i]) { closeStroke() }
                current.append(i)
            } else {
                closeStroke()
            }
        }
        closeStroke()
        // A stroke of one day has no line to draw; it keeps its dot on a long series too.
        let loneDays = segments.filter { $0.count == 1 }.map { $0[0] }

        for segment in segments where segment.count >= 2 {
            let points = segment.compactMap { i -> String? in
                guard let val = series.values[i] else { return nil }
                let x = String(format: "%.1f", frame.x(i))
                return "\(x),\(String(format: "%.1f", frame.y(val)))"
            }.joined(separator: " ")
            seriesHTML += """
            <polyline fill="none" stroke="currentColor" stroke-width="2"
              stroke-linejoin="round" points="\(points)"/>
            """
        }
        // A dot on every point of a short series; a long one gets its last point and any
        // day alone in its stroke, since 200 dots hide the line and weigh more than the
        // rest of the chart.
        let lastPoint = series.values.indices.last { series.values[$0] != nil }
        let dotted = n <= Self.timelineDotLimit
            ? Array(0 ..< n) : Set(loneDays + (lastPoint.map { [$0] } ?? [])).sorted()
        for i in dotted {
            guard let val = series.values[i] else { continue }
            seriesHTML += """
            <circle cx="\(String(format: "%.1f", frame.x(i)))" \
            cy="\(String(format: "%.1f", frame.y(val)))" \
            r="3" fill="currentColor" aria-label="\(f.escapeHTML(series.label)): \(config.percentFormat.text(val))"/>
            """
        }
        seriesHTML += "</g>"
        return seriesHTML
    }

    /// The legend: one swatch and label per drawn series, along the bottom edge.
    private static func timelineLegendHTML(
        _ activeSeries: [TimelineSeries], frame: TimelineFrame
    ) -> String {
        let f = HtmlSectionFormatters.self
        let legendItems = activeSeries.map { series -> String in
            """
            <g class="chart-series" style="\(timelineTint(series.metric))">
              <rect x="0" y="-6" width="14" height="6" fill="currentColor"/>
              <text x="18" y="0" style="font-size:10px;fill:var(--text)">\(f.escapeHTML(series.label))</text>
            </g>
            """
        }
        var legendX: Double = frame.left
        let legendY = frame.height - 6
        var legendHTML = ""
        for item in legendItems {
            legendHTML += "<g transform=\"translate(\(String(format: "%.0f", legendX)),\(String(format: "%.0f", legendY)))\">"
            legendHTML += item
            legendHTML += "</g>"
            legendX += 130
        }
        return legendHTML
    }

    // MARK: - Anchor helpers

    /// Produce a stable HTML `id`-safe slug from a device name.
    ///
    /// Lowercases, replaces every non-`[a-z0-9_-]` character with `-`,
    /// collapses runs of `-` to a single `-`, and trims leading/trailing `-`.
    /// Returns `"device"` when the result would otherwise be empty.
    func deviceAnchorSlug(_ name: String) -> String {
        var slug = name.lowercased()

        // Replace non-ASCII characters with "-" before ASCII processing.
        slug = slug.unicodeScalars.map { scalar -> Character in
            let v = scalar.value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39)
                || v == 0x5F || v == 0x2D {
                return Character(scalar)
            }
            return "-"
        }.reduce(into: "") { $0.append($1) }

        // Collapse consecutive dashes.
        while slug.contains("--") {
            slug = slug.replacingOccurrences(of: "--", with: "-")
        }
        // Trim leading/trailing dashes.
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return slug.isEmpty ? "device" : slug
    }

    // MARK: - osCurrency

    /// The latest release per platform from the cached SOFA feed. Omitted when no feed is
    /// cached.
    func buildOSCurrencySection() -> HtmlBlock {
        let f = HtmlSectionFormatters.self
        let sofaSnapshot = SOFAFeedService.load(dataDir: dataDir)
        guard !sofaSnapshot.rows.isEmpty else {
            return .omitted(BoundedFile.refusalSentence(forAnyOf: ["sofa"]) == nil
                ? "the SOFA feed is not cached; a collect fetches it"
                : "the SOFA feed cache could not be read")
        }

        // HTML section shows SOFA latest data only — fleet counts require the
        // security/mobile-inventory snapshots, which are not joined here.
        let headers = ["Platform", "OS Family", "Latest Version", "Released",
                       "Days Since Release", "CVEs Exploited"]
        let rows = sofaSnapshot.rows.map { entry -> String in
            let days = entry.daysSinceRelease.map { String($0) } ?? "—"
            let released = entry.releaseDate.isEmpty ? "—" : entry.releaseDate
            let cves = entry.activelyExploitedCVEs.map { String($0) } ?? "—"
            let exploited = entry.activelyExploitedCVEs.map { $0 > 0 } == true
            let cveStyle = exploited ? " style=\"color:var(--red)\"" : ""
            return "<tr>"
                + "<td>\(f.escapeHTML(entry.platform))</td>"
                + "<td>\(f.escapeHTML(entry.osFamily))</td>"
                + "<td>\(f.escapeHTML(entry.productVersion))</td>"
                + "<td>\(f.escapeHTML(released))</td>"
                + "<td>\(f.escapeHTML(days))</td>"
                + "<td\(cveStyle)>\(f.escapeHTML(cves))</td></tr>"
        }
        return .shown(f.block(id: "os-currency", title: "OS currency", body: """
            <p class="note">Source: SOFA (sofa.macadmins.io)</p>
            \(f.renderCappedRows(headers: headers, rowHTML: rows, expanded: expandAll))
            """))
    }
}
