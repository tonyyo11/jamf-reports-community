import SwiftUI

extension OverviewView {
    // MARK: - Layout

    private var plannedSections: [PlannedSection] {
        OverviewLayout.plan(
            layout: workspace.overviewLayout, composition: workspace.environmentComposition,
            hasJamfPro: workspace.environmentProducts.has(.jamfPro),
            demoMode: workspace.demoMode, aiSupported: ModelAvailability.platformSupported)
    }

    /// Visible sections that exist in this mode: the AI card needs macOS 27 and
    /// a live profile, and Workspace Status describes a real workspace.
    private var shownSections: [OverviewSection] {
        plannedSections.filter(\.availability.isShown).map(\.section)
    }

    /// `shownSections` without what a platform choice leaves out (`OverviewLayout.leavesOut`),
    /// and without the score cards when it leaves out every one of them. Dropped here, the one
    /// list `sectionRows` and `sectionView` read, so no half-width slot is left empty.
    private var renderedSections: [OverviewSection] {
        let lens = workspace.platformLens
        let cards = lensCards
        let noCardsLeft = lens != nil && cards.cards.isEmpty && !cards.leftOut.isEmpty
        return shownSections.filter {
            !OverviewLayout.leavesOut($0, lens: lens) && !($0 == .scoreCards && noCardsLeft)
        }
    }

    /// One line under the header naming what the platform choice left out, so a missing
    /// section or card reads as left out, not lost.
    @ViewBuilder
    var lensNotShownLine: some View {
        if let lens = workspace.platformLens, let line = OverviewLens.notShownLine(
            lens: lens, sections: shownSections,
            cards: shownSections.contains(.scoreCards) ? lensCards.leftOut.count : 0) {
            Text(line)
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One line per section the Overview does not draw, with the reason.
    var notShownLines: [String] {
        plannedSections.compactMap { planned in
            guard let reason = planned.availability.reason else { return nil }
            return L("\(planned.section.title): \(reason)")
        }
    }

    /// The sections this Overview leaves out, so a missing one reads as left out, not lost.
    @ViewBuilder
    var notShownList: some View {
        let lines = notShownLines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Not shown here").fontWeight(.semibold)
                ForEach(lines, id: \.self) { Text($0) }
            }
            .font(.caption)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    /// Two adjacent half-width sections share a row, but only when both have
    /// content: a notice is a thin full-width line.
    var sectionRows: [[OverviewSection]] {
        OverviewLayout.rows(renderedSections) { section in
            section.isHalfWidth && unavailableReason(section) == nil
        }
    }

    /// A pair too wide for the page stacks: side by side at the minimum width, the macOS
    /// legend and the rule bars were squeezed to nothing. Side by side, the row is as
    /// tall as its taller card and both cards fill it, so their bottoms line up.
    @ViewBuilder
    func sectionRow(_ row: [OverviewSection]) -> some View {
        if row.count == 2 {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Theme.Metrics.sectionColumnGap) {
                    sectionView(row[0]).frame(maxWidth: .infinity, maxHeight: .infinity)
                    sectionView(row[1]).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: Theme.Metrics.sectionGap) {
                    sectionView(row[0])
                    sectionView(row[1])
                }
            }
        } else if let section = row.first {
            sectionView(section)
        }
    }

    @ViewBuilder
    private func sectionView(_ section: OverviewSection) -> some View {
        if isLoadingLive(section) {
            loadingNotice(section)
        } else if let why = unavailableReason(section) {
            unavailableNotice(section, why)
        } else {
            switch section {
            case .aiInsight: aiInsightCard
            case .changes: allPlatformsCaptioned { changesSection }
            case .managedDevices: managedDevicesSection
            case .mobileDevices: mobileDevicesSection
            case .scoreCards: statRow
            case .osDistribution: osDistributionCard
            case .topFailingRules: failingRulesCard
            case .securityAgents: securityAgents
            case .recentActivity: allPlatformsCaptioned { recentActivity }
            case .workspaceStatus: liveWorkspaceState
            }
        }
    }

    /// A section a platform choice leaves unchanged says so beneath it. (The AI card hides
    /// itself where its model is off, so a caption there would label nothing, and it has none.)
    @ViewBuilder
    private func allPlatformsCaptioned<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        AllPlatformsCaptioned(lensed: workspace.platformLens != nil, content: content)
    }

    /// Why a section has nothing to show on this profile; nil when it has.
    /// Demo mode always has content.
    func unavailableReason(_ section: OverviewSection) -> OverviewUnavailable? {
        if section == .scoreCards {
            if workspace.selectedScoreCards.isEmpty {
                return OverviewUnavailable(reason: OverviewUnavailable.noScoreCardsSelected)
            }
            if offeredScoreCards.isEmpty {
                return OverviewUnavailable(
                    reason: OverviewUnavailable.noScoreCardApplies,
                    remedy: .config)
            }
        }
        guard !workspace.demoMode else { return nil }
        // A refused data folder refuses a collect too: the folder is why a card is empty.
        let folder = AutomationHealthModel.shared.dataFolderRefusal.map {
            SourcesView.dataFolderNotUsedText(
                $0, doctorAvailable: workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
                    .isVisible(.audit))
        }
        switch section {
        case .managedDevices:
            return trendStore.filteredSummaries.isEmpty
                ? OverviewUnavailable(
                    reason: folder ?? L("No daily summary yet. A collect writes one."))
                : nil
        case .mobileDevices:
            return shownMobileSummary == nil
                ? OverviewUnavailable(
                    reason: folder
                        ?? L("The latest daily summary has no mobile figures yet. A collect writes them."))
                : nil
        case .osDistribution, .topFailingRules, .securityAgents, .recentActivity:
            return liveLoaded ? live.unavailable[section] : nil
        case .changes:
            return overviewChanges == nil
                ? OverviewUnavailable(
                    reason: folder ?? OverviewUnavailable.noComparisonYet)
                : nil
        case .scoreCards, .aiInsight, .workspaceStatus:
            return nil
        }
    }

    private func isLoadingLive(_ section: OverviewSection) -> Bool {
        !workspace.demoMode && !liveLoaded && OverviewLiveData.sections.contains(section)
    }

    /// A section that cannot fill: what it needs, the screen that fixes it, and
    /// a quick way to hide it for good.
    private func unavailableNotice(
        _ section: OverviewSection, _ why: OverviewUnavailable
    ) -> some View {
        Card(padding: Theme.Metrics.noticePad) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: section.sfSymbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.Colors.fgMuted)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(section.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Text(why.reason)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if section == .scoreCards {
                    PNPButton(title: L("Customize"), icon: "slider.horizontal.3", size: .sm) {
                        showCustomize = true
                    }
                } else if let tab = why.remedy {
                    PNPButton(title: L("Open \(tab.label)"), icon: tab.sfSymbol, size: .sm) {
                        navigate(to: tab)
                    }
                }
                Button {
                    workspace.overviewLayout.setVisible(section, false)
                } label: {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide \(section.title). Customize brings it back.")
                .accessibilityLabel("Hide \(section.title)")
            }
        }
    }

    private func loadingNotice(_ section: OverviewSection) -> some View {
        Card(padding: Theme.Metrics.noticePad) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading \(section.title)")
                Text("Loading \(section.title)…")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    // MARK: - Live data

    /// Visible data-driven sections: what the live read covers.
    private var visibleLiveSections: Set<OverviewSection> {
        // Before the platform choice: a choice must not drop a section's read and refetch it.
        Set(shownSections).intersection(OverviewLiveData.sections)
    }

    var liveTaskID: String {
        let sections = visibleLiveSections.map(\.rawValue).sorted().joined(separator: ",")
        return Self.liveTaskKey(
            health: workspace.overviewHealthLoadKey, loaded: workspace.summariesLoaded,
            sections: sections)
    }

    /// The live read's id: `health` is the key the other screens reload on, so a save in Config
    /// or the end of a collect reads the saved scope and the sections again.
    static func liveTaskKey(health: String, loaded: Bool, sections: String) -> String {
        "\(health)|\(loaded)|\(sections)"
    }

    /// Reads the data-driven sections off the main thread, in the calling task:
    /// `.task(id:)` cancels a read whose profile or sections went out of date.
    func loadLiveSectionsOffMain() async {
        // The summaries say which sections this environment has; reading before they load
        // would start the Mac sections' reads on a mobile-only workspace and then drop them.
        guard !workspace.demoMode, workspace.summariesLoaded else { return }
        let ticket = liveReads.begin()
        let profile = workspace.profile
        let sections = visibleLiveSections
        let data: OverviewLiveData
        do {
            // An unreadable config.yaml counts the whole fleet (the read logs it); the screen says so.
            // A read that outlived its profile must not become another workspace's note.
            guard let scope = await ScreenLoad.scope(
                of: workspace,
                stillCurrent: {
                    profile == workspace.profile && !workspace.demoMode && liveReads.isLatest(ticket)
                }
            ) else { return }
            savedScope = scope
            data = try await OverviewLiveDataLoader.load(
                profile: profile, sections: sections, scope: scope)
        } catch {
            // Only cancellation is thrown; the read that replaced this one paints.
            return
        }
        // A read started before a profile switch or a Customize change must not paint:
        // the refresh paths run in plain Tasks that `.task(id:)` does not cancel.
        guard !Task.isCancelled, profile == workspace.profile, !workspace.demoMode,
              sections == visibleLiveSections, liveReads.isLatest(ticket) else { return }
        live = data
        liveLoaded = true
    }

    // Demo and live share one set of cards; these pick the source.

    var osRows: [OSDistribution] {
        workspace.demoMode ? DemoData.osDistribution : live.osDistribution
    }

    /// The card's slices: with Settings' grouping on (the default) the small versions become
    /// one grey "Other" slice. The detail view and the versions count keep every version.
    var osCardRows: [OSDistribution] {
        guard groupsSmallOSVersions else { return osRows }
        let (shown, rest) = OSVersionName.grouped(osRows, version: \.version, count: \.count)
        guard !rest.isEmpty else { return shown }
        return shown + [OSDistribution(
            version: rest.count == 1 ? L("Other (1 version)") : L("Other (\(rest.count) versions)"), count: rest.reduce(0) { $0 + $1.count },
            pct: rest.reduce(0) { $0 + $1.pct }, colorHex: ChartPalette.neutralHex, current: false)]
    }

    /// Percent of Macs on their major's newest release; nil when unknown.
    var osCurrentShare: Double? {
        guard workspace.demoMode else { return live.osCurrentShare }
        return DemoData.osDistribution.filter(\.current).reduce(0) { $0 + $1.pct }
    }

    var osDeviceCount: Int {
        workspace.demoMode
            ? DemoData.osDistribution.reduce(0) { $0 + $1.count } : live.osDeviceCount
    }

    var osVersionCount: Int {
        workspace.demoMode ? DemoData.osDistribution.count : live.osVersionCount
    }

    var failingRules: [FailingRule] {
        workspace.demoMode ? DemoData.topFailingRules : live.failingRules
    }

    var failingRuleTotal: Int {
        workspace.demoMode ? DemoData.topFailingRules.count : live.failingRuleCount
    }

    /// `charts.story: annotated`: how much of every failure the rules shown hold.
    var failingRulesConcentration: String? {
        guard workspace.chartStory.annotates else { return nil }
        let total = workspace.demoMode
            ? DemoData.topFailingRules.reduce(0) { $0 + $1.fails } : live.failingRuleFailures
        return Self.concentrationText(shown: failingRules.prefix(Self.failingRulesShown).map(\.fails),
                                      ruleCount: failingRuleTotal,
                                      totalFailures: total, format: percentFormat)
    }

    /// "The top 5 of 41 failing rules hold 62.0% of all failures."; nil when every rule is
    /// shown, so the share would be all of them.
    nonisolated static func concentrationText(
        shown: [Int], ruleCount: Int, totalFailures: Int, format: PercentFormat
    ) -> String? {
        guard !shown.isEmpty, ruleCount > shown.count, totalFailures > 0 else { return nil }
        let share = Double(shown.reduce(0, +)) / Double(totalFailures) * 100
        return L("The top \(shown.count) of \(ruleCount) failing rules hold \(format.text(share)) of all failures.")
    }

    var failingRulesLabel: String {
        if !workspace.demoMode, !live.failingRulesLabel.isEmpty { return live.failingRulesLabel }
        return workspace.complianceBenchmarkLabel ?? L("Compliance Benchmark")
    }

    /// The Macs the failing-rules card counted: the demo fleet, or live, the
    /// Macs whose results it read.
    var failingRulesMacCount: Int {
        workspace.demoMode ? DemoData.totalDevices : live.failingRulesReportingMacs
    }

    var agents: [SecurityAgent] {
        guard !workspace.demoMode else { return DemoData.securityAgents }
        return Self.agentCards(
            live.agents, overFleet: overviewWholeFleetCount,
            edrSeries: trendStore.currentPoints(metric: .edrAgent).map(\.value),
            workspace: workspace)
    }

    /// The live agent cards, named from the configured list as the pickers and score rows are.
    static func agentCards(
        _ agents: [SecurityAgent], overFleet fleet: Int, edrSeries: [Double],
        workspace: WorkspaceStore
    ) -> [SecurityAgent] {
        OverviewLiveDataLoader.agents(
            agents, overFleet: fleet, edrAgentName: workspace.edrAgentName, edrSeries: edrSeries,
            agentNames: workspace.configuredAgentNames)
    }

    var recentRows: [RecentDeviceRow] {
        workspace.demoMode
            ? DemoData.deviceSample.map(RecentDeviceRow.init(demo:))
            : live.recentDevices
    }
}
