import SwiftUI

extension TrendsView {
    // MARK: Empty State

    var emptyState: some View {
        Card(padding: Theme.Metrics.placeholderCardPad) {
            EmptyStateView(
                systemImage: "chart.line.uptrend.xyaxis",
                title: L("No trend data yet"),
                message: L("Historical trends populate after 2+ scheduled runs."),
                primaryAction: EmptyStateAction(label: L("Go to Schedules"), icon: "calendar") {
                    NotificationCenter.default.post(
                        name: .navigateToTab,
                        object: nil,
                        userInfo: ["tab": Tab.schedules.rawValue]
                    )
                }
            )
        }
    }

    // MARK: Header

    /// What the newest day left out of the metric shown: the note follows the population the
    /// metric counts, so a product's own count does not claim unmanaged devices were left out.
    /// Drawn above the chart, not in the header: the metric picker's chips lie between the two
    /// and push the chart, and a note under the title is off screen beside it at the minimum width.
    var scopeNotes: [FleetScopeNote] {
        let demo = workspaceStore.demoMode
        return FleetScopeNote.forMetric(
            metric, label: metricLabel(metric),
            summary: demo
                ? DemoData.scopeSummary(
                    for: workspaceStore.profile, scope: workspaceStore.demoFleetScope)
                : trendStore.filteredSummaries.last,
            saved: demo ? workspaceStore.demoFleetScope : savedScope)
    }

    var heroPageHeader: some View {
        PageHeader(
            kicker: L("Trends · \(range.label)"),
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigateToOverview() })],
            title: L("Historical Trends"),
            subtitle: L("Snapshot history · \(Self.summariesInRange(heroPoints.count))"),
            // The demo dataset is frozen on purpose; an age warning on it is noise.
            lastModified: workspaceStore.demoMode ? nil : trendStore.filteredSummaries.last?.parsedDate,
            wrapsTrailing: true
        ) {
            WrappingRow {
                SegmentedControl(
                    selection: $range,
                    options: TrendRange.allCases.map { ($0, $0.label, nil) },
                    spokenLabel: \.spokenLabel
                )
                PNPButton(title: isExporting ? L("Exporting…") : L("Export PNG"), icon: "arrow.down.circle") {
                    Task { await exportChartPNG() }
                }
                .disabled(isExporting)
                .accessibilityLabel("Export \(metricLabel(metric)) trend chart as PNG")
                .help("Save the current trend chart as a PNG image")
            }
        }
    }

    private func navigateToOverview() {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: ["tab": Tab.overview.rawValue]
        )
    }

    /// Get trend points for a specific metric.
    func points(for m: TrendSeries.Metric) -> [TrendPoint] {
        workspaceStore.demoMode
            ? TrendDemoSeries.points(
                for: m, range: range, workspace: workspaceStore.profile,
                scope: workspaceStore.demoFleetScope)
            : trendStore.points(metric: m)
    }

    // MARK: Metric picker pills

    var metricPicker: some View {
        TrendsMetricPicker(groups: pickerOffer.groups) { metricPill($0) }
    }

    /// The metrics this workspace's Trends offers (`TrendMetricOffer`).
    var availableMetrics: [TrendSeries.Metric] {
        offered(workspaceStore.availableMetrics)
    }

    /// What the picker, and so the opening figure, choose from: `availableMetrics` plus the
    /// per-platform lines a day carries. The compared chart reads `availableMetrics`, not this.
    var pickerOffer: TrendMetricGroups.PickerOffer {
        TrendMetricGroups.pickerOffer(
            demoMode: workspaceStore.demoMode,
            demoPlatforms: DemoData.platforms(
                for: workspaceStore.profile, scope: workspaceStore.demoFleetScope),
            livePlatforms: trendStore.platforms, available: workspaceStore.availableMetrics,
            offer: offered)
    }

    private func offered(_ candidates: [TrendSeries.Metric]) -> [TrendSeries.Metric] {
        TrendMetricOffer.offered(
            candidates: candidates, demoMode: workspaceStore.demoMode,
            isSchool: workspaceStore.isSchoolWorkspace, storeOffers: { trendStore.offers($0) },
            hasMSCPBandHistory: trendStore.hasMSCPBandHistory,
            hasPoints: { !points(for: $0).isEmpty })
    }

    private func metricPill(_ m: TrendSeries.Metric) -> some View {
        let shown = points(for: m)
        let sparkValues = Self.sparklineValues(shown.map(\.value))

        let compared = TrendsHeroModel.changeSeries(
            for: m, shown, store: trendStore, demoMode: workspaceStore.demoMode)
        let change = Self.trendChange(metric: m, series: compared, format: percentFormat)
        let verdict = change?.verdict ?? .neutral
        let isActive = metric == m
        let color = Color(hex: m.colorHex)
        let isBadTrend = verdict == .worse

        return Button {
            opening.userPicked()
            withMotionSafeAnimation(.snappy(duration: 0.25)) { metric = m }
        } label: {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(metricLabel(m))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                Text(Self.pillDeltaText(
                    metric: m, series: compared, format: percentFormat))
                    .font(Theme.Fonts.mono(10.5, weight: .semibold))
                    .foregroundStyle(TrendsHeroChart.verdictColor(verdict, contrast: contrast))
                if showsPillMiniCharts, sparkValues.count >= 2 {
                    Sparkline(
                        values: sparkValues,
                        color: verdict == .neutral
                            ? Theme.Colors.gold
                            : TrendsHeroChart.verdictColor(verdict, contrast: contrast),
                        domain: Self.chartYDomain(metric: m, values: shown.map(\.value))
                    )
                    .frame(width: 40, height: 18)
                    .opacity(0.85)
                }
            }
            // The sparkline's height, so a pill without one (under two points) matches its row.
            .frame(minHeight: 18)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? color.opacity(0.14) : Color.white.opacity(0.03))
                    if isBadTrend {
                        LayerPulse(spec: .init(
                            circle: false, cornerRadius: 8, color: Theme.Colors.danger,
                            fromOpacity: 0.04, toOpacity: 0.12, duration: 1.4, autoreverses: true))
                    }
                }
            )
            .overlay(alignment: .leading) {
                // Animated left-edge accent bar that slides in on selection.
                if isActive {
                    Rectangle()
                        .fill(color)
                        .frame(width: 2)
                        .padding(.vertical, 4)
                        .clipShape(RoundedRectangle(cornerRadius: 1, style: .continuous))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? color : Theme.Colors.hairlineStrong, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.metricPillAccessibilityLabel(
            label: metricLabel(m), metric: m, series: compared,
            format: percentFormat
        ))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help("Show \(metricLabel(m)) trend")
    }
}

/// The Trends buttons under their headings: a heading above each group's wrapping row of
/// buttons. `TrendsView` hands it the groups of `TrendMetricGroups.grouped` and draws each
/// button itself, so a button keeps reading the screen's state.
struct TrendsMetricPicker<Pill: View>: View {
    let groups: [(group: TrendSeries.Metric.Group, metrics: [TrendSeries.Metric])]
    @ViewBuilder let pill: (TrendSeries.Metric) -> Pill
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups, id: \.group) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.group.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .accessibilityAddTraits(.isHeader)
                    FlowLayout(spacing: 8) {
                        ForEach(entry.metrics) { pill($0) }
                    }
                }
            }
        }
    }
}
