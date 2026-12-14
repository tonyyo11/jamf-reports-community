import SwiftUI

extension OverviewView {
    // MARK: - Sections

    /// v2.5 (macOS 27, opt-in): the daily digest as a plain-language insight.
    /// The card hides itself where `AIInsightCard.isOffered` is false and while
    /// `ai.enabled` is off.
    var aiInsightCard: some View {
        let summaries = trendStore.filteredSummaries
        return AIInsightCard(
            title: L("AI Fleet Insight"),
            idleText: L("Turn today's fleet data into a plain-language summary using on-device intelligence."),
            provenanceText: L("AI-generated from the daily digest — verify against the tiles below."),
            input: summaries.last.map { current in
                Localization.english {
                    .fleet(current: current, previous: summaries.count >= 2
                        ? FleetReportEmitter.priorSummary(summaries, lookbackDays: 1) : nil)
                }
            }
        )
    }

    /// Historical computers-vs-mobile split, straight off the archived daily
    /// summary — Jamf Pro itself has no "how many managed Macs did we have on
    /// <past date>" answer. Demo mode shows the demo fleet and its iPads.
    @ViewBuilder
    var managedDevicesSection: some View {
        if workspace.demoMode {
            managedDevicesTile(
                computers: DemoData.totalDevices,
                mobile: DemoData.mobileDeviceCount,
                formFactors: DemoData.mobileFormFactorCounts,
                spark: DemoData.totalDevicesTrend
            )
        } else if let latest = trendStore.filteredSummaries.last {
            // A fleet with no Macs plots its mobile devices; the Mac series has no points there.
            let sparkMetric: TrendSeries.Metric = latest.totalDevices > 0
                ? .managedDevices : .mobileManaged
            managedDevicesTile(
                computers: latest.totalDevices,
                mobile: latest.mobileDeviceCount,
                formFactors: latest.mobileFormFactorCounts,
                spark: trendStore.values(metric: sparkMetric),
                sparkMetric: sparkMetric
            )
        }
    }

    /// The latest summary's mobile figures; the demo fleet's own in demo mode.
    var mobileSummary: MobileSummary? {
        workspace.demoMode ? DemoData.mobileSummary : trendStore.filteredSummaries.last?.mobile
    }

    var overviewChanges: OverviewChanges? {
        workspace.demoMode
            ? DemoData.overviewChanges(for: workspace.profile, format: percentFormat)
            : trendStore.overviewChanges(format: percentFormat)
    }

    @ViewBuilder
    var changesSection: some View {
        if let changes = overviewChanges {
            let names = Set(agents.map(\.name))
            OverviewChangesCard(
                changes: changes,
                today: workspace.demoMode
                    ? changes.day : SummaryJSONParser.dateFormatter.string(from: Date()),
                // Only an agent with a card here opens; one no longer configured stays text.
                onOpenAgent: { name in if names.contains(name) { drill = .securityAgent(name) } })
        }
    }

    /// The Overview's device-list links; nil where the workspace has no device list.
    static func mobileListQuery(opensDeviceList: Bool) -> DeviceQuery? {
        opensDeviceList ? DeviceQuery(platforms: DevicePlatform.mobile) : nil
    }

    static func devicesTileQuery(opensDeviceList: Bool) -> DeviceQuery? {
        opensDeviceList ? DeviceQuery() : nil
    }

    static func allMacsQuery(opensDeviceList: Bool) -> DeviceQuery? {
        opensDeviceList ? DeviceQuery(platforms: [.macOS]) : nil
    }

    var mobileDevicesSection: some View {
        let latest = trendStore.filteredSummaries.last
        let subtitle = workspace.demoMode
            ? L("Demo fleet") : latest.map { L("Daily summary \(IssuesBlockText.day($0.date))") }
                ?? L("Daily summary")
        return Group {
            if let summary = mobileSummary {
                MobileOverviewCard(
                    summary: summary,
                    formFactors: workspace.demoMode
                        ? DemoData.mobileFormFactorCounts : latest?.mobileFormFactorCounts,
                    subtitle: subtitle,
                    onOpen: Self.mobileListQuery(opensDeviceList: workspace.opensDeviceList)
                        .map { query in { query.open() } },
                    onOpenAudit: {
                        navigate(to: .audit, userInfo: [
                            MobileDevicesSection.userInfoKey: MobileDevicesSection.anchorID])
                    })
            }
        }
    }

    /// The computer count with the optional mobile count beside it — the
    /// app's most basic "how big is the fleet" answer.
    private func managedDevicesTile(
        computers: Int, mobile: Int?, formFactors: [String: Int]?, spark: [Double],
        sparkMetric: TrendSeries.Metric = .managedDevices
    ) -> some View {
        let total = computers + (mobile ?? 0)
        let caption = ScoreCardFigures.devicesCaption(computers: computers, mobile: mobile)

        return StatTile(
            label: L("Devices"),
            value: "\(total)",
            sub: caption,
            sparkValues: showsCardTrendLines ? spark : nil,
            sparkColor: Color(hex: sparkMetric.colorHex),
            action: Self.devicesTileQuery(opensDeviceList: workspace.opensDeviceList)
                .map { query in { query.open() } },
            actionHint: L("Opens Devices, every device in the latest inventory"),
            footer: DevicePlatformBreakdown
                .build(computers: computers, mobile: mobile, formFactors: formFactors)
                .map { AnyView(DevicePlatformBar(breakdown: $0)) }
        )
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// The person's chosen score cards. Rows share one height, so a card with
    /// a caption, or one with no data yet, no longer knocks its neighbours'
    /// tops out of line.
    var statRow: some View {
        EqualHeightTileGrid(minTileWidth: 220) {
            ForEach(offeredScoreCards) { metric in
                let figure = scoreCardFigure(metric)
                // A card with no values is never shown as unhealthy (`isDanger` on none is false;
                // a figure not measured on the judged day is never crossed).
                let hasData = !figure.sparkline.isEmpty
                Button {
                    drill = .metric(metric.rawValue)
                } label: {
                    scoreCard(figure)
                        .modifier(StatTileHealthModifier(figure: figure))
                        .drillDownChrome()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(metricDetailTitle(metric)) details")
                // With no value, the hover says what the card needs instead.
                .help(hasData
                      ? "Open \(metricDetailTitle(metric)) details" : metric.dataRequirement)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The selection without the cards the security policy or the environment's device types
    /// leave out (on a mobile-only environment with none left, the mobile defaults). The stored
    /// selection is not edited, so a card returns with its control or its devices.
    var offeredScoreCards: [TrendSeries.Metric] { workspace.shownScoreCards }

    /// Two figures on different definitions (the score's basis, proxy against benchmark
    /// compliance, the patch basis) have no change between them.
    private func scoreCardComparable(_ metric: TrendSeries.Metric) -> Bool {
        workspace.demoMode || trendStore.latestValuesComparable(metric: metric)
    }

    private func scoreCardFigure(_ metric: TrendSeries.Metric) -> ScoreCardFigure {
        ScoreCardFigures.make(
            metric: metric,
            points: workspace.demoMode ? [] : trendStore.currentPoints(metric: metric),
            demoValues: workspace.demoMode
                ? DemoData.trends(for: workspace.profile)[metric] ?? [] : nil,
            comparable: scoreCardComparable(metric), labels: metricLabelInputs,
            format: percentFormat, staleRule: workspace.configState.staleRule,
            crossed: ScoreCardFigures.crossedRow(for: metric, in: health))
    }

    private func scoreCard(_ figure: ScoreCardFigure) -> some View {
        // Two lines hold "Security Score (Weighted)" or "CrowdStrike Falcon
        // Installed" at 220 pt and the default text size; the row shares its
        // tallest tile's height, so a wrapped title stays aligned. The compliance
        // title is the operator's baseline label, often one long audit-plist file name
        // with no break to wrap at; it takes one line so its figure stays level with
        // its neighbours, and the tooltip carries the whole name.
        return StatTile(figure: figure, showsTrendLine: showsCardTrendLines)
            .help(figure.title)
            // The label can be an operator-configured string (compliance baseline
            // name, EDR agent name) with no length guarantee — in the field these
            // are sometimes a raw audit-plist filename — so past two lines it elides
            // rather than growing the row. The caption keeps to one line.
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// Lines a score card's title may take: two for the fixed titles, one for the compliance
    /// card, whose title is whatever the operator named the baseline.
    static func scoreCardLabelLineLimit(for metric: TrendSeries.Metric) -> Int {
        metric == .compliance ? 1 : 2
    }
}

// The AI insight card needs macOS 27 and a live profile, and Workspace Status a real
// workspace, so neither shows in demo mode and neither has a preview. "Since last collect" is
// previewed in OverviewChangesCard.swift: Xcode's preview JIT crashed in `changesSection`'s
// Optional card, which the hosted-view tests draw without trouble.
#if DEBUG
#Preview("Overview: Devices") { overviewSectionPreview(.managedDevices) }
#Preview("Overview: Mobile Devices") { overviewSectionPreview(.mobileDevices) }
#Preview("Overview: Score Cards") { overviewSectionPreview(.scoreCards) }
#endif
