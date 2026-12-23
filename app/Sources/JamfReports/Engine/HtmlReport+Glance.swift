import Foundation

// MARK: - HtmlReport+Glance
//
// The top of the report: six figures with their change over about a week, and a short list
// of what needs attention. A reader who stops here has the picture; everything below is for
// looking a number up.

extension HtmlReport {

    /// The "At a glance" section, and what the header and appendix take from it.
    struct Glance {
        let html: String
        /// Why there is no section; nil when there is one.
        let omission: String?
        /// The date of the summary the figures come from.
        let asOf: String?
        /// The date of the summary the changes compare with.
        let since: String?
        /// Figures the summary had no value for, so they are not drawn.
        let missing: [String]
    }

    /// One figure's definition: how to read it from a summary and how it moves.
    private struct FigureSpec {
        let label: String
        let unit: String
        let polarity: FleetInsightInput.Polarity
        let read: (DailySummary) -> Double?
        let format: (Double) -> String
        /// False when two summaries measured the figure differently, so a difference between
        /// them would be the definition changing, not the fleet.
        let comparable: (DailySummary, DailySummary) -> Bool
        /// True for the figure the daily summary counts with the Macs whose Jamf binary is
        /// missing in it (#274), so the tile says how many that is.
        var countsBinaryMissing = false
    }

    private func figureSpecs(current: DailySummary) -> [FigureSpec] {
        func percent(_ value: Double) -> String { config.percentFormat.text(value) }
        func always(_: DailySummary, _: DailySummary) -> Bool { true }
        // The tile reads the newest day's count, so it names the days that day was counted under.
        let staleDays = current.countedRule(orElse: config.staleRule).days
        return [
            FigureSpec(label: "Security score", unit: "%", polarity: .higherIsBetter,
                       read: { $0.securityScore }, format: { config.percentFormat.numberText($0) },
                       comparable: { $0.securityScoreBasis == $1.securityScoreBasis
                           && DailySummary.scopeComparable(
                               TrendSeries.Metric.securityScore.scopeReach, $0, $1) }),
            FigureSpec(label: "P0 security gaps", unit: "", polarity: .lowerIsBetter,
                       read: { $0.actionItemsP0.map(Double.init) },
                       format: { String(format: "%.0f", $0) }, comparable: always),
            FigureSpec(label: "Patch compliance", unit: "%", polarity: .higherIsBetter,
                       read: { $0.patchPct }, format: percent,
                       comparable: { $0.patchPctBasis == $1.patchPctBasis }),
            FigureSpec(label: "On current macOS", unit: "%", polarity: .higherIsBetter,
                       read: { $0.osCurrentPct }, format: percent,
                       comparable: { DailySummary.scopeComparable(
                           TrendSeries.Metric.osCurrent.scopeReach, $0, $1) }),
            FigureSpec(label: "Stale Macs (>\(staleDays) days)", unit: "",
                       polarity: .lowerIsBetter, read: { $0.staleCount.map(Double.init) },
                       format: { String(format: "%.0f", $0) },
                       comparable: { DailySummary.staleComparable($0, $1) },
                       countsBinaryMissing: true),
            FigureSpec(label: complianceLabel(isProxy: current.complianceIsProxy), unit: "%",
                       polarity: .higherIsBetter, read: { $0.compliancePct }, format: percent,
                       comparable: { $0.complianceIsProxy == $1.complianceIsProxy }),
        ]
    }

    /// The compliance figure's name: the configured benchmark label, or the generic
    /// "Compliance Benchmark"; "Compliance (4-control proxy)" when the summary's figure is the
    /// proxy built from the four security controls, not a benchmark's failure count.
    func complianceLabel(isProxy: Bool?) -> String {
        TrendSeries.Metric.compliance.displayLabel(
            benchmarkLabel: config.compliance?.baselineLabel?.trimmingCharacters(in: .whitespaces),
            complianceIsProxy: isProxy == true)
    }

    /// The six figures from the newest daily summary, each against the summary about seven
    /// days earlier (`FleetReportEmitter.priorSummary`, the lookback the fleet report uses;
    /// the caption names the date it found). The change is worded as the Trends screen does.
    func buildAtAGlance(_ inputs: Inputs) -> Glance {
        guard let current = inputs.latestSummary else {
            let why = inputs.newestSummaryNotRead
                ? "the newest daily summary could not be read"
                : "no daily summary yet; a collect writes one"
            return Glance(html: "", omission: why,
                          asOf: nil, since: nil, missing: [])
        }
        let prior = FleetReportEmitter.priorSummary(inputs.summaries, lookbackDays: 7)
        var tiles: [String] = []
        var missing: [String] = []
        for spec in figureSpecs(current: current) {
            guard let value = spec.read(current) else {
                missing.append(spec.label)
                continue
            }
            tiles.append(glanceTile(
                spec, value: value, current: current, prior: prior,
                note: spec.countsBinaryMissing ? Self.binaryMissingNote(inputs) : nil))
        }
        let f = HtmlSectionFormatters.self
        let caption = prior.map { "As of \(current.date). Changes compare with \($0.date)." }
            ?? "As of \(current.date). No earlier summary to compare with."
        let html = """
        <section class="summary-block" id="at-a-glance">
          <h2>At a glance</h2>
          <p class="glance-note">\(f.escapeHTML(caption))</p>
          <div class="glance-grid">
        \(tiles.joined(separator: "\n"))
          </div>
        </section>
        """
        return Glance(
            html: tiles.isEmpty ? "" : html,
            omission: tiles.isEmpty ? Self.noTilesReason(current) : nil,
            asOf: current.date, since: prior?.date, missing: missing)
    }

    /// Why the glance has no tile. A day whose Macs were all left out by the scope has Macs: a
    /// kept count of zero is measured (Decision 6).
    private static func noTilesReason(_ current: DailySummary) -> String {
        guard current.totalDevices == 0 else {
            return "the daily summary has none of the six figures"
        }
        return EnvironmentComposition.hasMacs(current)
            ? "every Mac is unmanaged and left out, and the six figures are Mac figures"
            : "the fleet has no Macs, and the six figures are Mac figures"
    }

    /// "includes 2 without the Jamf binary, listed apart": the daily summary's stale count
    /// still holds the Macs the intervention list shows under their own reason. Nil when the
    /// computers snapshot names none, or is absent.
    static func binaryMissingNote(_ inputs: Inputs) -> String? {
        let count = inputs.staleIncludedBinaryMissing
        return count > 0 ? "includes \(count) without the Jamf binary, listed apart" : nil
    }

    /// The stale count every part of the report shows, so the tile, the attention list and the
    /// Devices group headline cannot disagree: the daily summary's, which still holds the Macs
    /// without the binary (#274, `includingBinaryMissing` says how many, listed under their own
    /// reason); the computers snapshot's rule count stands in when the summary has none. Nil when
    /// neither measured one (no snapshot, or one that could not be read): that is no figure, not
    /// "0 Macs idle".
    static func staleFigure(_ inputs: Inputs) -> (count: Int, includingBinaryMissing: Int)? {
        if let count = inputs.latestSummary?.staleCount {
            return (count, inputs.staleIncludedBinaryMissing)
        }
        return inputs.computers.isEmpty ? nil : (inputs.staleMacCount, 0)
    }

    /// The rule `staleFigure` was counted under: the newest day's own when the figure is that
    /// day's count (`DailySummary.countedRule`), else the configured one the per-Mac count uses.
    static func staleFigureRule(_ inputs: Inputs, configured: StaleRule) -> StaleRule {
        guard let latest = inputs.latestSummary, latest.staleCount != nil else {
            return configured
        }
        return latest.countedRule(orElse: configured)
    }

    private func glanceTile(
        _ spec: FigureSpec, value: Double, current: DailySummary, prior: DailySummary?,
        note: String?
    ) -> String {
        let f = HtmlSectionFormatters.self
        var changeClass = "none"
        var changeText = "No earlier figure"
        var was = ""
        if let prior, let before = spec.read(prior) {
            if spec.comparable(current, prior) {
                let change = TrendChange(
                    unit: spec.unit, polarity: spec.polarity, first: before, last: value,
                    format: config.percentFormat)
                was = "was \(spec.format(before))"
                switch change.verdict {
                case _ where change.direction == .flat:
                    changeClass = "flat"
                    changeText = "No change"
                case .better:
                    changeClass = "better"
                    changeText = "\(change.pillText) · better"
                case .worse:
                    changeClass = "worse"
                    changeText = "\(change.pillText) · worse"
                case .neutral:
                    changeClass = "flat"
                    changeText = change.pillText
                }
            } else {
                changeText = "Not comparable with the earlier figure"
            }
        }
        let wasHTML = was.isEmpty ? "" : "<span class=\"glance-was\">\(f.escapeHTML(was))</span>"
        let noteHTML = note.map { "\n      <div class=\"glance-sub\">\(f.escapeHTML($0))</div>" }
            ?? ""
        return """
            <div class="glance-tile">
              <div class="glance-label">\(f.escapeHTMLBreakable(spec.label))</div>
              <div class="glance-value">\(f.escapeHTML(spec.format(value)))</div>
              <div class="glance-change \(changeClass)">\(f.escapeHTML(changeText))\(wasHTML)</div>\(noteHTML)
            </div>
        """
    }

    // MARK: - Needs attention

    /// Block anchors a "Needs attention" line can link to.
    private static let attentionAnchors: [SectionID: String] = [
        .securityTiles: "security-controls", .agentHealth: "agent-health",
        .patchQueue: "patch-queue", .interventionList: "intervention-list",
        .profileTable: "profile-status", .appTable: "app-status",
        .recentFailures: "recent-failures", .mobileFleet: "mobile-fleet",
        .deploymentHealth: "deployment-health",
        .protectAgents: "protect-agents",
    ]

    /// Where a line about `id` links: its own block when the report has it, else its group
    /// when the report has that, else nowhere. A link never points at something absent.
    private func attentionAnchor(
        _ id: SectionID, group: HtmlDetailGroup, shown: Set<SectionID>
    ) -> String? {
        if shown.contains(id), let anchor = Self.attentionAnchors[id] { return anchor }
        return group.members.contains(where: shown.contains) ? group.anchor : nil
    }

    /// One sentence per rule, each only while its count is above zero:
    /// - Macs stale under the stale rule (`thresholds.stale_device_days`, `stale_basis`),
    /// - Macs MDM reaches whose Jamf binary or inventory is more than `contact_gap_days` behind,
    /// - Macs enrolled but never given the Jamf binary (unmanaged, never checked in),
    /// - Macs whose MDM profile has expired, or expires within `thresholds.cert_warning_days`
    ///   while they still check in (a stale Mac is on the stale line already),
    /// - an expired or expiring Automated Device Enrollment token (counts and days only),
    /// - P0 security gaps (FileVault, SIP or Firewall off at the `fail` level),
    /// - patch titles under 50% on the latest version,
    /// - configuration profiles and apps with install errors,
    /// - devices with failed patch or software update runs,
    /// - security agents installed on fewer than every Mac,
    /// - mobile devices a `MobileFinding` rule counts (jailbreak, not managed, passcode, data
    ///   protection, OS behind, update errors, stale), from the newest summary's `mobile`
    ///   figures, the counts the Health Audit's Mobile Devices card shows.
    func attentionItems(
        _ inputs: Inputs, shown: Set<SectionID>
    ) -> [(text: String, anchor: String?)] {
        let latest = inputs.latestSummary
        let rule = config.staleRule
        var items: [(text: String, anchor: String?)] = []
        func add(_ id: SectionID, _ group: HtmlDetailGroup, _ text: String) {
            items.append((text, attentionAnchor(id, group: group, shown: shown)))
        }

        if let sentence = inputs.siteScope.reportSentence {
            items.append((sentence, nil))
        }
        if let figure = Self.staleFigure(inputs), figure.count > 0 {
            add(.interventionList, .devices,
                Self.staleSentence(
                    figure.count, rule: Self.staleFigureRule(inputs, configured: rule),
                    includingBinaryMissing: figure.includingBinaryMissing))
        }
        for gap in ContactGap.allCases {
            let count = inputs.contactGapCounts[gap] ?? 0
            guard count > 0 else { continue }
            add(.interventionList, .devices,
                Self.contactGapSentence(gap, count: count, gapDays: config.contactGapDays))
        }
        if inputs.binaryMissingCount > 0 {
            add(.interventionList, .devices,
                BinaryMissing.attentionSentence(count: inputs.binaryMissingCount))
        }
        for text in Self.managementSentences(inputs.management) {
            add(.interventionList, .devices, text)
        }
        if let text = inputs.safetyNet?.attentionSentence { items.append((text, nil)) }
        if let text = inputs.safetyNet?.setupStartedSentence { items.append((text, nil)) }
        if let token = ManagementReport.tokenSentence(inputs.enrollmentTokens) {
            items.append((token, nil))
        }
        let credentials = inputs.serverHealth?.expiringCredentials ?? []
        for credential in credentials {
            items.append((Self.credentialSentence(credential), nil))
        }
        // A figure no longer measured is not a current warning; the tab says "as of".
        if case .value(.adeSyncs(let syncs), nil)? = inputs.serverHealth?.adeSyncs {
            for sync in syncs where sync.isFailing {
                items.append((Self.adeSyncSentence(sync), nil))
            }
        }
        if let (figure, stale) = inputs.serverHealth?.notificationFigure, stale == nil,
           figure.total > 0 {
            items.append((Self.notificationsSentence(figure), nil))
        }
        for text in Self.protectAgentSentences(inputs.protectAgents.health) {
            add(.protectAgents, .security, text)
        }
        // With no Jamf Pro figure either, silence here would read as "all clear".
        if inputs.protectOnly {
            for text in inputs.protectAgents.notCheckedSentences {
                add(.protectAgents, .security, text)
            }
            if let gap = inputs.protectAlertsGap {
                add(.protectAlerts, .security, gap.sentence)
            }
            let open = inputs.openProtectAlerts
            if open > 0 {
                add(.protectAlerts, .security, open == 1
                    ? "1 Protect alert is open." : "\(open) Protect alerts are open.")
            }
        }
        let p0 = inputs.p0 ?? 0
        if p0 > 0 {
            // The Macs behind the gaps, when the device rows account for every gap.
            let macs = inputs.p0Gaps.listedGaps == p0 ? inputs.p0Gaps.macs.count : 0
            // Counted in the security report's rows, over every Mac; the header's count is the
            // computers list's, or the kept Macs' with the scope on, so the sentence names its
            // source then.
            let headerDiffers = inputs.macCountsDiffer || inputs.scopeRun?.keptMacs != nil
            let source = headerDiffers ? " in the security report" : ""
            let onMacs = macs > 0
                ? " on " + HtmlSectionFormatters.plural(macs, "Mac") + source : ""
            add(.securityTiles, .security, p0 == 1
                ? "1 P0 security gap\(onMacs) needs action: FileVault, SIP or Firewall is off."
                : "\(p0) P0 security gaps\(onMacs) need action: FileVault, SIP or Firewall is off.")
        }
        for sentence in Self.deploymentSentences(inputs) {
            add(.deploymentHealth, .patching, sentence)
        }
        if let sentence = Self.cannotPatchSentence(inputs) { items.append((sentence, nil)) }
        let weak = inputs.patchStatus.compactMap(patchTitlePct).filter { $0 < 50 }.count
        if weak > 0 {
            add(.patchQueue, .patching, weak == 1
                ? "1 patch title is under 50% on its latest version."
                : "\(weak) patch titles are under 50% on their latest version.")
        }
        let profiles = inputs.profileStatus?.failures.count ?? 0
        if profiles > 0 {
            add(.profileTable, .policies, profiles == 1
                ? "1 configuration profile is failing to install on devices."
                : "\(profiles) configuration profiles are failing to install on devices.")
        }
        let apps = inputs.appStatus?.failures.count ?? 0
        if apps > 0 {
            add(.appTable, .policies, apps == 1
                ? "1 app is failing to install on devices."
                : "\(apps) apps are failing to install on devices.")
        }
        let runs = inputs.patchFailures.count + inputs.updateFailures.count
        if runs > 0 {
            add(.recentFailures, .failures, runs == 1
                ? "1 device has a failed patch or software update run."
                : "\(runs) devices have failed patch or software update runs.")
        }
        for scan in inputs.unreadableFailureScans {
            add(.recentFailures, .failures,
                "The \(scan) failure scan could not be read, so its failures are not counted.")
        }
        if inputs.auditNotRead {
            add(.auditEvidence, .security,
                "The audit snapshot could not be read, so its findings are not counted.")
        }
        let partial = agentCoverage(inputs).filter { $0.pct < 100 }
        if !partial.isEmpty {
            let list = partial.map { "\($0.name) \(config.percentFormat.text($0.pct))" }
            let cutOff = BoundedFile.partialSentence(kind: "ea-results") == nil
                ? "" : " (partial snapshot)"
            add(.agentHealth, .security,
                "Security agents are not on every Mac: \(list.joined(separator: ", "))\(cutOff).")
        }
        if let mobile = latest?.mobile {
            for finding in MobileFinding.allCases {
                guard let count = finding.count(in: mobile), count > 0 else { continue }
                add(.mobileFleet, .mobile, finding.sentence(count: count, staleDays: rule.days))
            }
        }
        return items
    }

    /// One Needs attention sentence for an expired or expiring server credential (English: the
    /// report is never translated).
    static func credentialSentence(_ credential: CredentialExpiry) -> String {
        let subject = credential.key == "ca" ? "The Jamf Pro built-in CA"
            : ServerHealth.isVolumePurchasingKey(credential.key)
                ? "A volume purchasing token (\(credential.name ?? "Unknown location"))"
                : credential.label
        let left = credential.daysLeft ?? 0
        if credential.state == .expired {
            return left >= 0 ? "\(subject) has expired."
                : "\(subject) expired \(-left) day\(left == -1 ? "" : "s") ago."
        }
        return "\(subject) expires in \(left) day\(left == 1 ? "" : "s")."
    }

    /// One sentence for an ADE instance whose newest sync failed (English, like the report).
    static func adeSyncSentence(_ sync: ServerHealth.ADESync) -> String {
        let when = sync.newest.map { " (newest \(ServerHealth.day($0)))" } ?? ""
        return "ADE sync for \(sync.name ?? "Unknown instance") is \(sync.state ?? "")\(when)."
    }

    /// The notifications the login sees, by type as Jamf names it (English, like the report).
    static func notificationsSentence(_ figure: ServerHealth.Notifications) -> String {
        let list = figure.shown.map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
        let more = figure.types.count > figure.shown.count
            ? "; \(figure.shown.count) of \(figure.types.count) types shown" : ""
        return "Jamf Pro has \(figure.total) notification\(figure.total == 1 ? "" : "s") "
            + "for this login: \(list)\(more)."
    }

    /// One sentence per Protect agent finding while its count is above zero.
    static func protectAgentSentences(_ health: ProtectAgentHealth?) -> [String] {
        guard let health else { return [] }
        var lines: [String] = []
        if let met = health.signaturesBehind.share?.met, met > 0 {
            lines.append(met == 1
                ? "1 Mac holds Protect signatures older than the newest published version."
                : "\(met) Macs hold Protect signatures older than the newest published version.")
        }
        if let met = health.agentBehind.share?.met, met > 0 {
            lines.append(met == 1
                ? "1 Mac runs a Protect agent older than the current installer."
                : "\(met) Macs run a Protect agent older than the current installer.")
        }
        if let met = health.disconnected.share?.met, met > 0 {
            lines.append(met == 1
                ? "1 Mac has been disconnected from Protect for more than a day."
                : "\(met) Macs have been disconnected from Protect for more than a day.")
        }
        return lines
    }

    /// The management lines, each only while its count is above zero.
    static func managementSentences(_ health: ManagementHealth?) -> [String] {
        let lines: [(ManagementHealth.Finding, String, String)] = [
            (.profileExpired, "has an expired MDM profile and is leaving management",
             "have expired MDM profiles and are leaving management"),
            (.profileExpiringCheckingIn, "still checks in, but its MDM profile expires soon",
             "still check in, but their MDM profiles expire soon"),
        ]
        return lines.compactMap { finding, one, many in
            guard let count = health?.figures[finding]?.count, count > 0 else { return nil }
            return count == 1 ? "1 Mac \(one)." : "\(count) Macs \(many)."
        }
    }

    /// "3 Macs have not checked in for more than 30 days." On the default basis, the check-in
    /// alone; otherwise the dates the rule counts.
    /// `includingBinaryMissing` is how many of them lack the Jamf binary (the count comes
    /// from the daily summary, which keeps them in); it adds the clause that ties the line to
    /// the table, which lists those Macs apart.
    static func staleSentence(
        _ count: Int, rule: StaleRule, includingBinaryMissing missing: Int = 0
    ) -> String {
        let mac = count == 1 ? "1 Mac has" : "\(count) Macs have"
        var text = rule.usesDefaultBasis
            ? "\(mac) not checked in for more than \(rule.days) days"
            : "\(mac) gone more than \(rule.days) days without a \(rule.basisPhrase)"
        if missing > 0 { text += " (includes \(missing) without the Jamf binary, listed apart)" }
        return text + "."
    }

    /// "2 Macs are reached by MDM, but their Jamf binary has not checked in for more than 14
    /// days."
    static func contactGapSentence(_ gap: ContactGap, count: Int, gapDays: Int) -> String {
        let one = count == 1
        let macs = one ? "1 Mac" : "\(count) Macs"
        switch gap {
        case .binarySilent:
            return "\(macs) \(one ? "is" : "are") reached by MDM, but \(one ? "its" : "their") "
                + "Jamf binary has not checked in for more than \(gapDays) days."
        case .inventoryStale:
            return "\(macs) \(one ? "checks" : "check") in, but \(one ? "its" : "their") "
                + "inventory has not updated for more than \(gapDays) days."
        }
    }

    /// The "Needs attention" section: a sentence per rule that fires, each a link to the part
    /// of the report that lists it, or a plain line when the report has no such part.
    func buildNeedsAttention(_ inputs: Inputs, shown: Set<SectionID>) -> String {
        let f = HtmlSectionFormatters.self
        let items = attentionItems(inputs, shown: shown)
        let body: String
        if items.isEmpty {
            body = "<p class=\"attention-clear\">"
                + f.escapeHTML(Self.attentionClearSentence(
                    inputs.fleet, notRead: BoundedFile.refusalSummary)) + "</p>"
        } else {
            var lis = items.map { item -> String in
                let text = f.escapeHTML(item.text)
                guard let anchor = item.anchor else { return "<li>\(text)</li>" }
                return "<li><a href=\"#\(f.escapeHTML(anchor))\">\(text)</a></li>"
            }
            // A snapshot the run refused is named beside the lines that fired, not only when
            // nothing else needs attention: those lines were measured without it.
            if let notRead = BoundedFile.refusalSummary {
                lis.append("<li>\(f.escapeHTML("Left out of this report: \(notRead)."))</li>")
            }
            body = "<ul class=\"attention-list\">\n\(lis.joined(separator: "\n"))\n</ul>"
        }
        return """
        <section class="summary-block" id="needs-attention">
          <h2>Needs attention</h2>
          \(body)
        </section>
        """
    }
}
