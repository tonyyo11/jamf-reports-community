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

    var heroHeader: some View {
        PageHeader(
            kicker: L("Trends · \(range.rawValue)"),
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigateToOverview() })],
            title: L("Historical Trends"),
            subtitle: L("Snapshot history · \(Self.snapshotCountText(heroModel.points.count))"),
            // The demo dataset is frozen on purpose; an age warning on it is noise.
            lastModified: workspaceStore.demoMode ? nil : trendStore.filteredSummaries.last?.parsedDate
        ) {
            HStack(spacing: 8) {
                SegmentedControl(
                    selection: $range,
                    options: TrendRange.allCases.map { ($0, $0.rawValue, nil) }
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
            ? TrendDemoSeries.points(for: m, range: range, workspace: workspaceStore.profile)
            : trendStore.points(metric: m)
    }

    // MARK: Metric picker pills

    var metricPicker: some View {
        FlowLayout(spacing: 8) {
            ForEach(availableMetrics) { m in
                metricPill(m)
            }
        }
    }

    /// The metrics this workspace's Trends offers (`TrendMetricOffer`).
    var availableMetrics: [TrendSeries.Metric] {
        TrendMetricOffer.offered(
            candidates: workspaceStore.availableMetrics, demoMode: workspaceStore.demoMode,
            isSchool: workspaceStore.isSchoolWorkspace, storeOffers: { trendStore.offers($0) },
            hasMSCPBandHistory: trendStore.hasMSCPBandHistory,
            hasPoints: { !points(for: $0).isEmpty })
    }

    private func metricPill(_ m: TrendSeries.Metric) -> some View {
        let series: [Double]
        let sparkValues: [Double]

        series = points(for: m).map(\.value)
        sparkValues = Self.sparklineValues(series)

        let compared = TrendsHeroModel.changeSeries(
            for: m, series, store: trendStore, demoMode: workspaceStore.demoMode)
        let change = Self.trendChange(metric: m, series: compared, format: percentFormat)
        let verdict = change?.verdict ?? .neutral
        let isActive = metric == m
        let color = Color(hex: m.colorHex)
        let isBadTrend = verdict == .worse

        return Button {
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
                        domain: Self.chartYDomain(metric: m, values: series)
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
