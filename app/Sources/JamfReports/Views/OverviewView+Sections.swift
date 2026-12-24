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
        if let lens = workspace.platformLens {
            lensDevicesTile(lens)
        } else if workspace.demoMode {
            managedDevicesTile(
                computers: DemoData.totalDevices,
                mobile: demoFleet.mobileCount,
                formFactors: demoFleet.mobileFormFactorCounts,
                spark: DemoData.totalDevicesTrend
            )
        } else if let latest = trendStore.filteredSummaries.last {
            // A fleet with no Macs plots its mobile devices; the Mac series has no points there.
            // The series also drops a day whose kept count is zero (`TrendStore.trendValue`), so
            // a fleet whose Macs the scope left out has none either, until that reads the same
            // Mac-presence rule (`EnvironmentComposition.hasMacs`).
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

    /// What the demo fleet counts under the setting in memory; every demo read below takes it.
    var demoFleet: DemoData.ScopedFleet { DemoData.scoped(workspace.demoFleetScope) }

    /// The latest summary's mobile figures; the demo fleet's own in demo mode.
    var mobileSummary: MobileSummary? {
        workspace.demoMode ? demoFleet.mobileSummary : trendStore.filteredSummaries.last?.mobile
    }

    /// What the Mobile Devices section reads: the chosen mobile platform's own entry of
    /// `mobileSummary` (same type), or the whole pool with no choice.
    var shownMobileSummary: MobileSummary? {
        guard let lens = workspace.platformLens, lens != .macOS else { return mobileSummary }
        return mobileSummary?.platforms?[lens.rawValue]
    }

    var overviewChanges: OverviewChanges? {
        workspace.demoMode
            ? DemoData.overviewChanges(
                for: workspace.profile, format: percentFormat, scope: workspace.demoFleetScope)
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
    static func mobileListQuery(
        opensDeviceList: Bool, platforms: Set<DevicePlatform> = DevicePlatform.mobile
    ) -> DeviceQuery? {
        opensDeviceList ? DeviceQuery(platforms: platforms) : nil
    }

    /// With a platform chosen the tile opens that platform's devices and carries the count it
    /// shows, so the list can state any difference from it.
    static func devicesTileQuery(
        opensDeviceList: Bool, lens: DevicePlatform? = nil, count: Int? = nil
    ) -> DeviceQuery? {
        guard opensDeviceList else { return nil }
        guard let lens else { return DeviceQuery() }
        return DeviceQuery(
            platforms: [lens], shown: count.map { ShownFigure(count: $0, figure: .fleet) })
    }

    static func allMacsQuery(opensDeviceList: Bool) -> DeviceQuery? {
        // The distribution above counts every Mac whatever the switch says, as its rows do.
        opensDeviceList ? DeviceQuery(platforms: [.macOS], listsWholeFleet: true) : nil
    }

    var mobileDevicesSection: some View {
        let latest = trendStore.filteredSummaries.last
        let subtitle = workspace.demoMode
            ? L("Demo fleet") : latest.map { L("Daily summary \(IssuesBlockText.day($0.date))") }
                ?? L("Daily summary")
        let lens = workspace.platformLens
        let forms = workspace.demoMode
            ? demoFleet.mobileFormFactorCounts : latest?.mobileFormFactorCounts
        let platforms = lens.map { [$0] } ?? DevicePlatform.mobile
        return Group {
            if let summary = shownMobileSummary {
                MobileOverviewCard(
                    summary: summary,
                    formFactors: lens.map { OverviewLens.formFactors(forms, lens: $0) } ?? forms,
                    subtitle: subtitle,
                    onOpen: Self.mobileListQuery(
                        opensDeviceList: workspace.opensDeviceList, platforms: platforms)
                        .map { query in { query.open() } },
                    onOpenAudit: {
                        navigate(to: .audit, userInfo: [
                            MobileDevicesSection.userInfoKey: MobileDevicesSection.anchorID])
                    },
                    platforms: platforms)
            }
        }
    }

    /// The Devices tile narrowed to one platform: its count from the summary's per-platform
    /// figures (the Macs for macOS), its spark line the matching managed line, and no platform
    /// bar, which would show the whole fleet.
    private func lensDevicesTile(_ lens: DevicePlatform) -> some View {
        let count = OverviewLens.devicesCount(
            lens: lens,
            totalDevices: workspace.demoMode
                ? DemoData.totalDevices : trendStore.filteredSummaries.last?.totalDevices,
            platforms: mobileSummary?.platforms)
        let sparkMetric: TrendSeries.Metric = lens == .macOS
            ? .managedDevices : .mobilePlatform(lens.rawValue, .managed)
        let spark = workspace.demoMode
            ? DemoData.trends(
                for: workspace.profile, scope: workspace.demoFleetScope)[sparkMetric] ?? []
            : trendStore.values(metric: sparkMetric)
        return StatTile(
            label: L("Devices"),
            value: count.map(String.init) ?? "--",
            sub: L("\(LShown(lens.rawValue)) only"),
            sparkValues: showsCardTrendLines ? spark : nil,
            sparkColor: Color(hex: sparkMetric.colorHex),
            action: Self.devicesTileQuery(
                opensDeviceList: workspace.opensDeviceList, lens: lens, count: count)
                .map { query in { query.open() } },
            actionHint: L("Opens Devices, \(LShown(lens.rawValue)) devices in the latest inventory")
        )
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// The computer count with the optional mobile count beside it — the
    /// app's most basic "how big is the fleet" answer.
    private func managedDevicesTile(
        computers: Int, mobile: Int?, formFactors: [String: Int]?, spark: [Double],
        sparkMetric: TrendSeries.Metric = .managedDevices
    ) -> some View {
        let total = computers + (mobile ?? 0)
        let caption = ScoreCardFigures.devicesCaption(computers: computers, mobile: mobile)
        let platforms = DevicePlatformBreakdown
            .build(computers: computers, mobile: mobile, formFactors: formFactors)

        return StatTile(
            label: L("Devices"),
            value: "\(total)",
            sub: caption,
            sparkValues: showsCardTrendLines ? spark : nil,
            sparkColor: Color(hex: sparkMetric.colorHex),
            action: Self.devicesTileQuery(opensDeviceList: workspace.opensDeviceList)
                .map { query in { query.open() } },
            actionHint: L("Opens Devices, every device in the latest inventory"),
            footer: platforms.map { AnyView(DevicePlatformBar(breakdown: $0)) },
            footerLabel: platforms.map { L("Devices by platform: \($0.spokenText)") }
        )
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// The person's chosen score cards. Rows share one height, so a card with
    /// a caption, or one with no data yet, no longer knocks its neighbours'
    /// tops out of line.
    var statRow: some View {
        EqualHeightTileGrid(minTileWidth: 220) {
            ForEach(lensCards.cards) { card in
                let metric = card.drawn
                let figure = scoreCardFigure(metric)
                // A card with no values is never shown as unhealthy (`isDanger` on none is false;
                // a figure not measured on the judged day is never crossed).
                let hasData = !figure.sparkline.isEmpty
                Button {
                    drill = .metric(metric)
                } label: {
                    scoreCard(figure, note: card.note)
                        .modifier(StatTileHealthModifier(figure: figure))
                        .drillDownChrome()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(metricDetailTitle(metric)) details")
                // With no value, the hover says what the card needs instead.
                .help(hasData
                      ? L("Open \(metricDetailTitle(metric)) details") : metric.dataRequirement)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The selection without the cards the security policy or the environment's device types
    /// leave out (on a mobile-only environment with none left, the mobile defaults). The stored
    /// selection is not edited, so a card returns with its control or its devices.
    var offeredScoreCards: [TrendSeries.Metric] { workspace.shownScoreCards }

    /// The cards under the platform choice, read by `statRow` and the "Not shown for" line
    /// alike so what is drawn and what is named never disagree. The swap happens here, after
    /// `shownScoreCards`: nothing a lens makes reaches the stored selection.
    var lensCards: OverviewLens.Result {
        OverviewLens.cards(
            shown: offeredScoreCards, lens: workspace.platformLens, offered: lensOffered)
    }

    /// The chosen mobile platform's lines the Trends picker would offer (`TrendMetricOffer`),
    /// so a card swaps only to a line that platform has a series for.
    private var lensOffered: Set<TrendSeries.Metric> {
        guard let lens = workspace.platformLens, lens != .macOS else { return [] }
        return Set(TrendMetricOffer.offered(
            candidates: TrendMetricGroups.platformLines(
                for: [TrendPlatform(key: lens.rawValue, devices: 0)]),
            demoMode: workspace.demoMode, isSchool: workspace.isSchoolWorkspace,
            storeOffers: { trendStore.offers($0) }, hasMSCPBandHistory: false,
            hasPoints: { !metricValues($0).isEmpty }))
    }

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
                ? DemoData.trends(
                    for: workspace.profile, scope: workspace.demoFleetScope)[metric] ?? [] : nil,
            comparable: scoreCardComparable(metric), labels: metricLabelInputs,
            format: percentFormat,
            staleRule: Self.countedStaleRule(
                in: trendStore.filteredSummaries, configured: workspace.configState.staleRule,
                demoMode: workspace.demoMode),
            crossed: ScoreCardFigures.crossedRow(for: metric, in: health),
            unaged: Self.unagedMacs(
                in: trendStore.filteredSummaries, demoMode: workspace.demoMode))
    }

    private func scoreCard(_ figure: ScoreCardFigure, note: OverviewLens.Note? = nil) -> some View {
        // Two lines hold "Security Score (Weighted)" or "CrowdStrike Falcon
        // Installed" at 220 pt and the default text size; the row shares its
        // tallest tile's height, so a wrapped title stays aligned. The compliance
        // title is the operator's baseline label, often one long audit-plist file name
        // with no break to wrap at; it takes one line so its figure stays level with
        // its neighbours, and the tooltip carries the whole name.
        // The note leads and the figure's own caption (its day, or the level it crossed) follows.
        let caption = note.map {
            [$0.text, figure.subText].compactMap { $0 }.joined(separator: " · ")
        }
        // The caption keeps to one line and elides, so the tooltip carries all of it.
        return StatTile(figure: figure, caption: caption, showsTrendLine: showsCardTrendLines)
            .help([figure.title, caption ?? figure.subText].compactMap { $0 }
                .joined(separator: "\n"))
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
#Preview("Overview: Active card, Macs not counted") { activeCardNotCountedPreview() }
#Preview("Overview: Active detail hint") { activeDetailHintPreview() }

/// The Active card for a day whose ages leave Macs uncounted (no usable date or Jamf binary),
/// which the demo fleet never does, so "Overview: Score Cards" never shows the caption. Each tile
/// has its own two days of `staleAges` (12 stale of 524 Macs), so the figure and the caption come
/// from `unagedMacs` as in a live workspace: none, one and three Macs not counted. Tile layout in
/// the 285 pt of the two-column grid at `minSupportedWidth` (`LocalizationLayoutTests` draws it in
/// every language); the Button and the health chrome the Overview adds are not drawn.
@MainActor
func activeCardNotCountedPreview() -> some View {
    let rule = StaleRule(days: 30)
    func day(_ date: String, stale: Int, unaged: Int) -> DailySummary {
        let json = """
            {"days": {"2": \(524 - stale - unaged)}, "older": \(stale), "flagged": 0, "future": 0, \
            "binaryMissing": {}, "undated": \(unaged)}
            """
        return DailySummary(
            date: date, totalDevices: 524, fileVaultPct: nil, compliancePct: nil, staleCount: stale,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            staleRule: RecordedStaleRule(rule),
            staleAges: try? JSONDecoder().decode(StaleAgeCounts.self, from: Data(json.utf8)))
    }
    let labels = MetricLabelInputs(
        benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
    func tile(unaged: Int) -> some View {
        let days = [day("2026-10-01", stale: 10, unaged: unaged),
                    day("2026-10-02", stale: 12, unaged: unaged)]
        let store = TrendStore(summaries: days, range: .all)
        let figure = ScoreCardFigures.make(
            metric: .activeDevices, points: store.currentPoints(metric: .activeDevices),
            demoValues: nil, comparable: true, labels: labels, format: .standard,
            staleRule: rule, unaged: days.last?.unagedMacs)
        return StatTile(figure: figure, showsTrendLine: true)
            .help([figure.title, figure.subText].compactMap { $0 }.joined(separator: "\n"))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: 285)
    }
    return VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top, spacing: 12) {
            tile(unaged: 0)
            tile(unaged: 1)
        }
        tile(unaged: 3)
    }
    .padding(16)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, alignment: .leading)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// The line under the Active drill-down's chart at `minSupportedWidth`: the hint beside the
/// buttons `relatedDestinations` gives it, inside the detail page's side padding. The four
/// hints are a day that counted only Macs with a date (the first two) and one that counted every
/// Mac not stale, each under the default basis and a custom one. It repeats the row's `HStack`
/// and footnote style from `metricDetail`, so a change to either is made in both.
@MainActor
func activeDetailHintPreview() -> some View {
    let rules = [StaleRule(days: 30), StaleRule(days: 30, basis: [.checkIn, .contact])]
    let buttons = OverviewView.relatedDestinations(for: .activeDevices, shown: 512)
    return VStack(alignment: .leading, spacing: 16) {
        ForEach([true, false], id: \.self) { dated in
            ForEach(rules.indices, id: \.self) { index in
                HStack {
                    Text(OverviewView.activeDevicesHint(rule: rules[index], dated: dated))
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(.standard))
                    Spacer()
                    ForEach(buttons) { destination in
                        PNPButton(
                            title: destination.title, icon: destination.tab.sfSymbol, size: .sm
                        ) {}
                    }
                }
            }
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .padding(.vertical, 16)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, alignment: .leading)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
