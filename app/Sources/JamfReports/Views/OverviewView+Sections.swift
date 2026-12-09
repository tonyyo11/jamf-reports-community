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
                spark: DemoData.totalDevicesTrend
            )
        } else if let latest = trendStore.filteredSummaries.last {
            // A fleet with no Macs plots its mobile devices; the Mac series has no points there.
            let sparkMetric: TrendSeries.Metric = latest.totalDevices > 0
                ? .managedDevices : .mobileManaged
            managedDevicesTile(
                computers: latest.totalDevices,
                mobile: latest.mobileDeviceCount,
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
        workspace.demoMode ? DemoData.overviewChanges
            : trendStore.overviewChanges(format: percentFormat)
    }

    @ViewBuilder
    var changesSection: some View {
        if let changes = overviewChanges {
            OverviewChangesCard(
                changes: changes,
                today: workspace.demoMode
                    ? changes.day : SummaryJSONParser.dateFormatter.string(from: Date()))
        }
    }

    var mobileDevicesSection: some View {
        let latest = trendStore.filteredSummaries.last
        let subtitle = workspace.demoMode
            ? L("Demo fleet") : latest.map { L("Daily summary \(FleetInsightInput.safeDate($0.date))") }
                ?? L("Daily summary")
        return Group {
            if let summary = mobileSummary {
                MobileOverviewCard(
                    summary: summary,
                    formFactors: workspace.demoMode
                        ? DemoData.mobileFormFactorCounts : latest?.mobileFormFactorCounts,
                    subtitle: subtitle,
                    onOpen: { navigate(to: .mobileFleet) },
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
        computers: Int, mobile: Int?, spark: [Double],
        sparkMetric: TrendSeries.Metric = .managedDevices
    ) -> some View {
        let total = computers + (mobile ?? 0)
        let computerLabel = (computers == 1 ? L("\(computers) computer") : L("\(computers) computers"))
        // No Macs: the caption names the mobile devices alone, not "0 computers".
        let caption = computers == 0 && mobile != nil
            ? L("\(mobile ?? 0) mobile")
            : mobile.map { L("\(computerLabel) · \($0) mobile") } ?? computerLabel

        return StatTile(
            label: L("Devices"),
            value: "\(total)",
            sub: caption,
            sparkValues: spark,
            sparkColor: Color(hex: sparkMetric.colorHex),
            // The total adds mobile devices, which Computers does not list, so only a fleet
            // with none opens there.
            action: mobile == nil ? { navigate(to: .devices, userInfo: DevicesView.DeviceFilter.all.navigationUserInfo()) } : nil,
            actionHint: L("Opens Computers, every Mac in the latest inventory")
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
                let hasData = !metricValues(metric).isEmpty
                let isDanger = hasData && Self.tileIsDanger(
                    metric: metric, values: metricValues(metric),
                    comparable: scoreCardComparable(metric), format: percentFormat)
                Button {
                    drill = .metric(metric.rawValue)
                } label: {
                    scoreCard(for: metric)
                        .modifier(StatTileHealthModifier(isDanger: isDanger))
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

    static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter
    }()

    /// "Aug 20" — short by design; the tile caption has little room and the
    /// year is only ambiguous for comparisons more than a year stale, which
    /// the freshness banner already flags.
    static var comparisonDateFormatter: DateFormatter {
        {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.setLocalizedDateFormatFromTemplate(L("MMMd"))
            return f
        }()
    }

    private func scoreCard(for metric: TrendSeries.Metric) -> some View {
        // points(), not values(): the delta compares the two most recent
        // samples, and the tile has to name WHICH day the older one is. That
        // date is per-metric, not global — points() compactMaps away days where
        // this metric was unmeasured, so Active Devices can be comparing
        // against a different day than FileVault in the same render.
        let points: [TrendPoint] = workspace.demoMode ? [] : trendStore.currentPoints(metric: metric)
        let values: [Double] = workspace.demoMode ?
            (DemoData.trends(for: workspace.profile)[metric] ?? []) :
            points.map(\.value)
        let comparisonDate: Date? = points.count >= 2 ? points[points.count - 2].date : nil

        let lastValue = values.last
        let current = lastValue ?? 0
        let prev = values.count > 1 ? values[values.count - 2] : current
        let comparable = scoreCardComparable(metric)
        let diff = comparable ? current - prev : 0

        let valueStr: String = {
            guard let val = lastValue else { return "--" }
            if metric.unit == "%" {
                return percentFormat.text(val)
            } else {
                return "\(Int(val))"
            }
        }()

        let deltaStr: String = {
            guard lastValue != nil, values.count >= 2 else { return L("No Data") }
            guard comparable else { return L("Not comparable") }
            let absDiff = abs(diff)
            // A change that rounds to nothing reads "±0", as the Trends pills do.
            if metric.unit == "%" {
                let shown = percentFormat.roundedChange(
                    percentFormat.rounded(current) - percentFormat.rounded(prev))
                guard shown != 0 else { return "±0" }
                return "\(shown > 0 ? "+" : "−")\(percentFormat.changeNumberText(abs(shown)))pp"
            } else {
                guard absDiff.rounded() != 0 else { return "±0" }
                return "\(diff > 0 ? "+" : "−")\(Int(absDiff.rounded()))"
            }
        }()

        let trend = Self.tileTrend(metric: metric, previous: prev, current: current,
                                   comparable: comparable && lastValue != nil,
                                   format: percentFormat)

        // DRAFT — needs visual verification. Two captions share this line:
        // the Active Devices clarification (redefined 2.6 to exclude stale
        // devices, so it is not the same count as Managed Devices), and the
        // delta's comparison date.
        //
        // The date is spelled out rather than described as "week over week"
        // because the comparison is against the previous COLLECT, not a fixed
        // period: a missed run makes the gap days or weeks, and the Trends
        // range the operator picked does not change which day it lands on.
        // Naming the day is both shorter and true.
        //
        // A card with no value says so rather than showing a bare "--".
        let subText: String? = {
            guard lastValue != nil else { return L("Not reported by this profile") }
            var parts: [String] = []
            if metric == .activeDevices {
                parts.append(workspace.configState.staleRule.checkedInLabel(shortUnit: true))
            }
            if values.count >= 2, let comparisonDate {
                parts.append(L("vs \(Self.comparisonDateFormatter.string(from: comparisonDate))"))
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        let title = metricDetailTitle(metric)
        return StatTile(
            label: title,
            value: valueStr,
            sub: subText,
            delta: values.count >= 2 ? deltaStr : nil,
            deltaTrend: trend,
            sparkValues: values,
            sparkColor: Color(hex: metric.colorHex),
            fillsHeight: true,
            // Two lines hold "Security Score (Weighted)" or "CrowdStrike Falcon
            // Installed" at 220 pt and the default text size; the row shares its
            // tallest tile's height, so a wrapped title stays aligned. The compliance
            // title is the operator's baseline label, often one long audit-plist file name
            // with no break to wrap at; it takes one line so its figure stays level with
            // its neighbours, and the tooltip carries the whole name.
            labelLineLimit: Self.scoreCardLabelLineLimit(for: metric),
            // A share or score plots on 0-100, so a small move stays small.
            sparkDomain: metric.unit == "%" ? 0...100 : nil
        )
        .help(title)
        // The label can be an operator-configured string (compliance baseline
        // name, EDR agent name) with no length guarantee — in the field these
        // are sometimes a raw audit-plist filename — so past two lines it elides
        // rather than growing the row. The caption keeps to one line.
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// The tile's good/bad verdict, from the same rule as the Trends hero (`TrendChange`,
    /// `Metric.polarity`): a metric with no good direction, or no comparison, is flat.
    static func tileTrend(
        metric: TrendSeries.Metric, previous: Double, current: Double, comparable: Bool,
        format: PercentFormat
    ) -> StatTile.Trend {
        guard comparable else { return .flat }
        switch TrendChange(metric: metric, first: previous, last: current, format: format).verdict {
        case .better: return .up
        case .worse: return .down
        case .neutral: return .flat
        }
    }

    /// The red chrome around a card follows the tile's verdict (`tileTrend`), so the border
    /// and the delta colour never disagree. Not limited to Stale: a rising Stale count is
    /// as much "worse" as a rising mobile stale or jailbroken count.
    static func tileIsDanger(
        metric: TrendSeries.Metric, values: [Double], comparable: Bool, format: PercentFormat
    ) -> Bool {
        guard let current = values.last else { return false }
        let previous = values.count > 1 ? values[values.count - 2] : current
        return tileTrend(metric: metric, previous: previous, current: current,
                         comparable: comparable, format: format) == .down
    }

    /// Lines a score card's title may take: two for the fixed titles, one for the compliance
    /// card, whose title is whatever the operator named the baseline.
    static func scoreCardLabelLineLimit(for metric: TrendSeries.Metric) -> Int {
        metric == .compliance ? 1 : 2
    }
}

// The AI insight card needs macOS 27 and a live profile, and Workspace Status a real
// workspace, so neither shows in demo mode and neither has a preview.
#if DEBUG
#Preview("Overview: Devices") { overviewSectionPreview(.managedDevices) }
#Preview("Overview: Since last collect") { overviewSectionPreview(.changes) }
#Preview("Overview: Mobile Devices") { overviewSectionPreview(.mobileDevices) }
#Preview("Overview: Score Cards") { overviewSectionPreview(.scoreCards) }
#endif
