import Foundation

// MARK: - HtmlBlock

/// What one detail section contributes to the report: markup for a block inside a detail
/// group, or the reason it left none. A section with nothing to show is not drawn as an
/// empty box; the audit appendix lists it with its reason instead.
struct HtmlBlock {
    let html: String
    /// Why the section is not in the report. Nil when it has markup.
    let omission: String?

    var isShown: Bool { omission == nil }

    static func shown(_ html: String) -> HtmlBlock { .init(html: html, omission: nil) }
    static func omitted(_ reason: String) -> HtmlBlock { .init(html: "", omission: reason) }
}

// MARK: - Groups

extension SectionID {
    /// The section's name in the audit appendix's list of what a report leaves out.
    var title: String {
        switch self {
        case .aiNarrative: "AI fleet summary"
        case .atAGlance: "At a glance"
        case .needsAttention: "Needs attention"
        case .jamfDashboard: "Jamf fleet dashboard"
        case .auditAppendix: "Audit appendix"
        case .securityTiles: "Security controls"
        case .complianceBands: "Compliance posture"
        case .agentHealth: "Security agent health"
        case .exceptionList: "Exception list"
        case .protectAlerts: "Protect alerts"
        case .protectAgents: "Protect agents"
        case .auditEvidence: "Audit findings"
        case .patchBar: "Patch compliance chart"
        case .patchQueue: "Patch titles behind"
        case .patchVersionHistory: "Patch version history"
        case .osAdoptionChart: "OS version distribution"
        case .osCurrency: "OS currency"
        case .interventionList: "Macs needing intervention"
        case .policyTable: "Policy findings"
        case .profileTable: "Configuration profile failures"
        case .appTable: "App install failures"
        case .cleanupAnalysis: "Cleanup analysis"
        case .timeline: "Historical trends"
        case .recentFailures: "Recent failures"
        case .purchaseCohorts: "Purchase cohorts"
        case .buildingBreakdown: "Buildings"
        case .departmentBreakdown: "Departments"
        case .mobileFleet: "Mobile devices"
        case .deploymentHealth: "Deployments and patch policies"
        case .orgInfo: "Catalog overview"
        }
    }
}

/// The collapsed groups under the dashboard, in reading order. Each is one `<details>`
/// whose summary carries the group's name and its headline numbers; the sections a template
/// lists decide which groups a report has.
enum HtmlDetailGroup: String, CaseIterable {
    case security, patching, devices, policies, trends, failures, breakdowns, mobile

    var title: String {
        switch self {
        case .security: "Security and compliance"
        case .patching: "Patching"
        case .devices: "Computers needing intervention"
        case .policies: "Policies and profiles"
        case .trends: "Trends"
        case .failures: "Recent failures"
        case .breakdowns: "Breakdowns"
        case .mobile: "Mobile devices"
        }
    }

    /// The sections a group holds, in the order they appear inside it.
    var members: [SectionID] {
        switch self {
        case .security:
            [.securityTiles, .complianceBands, .agentHealth, .exceptionList, .protectAlerts,
             .protectAgents, .auditEvidence]
        case .patching: [.patchBar, .patchQueue, .patchVersionHistory, .osAdoptionChart,
                         .osCurrency, .deploymentHealth]
        case .devices: [.interventionList]
        case .policies: [.policyTable, .profileTable, .appTable, .cleanupAnalysis]
        case .trends: [.timeline]
        case .failures: [.recentFailures]
        case .breakdowns: [.purchaseCohorts, .buildingBreakdown, .departmentBreakdown, .orgInfo]
        case .mobile: [.mobileFleet]
        }
    }

    /// The element id "Needs attention" links to when the group is in the report.
    var anchor: String { "grp-\(rawValue)" }
}

// MARK: - Assembly

extension HtmlReport {

    /// A section the report left out and why.
    struct Omission {
        let title: String
        let reason: String
    }

    /// The sections the jamf-cli dashboard already shows, and what the report says when the
    /// dashboard is in it. The dashboard is built from the same `pro audit` and inventory
    /// reads, so these three would repeat it.
    static func dashboardDuplicateReason(_ id: SectionID) -> String? {
        switch id {
        case .osAdoptionChart, .auditEvidence, .orgInfo:
            "shown in the Jamf fleet dashboard above"
        default:
            nil
        }
    }

    /// One detail group rendered, and the sections that made it.
    struct RenderedGroup {
        let html: String
        let shown: Set<SectionID>
    }

    /// The whole document for `sections`, in the fixed reading order: header, AI summary,
    /// figures, attention list, dashboard, detail groups, appendix. `sections` decides what is
    /// in the report; their order in the list does not.
    func buildTemplatedHTML(
        outputURL: URL,
        profileName: String,
        sections: [SectionID]
    ) -> (html: String, unreadSources: [UnreadSource]) {
        let wanted = Set(sections)
        var inputs = loadInputs(for: wanted)
        var omissions: [Omission] = []

        let dashboard: DashboardState = wanted.contains(.jamfDashboard)
            ? dashboardState() : .absent(nil)
        // The dashboard holds the audit's own findings, never the Platform checks: with it in the
        // report the audit section lists those alone, so a readable Platform finding is somewhere.
        // An audit the app could not read is said in the section either way, so it goes on whole.
        if dashboard.isEmbedded, !inputs.auditNotRead, !inputs.platformOnlyFindings.isEmpty {
            inputs.auditSectionFindings = inputs.platformOnlyFindings
        }
        let dashboardHTML = renderDashboard(dashboard, omissions: &omissions)

        let groups = HtmlDetailGroup.allCases.compactMap {
            renderGroup(
                $0, wanted: wanted, inputs: inputs, outputURL: outputURL,
                dashboardEmbedded: dashboard.isEmbedded, omissions: &omissions)
        }
        let shown = groups.reduce(into: Set<SectionID>()) { $0.formUnion($1.shown) }

        let glance = wanted.contains(.atAGlance) ? buildAtAGlance(inputs) : nil
        if let glance, let reason = glance.omission {
            omissions.append(.init(title: SectionID.atAGlance.title, reason: reason))
        }
        let attention = wanted.contains(.needsAttention)
            ? buildNeedsAttention(inputs, shown: shown) : ""
        var narrative = ""
        if wanted.contains(.aiNarrative), let text = aiNarrative, !text.isEmpty {
            narrative = buildAINarrativeSection(text)
        }
        let appendix = wanted.contains(.auditAppendix)
            ? buildAuditAppendix(inputs, omissions: omissions, glance: glance) : ""

        let parts = [narrative, glance?.html ?? "", attention, dashboardHTML]
            + groups.map(\.html) + [appendix]
        let mainBody = parts.filter { !$0.isEmpty }.joined(separator: "\n")
        let html = buildDocument(
            outputURL: outputURL, mainBody: mainBody, inputs: inputs,
            profile: profileName,
            glance: glance)
        return (html, inputs.unreadSources(for: wanted))
    }

    /// The dashboard section, and a line for the appendix when it is not in the report.
    private func renderDashboard(
        _ state: DashboardState, omissions: inout [Omission]
    ) -> String {
        switch state {
        case .embedded(let html), .notEmbedded(let html):
            return "<section class=\"group-section\">\(html)</section>"
        case .absent(let reason):
            if let reason {
                omissions.append(.init(title: SectionID.jamfDashboard.title, reason: reason))
            }
            return ""
        case .unreadable(let why):
            let reason = "dashboard page could not be read: \(why)"
            warn("[warn] \(reason)")
            omissions.append(.init(title: SectionID.jamfDashboard.title, reason: reason))
            return ""
        }
    }

    /// One group: the blocks of its sections that have something to show, under a summary
    /// line. Nil when none do. A section the dashboard repeats is left out and listed.
    private func renderGroup(
        _ group: HtmlDetailGroup,
        wanted: Set<SectionID>,
        inputs: Inputs,
        outputURL: URL,
        dashboardEmbedded: Bool,
        omissions: inout [Omission]
    ) -> RenderedGroup? {
        var parts: [String] = []
        var shown: Set<SectionID> = []
        for id in group.members where wanted.contains(id) {
            // The dashboard repeats the audit only where the app read it: an audit it could not
            // read goes on to the section, which says so. The Platform checks are not in the
            // dashboard, so the duplicate reason names them when they were not read.
            let unreadAudit = id == .auditEvidence && inputs.auditNotRead
            let listsPlatformOnly = id == .auditEvidence && inputs.auditSectionFindings != nil
            if dashboardEmbedded, !unreadAudit, !listsPlatformOnly,
               let reason = Self.dashboardDuplicateReason(id) {
                let platform = id == .auditEvidence && inputs.platformAuditNotRead
                    ? "; the Platform API checks were not read" : ""
                omissions.append(.init(title: id.title, reason: reason + platform))
                continue
            }
            let block = detailBlock(id, inputs: inputs)
            guard block.isShown else {
                omissions.append(.init(title: id.title, reason: block.omission ?? "empty"))
                continue
            }
            parts.append(block.html)
            shown.insert(id)
        }
        if group == .trends, shown.contains(.timeline) {
            parts.append(buildHistorySection(security: inputs.security, outputURL: outputURL))
        }
        guard !shown.isEmpty else { return nil }

        let summary = groupSummary(group, shown: shown, inputs: inputs)
        let isOpen = expandAll || !openSections.isDisjoint(with: group.members)
        let headline = summary.isEmpty ? "" : " — \(HtmlSectionFormatters.escapeHTML(summary))"
        let html = """
        <section class="group-section">
        <details class="group" id="\(group.anchor)"\(isOpen ? " open" : "")>
          <summary><h2 class="grp-title">\(HtmlSectionFormatters.escapeHTML(group.title))</h2>\
        <span class="grp-sum">\(headline)</span></summary>
          <div class="group-body">
        \(parts.filter { !$0.isEmpty }.joined(separator: "\n"))
          </div>
        </details>
        </section>
        """
        return RenderedGroup(html: html, shown: shown)
    }

    /// The block for one detail section. Internal for tests.
    func detailBlock(_ id: SectionID, inputs: Inputs) -> HtmlBlock {
        switch id {
        case .securityTiles: return buildSecurityControls(inputs)
        case .complianceBands:
            return buildComplianceBands(
                deviceCompliance: inputs.complianceRows, computers: inputs.macRows,
                judging: inputs.judging)
        case .agentHealth:
            return buildAgentHealth(eaRows: inputs.eaRows, fleet: inputs.agentFleetDevices)
        case .exceptionList: return buildExceptionList()
        case .protectAlerts:
            return buildProtectAlerts(protectDataDir: protectDir, read: inputs.protectAlertsRead)
        case .protectAgents: return buildProtectAgents(inputs.protectAgents)
        case .auditEvidence:
            return buildAuditEvidence(
                auditFindings: inputs.auditShown,
                platformNotRead: inputs.platformAuditNotRead,
                platformStamp: inputs.platformAuditStamp,
                auditNotRead: inputs.auditNotRead,
                platformOnly: inputs.auditSectionFindings != nil)
        case .patchBar:
            return buildPatchChart(patchStatus: inputs.patchStatus)
        case .patchQueue: return buildPatchQueue(patchStatus: inputs.patchStatus)
        case .patchVersionHistory:
            return buildPatchVersionHistory(
                inputs.patchVersions, dates: inputs.patchVersionDates, now: inputs.patchHistoryNow)
        case .osAdoptionChart:
            return buildOSChart(osVersions: inputs.security.filter {
                $0["section"] as? String == "os_version"
            })
        case .osCurrency: return buildOSCurrencySection()
        case .interventionList:
            return buildInterventionList(
                computersInventory: inputs.interventionRows, judging: inputs.judging,
                interventions: inputs.interventions)
        case .policyTable: return buildPolicyHealthSection(inputs.policyStatus)
        case .profileTable:
            return buildProfileStatusSection(
                inputs.profileStatus, profileCount: inputs.profileList.count)
        case .appTable: return buildAppStatusSection(inputs.appStatus)
        case .cleanupAnalysis:
            return buildCleanupAnalysis(
                classicPolicies: loadJSONList(kinds: ["policies", "classic-policies"]),
                classicProfiles: inputs.profileList,
                packages: loadJSONList(kinds: ["packages"]),
                scripts: loadJSONList(kinds: ["scripts"]))
        case .timeline: return buildTimelineSection()
        case .recentFailures:
            return buildRecentFailures(
                patchFailures: inputs.patchFailures, updateFailures: inputs.updateFailures,
                unreadableScans: inputs.unreadableFailureScans)
        case .purchaseCohorts: return buildPurchaseCohorts(computersInventory: inputs.macRows)
        case .buildingBreakdown: return buildBuildingBreakdown(computersInventory: inputs.macRows)
        case .departmentBreakdown:
            return buildDepartmentBreakdown(computersInventory: inputs.macRows)
        case .orgInfo: return buildCatalogSection(counts: inputs.catalogCounts)
        case .mobileFleet: return buildMobileFleet(inputs.mobile, leftOut: inputs.mobileLeftOut)
        case .deploymentHealth: return buildDeploymentHealth(inputs)
        case .aiNarrative, .atAGlance, .needsAttention, .jamfDashboard, .auditAppendix:
            return .omitted("drawn outside the detail groups")
        }
    }

    /// Protect's kind directories sit beside every other snapshot; nil when Protect is off.
    var protectDir: URL? { EnvironmentProfiles.runsProtect(config) ? dataDir : nil }

    // MARK: Group summary lines

    /// The group's headline numbers, "118 titles behind · 12 under 50%". Empty when the
    /// group's sections carry none.
    func groupSummary(
        _ group: HtmlDetailGroup, shown: Set<SectionID>, inputs: Inputs
    ) -> String {
        let f = HtmlSectionFormatters.self
        var parts: [String] = []
        switch group {
        case .security:
            if shown.contains(.securityTiles), let p0 = inputs.p0 {
                parts.append(f.plural(p0, "P0 gap"))
            }
            if shown.contains(.auditEvidence) {
                // Shown only with findings (a left-out section adds nothing here), so with the
                // main audit unread the count is the Platform checks' alone, and the line says so.
                parts.append(f.plural(
                    inputs.auditShown.count,
                    inputs.auditSectionFindings == nil ? "audit finding" : "Platform check finding"))
                if inputs.auditNotRead { parts.append("audit snapshot not read") }
                if inputs.platformAuditNotRead { parts.append("Platform checks not read") }
            }
            if shown.contains(.agentHealth), let low = lowestAgentCoverage(inputs) {
                let partial = BoundedFile.partialSentence(kind: "ea-results") == nil
                    ? "" : ", partial snapshot"
                parts.append("\(low.name) on \(PercentFormat.whole.text(low.pct))\(partial)")
            }
            if shown.contains(.exceptionList) {
                parts.append(f.plural(config.exceptions?.count ?? 0, "exception"))
            }
        case .patching:
            // A title with no measured share is not "behind" or "under 50%": count the measured
            // ones, and say so when none is.
            let measured = inputs.patchStatus.compactMap(patchTitlePct)
            // The patch queue reads `on_other` the same way, over every row: a row without it is
            // counted as not behind in both.
            let behind = inputs.patchStatus.filter { (asInt($0["on_other"]) ?? 0) > 0 }.count
            if !inputs.patchStatus.isEmpty && measured.isEmpty && behind == 0 {
                parts.append("no title measured")
            } else if !inputs.patchStatus.isEmpty {
                parts.append(f.plural(behind, "title") + " behind")
                if !measured.isEmpty {
                    parts.append("\(measured.filter { $0 < 50 }.count) under 50%")
                }
            }
        case .devices:
            let days = Self.staleFigureRule(inputs, configured: config.staleRule).days
            let stale = Self.staleFigure(inputs)
            if let stale {
                var idle = "\(f.plural(stale.count, "Mac")) idle over \(days) days"
                if stale.includingBinaryMissing > 0 {
                    idle += " (includes \(stale.includingBinaryMissing) without the Jamf binary, "
                        + "listed apart)"
                }
                parts.append(idle)
            }
            let gaps = inputs.contactGapCounts.values.reduce(0, +)
            if gaps > 0 { parts.append("\(gaps) with a contact gap") }
            if inputs.binaryMissingCount > 0 && (stale?.includingBinaryMissing ?? 0) == 0 {
                parts.append("\(inputs.binaryMissingCount) without the Jamf binary")
            }
        case .policies:
            if shown.contains(.policyTable) {
                let n = (inputs.policyStatus.first?["config_findings"] as? [Any])?.count ?? 0
                parts.append(f.plural(n, "policy finding"))
            }
            if shown.contains(.profileTable) {
                parts.append(f.plural(inputs.profileStatus?.failures.count ?? 0, "profile")
                    + " failing")
            }
            if shown.contains(.appTable) {
                parts.append(f.plural(inputs.appStatus?.failures.count ?? 0, "app") + " failing")
            }
        case .trends:
            if let latest = inputs.summaries.last {
                let which = inputs.newestSummaryNotRead ? "newest that could be read" : "latest"
                parts.append("\(f.plural(inputs.summaries.count, "day")) of history, "
                    + "\(which) \(latest.date)")
            }
        case .failures:
            let unreadable = inputs.unreadableFailureScans
            let patch = unreadable.contains("patch")
                ? "patch scan could not be read" : "\(inputs.patchFailures.count) patch"
            let update = unreadable.contains("update")
                ? "update scan could not be read"
                : f.plural(inputs.updateFailures.count, "update failure")
            parts.append("\(patch) · \(update)")
        case .breakdowns:
            parts = group.members.filter { shown.contains($0) }.map { $0.title.lowercased() }
        case .mobile:
            if let mobile = inputs.mobile {
                parts = mobileHeadline(mobile, leftOut: inputs.mobileLeftOut)
            }
        }
        return parts.joined(separator: " · ")
    }

    /// The configured security agent with the lowest coverage, as a share of the fleet.
    func lowestAgentCoverage(_ inputs: Inputs) -> (name: String, pct: Double)? {
        agentCoverage(inputs).min { $0.pct < $1.pct }
    }

    /// Each configured agent's coverage over the fleet; an agent no Mac reports has none.
    func agentCoverage(_ inputs: Inputs) -> [(name: String, pct: Double)] {
        guard let rows = inputs.eaRows, !rows.isEmpty else { return [] }
        let total = inputs.agentFleetDevices > 0
            ? inputs.agentFleetDevices : MSCPComplianceService.allDistinctDeviceIds(in: rows).count
        return SecurityAgentCoverage.compute(rows: rows, agents: config.securityAgents ?? [])
            .compactMap { agent -> (name: String, pct: Double)? in
                guard agent.reporting > 0,
                      let pct = SecurityAgentCoverage.percent(
                        installed: agent.installed, fleet: total) else { return nil }
                return (agent.name, pct)
            }
    }
}
