import Charts
import SwiftUI

/// The active workspace's fleet: its latest summary, issues and stability trend. Another
/// workspace can be a different Jamf Pro server, so this screen never shows two; the sidebar
/// profile switcher changes what it shows.
struct FleetOverviewView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    /// `thresholds.stale_device_days`, the cut-off the summary's stale count uses.
    private var staleDays: Int { workspace.configState.staleRule.days }
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var overview: FleetWorkspaceOverview?
    @State private var isLoading = false
    /// The `fleetOverviewLoadKey` `overview` was read for.
    @State private var loadedSource: String?
    @State private var reloads = 0

    /// The loaded overview, only while it was read for the current profile and demo mode.
    private var current: FleetWorkspaceOverview? {
        loadedSource == workspace.fleetOverviewLoadKey
            ? overview?.shown(for: workspace.profile) : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                ProvenanceBadge(
                    asOf: current?.summary?.date,
                    sources: current?.summary?.collectionSources
                )
                if let overview = current {
                    workspaceDetail(overview)
                } else {
                    ProgressView()
                        .accessibilityLabel("Loading fleet overview")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                }
            }
            .padding(EdgeInsets(top: Theme.Metrics.pagePadTop,
                                leading: Theme.Metrics.pagePadH,
                                bottom: Theme.Metrics.pagePadBottom,
                                trailing: Theme.Metrics.pagePadH))
        }
        .background(Theme.Colors.winBG)
        .task(id: "\(workspace.overviewHealthLoadKey)|\(reloads)") {
            await load()
        }
    }

    private var header: some View {
        PageHeader(
            kicker: workspace.profile,
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigate(to: .overview) })],
            title: L("Fleet Overview"),
            subtitle: current?.summary.map { L("Latest summary \($0.date)") }
                ?? L("No successful summary found for this workspace")
        ) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Refreshing fleet overview")
                }
                PNPButton(title: L("Refresh"), icon: "arrow.clockwise") {
                    reloads += 1
                }
                .help("Re-read this workspace's latest summary snapshot.")
            }
        }
    }

    @ViewBuilder
    private func workspaceDetail(_ row: FleetWorkspaceOverview) -> some View {
        IssuesBlock(health: row.health, format: percentFormat) { navigate(to: $0) }

        // The Overview's grid: a tile whose caption wraps sets the row's height for all four.
        EqualHeightTileGrid(minTileWidth: 120) {
            StatTile(
                label: L("Macs"),
                value: row.summary.map { "\($0.totalDevices)" } ?? "--",
                sub: L("Latest successful summary"),
                fillsHeight: true,
                action: row.summary == nil ? nil : { openComputers(.all) },
                actionHint: L("Opens Computers, every Mac in the latest inventory")
            )
            StatTile(
                label: L("Stability"),
                value: stabilityLabel(row.summary?.stabilityIndex, format: percentFormat),
                sub: L("Composite index"),
                fillsHeight: true
            )
            StatTile(
                label: L("Stale"),
                value: row.summary?.staleCount.map { "\($0)" } ?? "--",
                sub: L("Stale after \(staleDays) days"),
                // Inert: the summary's count includes Macs without the Jamf binary, which
                // Computers' Stale filter lists apart.
                fillsHeight: true
            )
            StatTile(
                label: L("Patch"),
                value: percentFormat.text(row.summary?.patchPct, missing: "--"),
                sub: L("Devices on latest"),
                fillsHeight: true
            )
        }

        stabilityTrendCard(for: row)
        PlatformOverviewSection(overview: row.platforms, isSchool: row.isSchool)
        FleetDeviceMapsSection(summary: row.summary)
        summaryDetailsCard(for: row)
    }

    private func summaryDetailsCard(for row: FleetWorkspaceOverview) -> some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Summary Details"))
                    Spacer()
                    let index = row.summary?.stabilityIndex
                    Pill(
                        text: row.summary == nil ? L("No Data") : stabilityPillText(index, format: percentFormat),
                        tone: stabilityTone(index)
                    )
                    .accessibilityLabel(
                        stabilityAccessibilityLabel(
                            index, hasSummary: row.summary != nil, format: percentFormat))
                }

                if let summary = row.summary {
                    VStack(spacing: 10) {
                        profileMetricRow(L("Compliance"), value: summary.compliancePct)
                        profileMetricRow(L("FileVault"), value: summary.fileVaultPct)
                        profileMetricRow(L("Current macOS"), value: summary.osCurrentPct)
                        profileMetricRow(L("EDR Agent"), value: summary.crowdstrikePct)
                        profileMetricRow(L("Patch"), value: summary.patchPct)
                        profileMetricRow(L("Stale"), value: summary.staleShare, inverse: true)
                    }
                } else {
                    Text("Run a schedule or generate a report for this workspace to create its first summary.")
                        .font(.callout)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider().background(Theme.Colors.hairline)

                HStack {
                    Text("Open the relevant surface.")
                        .font(.callout)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                    Spacer()
                    PNPButton(title: L("Overview"), icon: Tab.overview.sfSymbol, size: .sm) {
                        navigate(to: .overview)
                    }
                    .help("Open the Overview tab.")
                    PNPButton(title: L("Computers"), icon: Tab.devices.sfSymbol, size: .sm) {
                        navigate(to: .devices)
                    }
                    .help("Open the Computers tab.")
                    PNPButton(title: L("Runs"), icon: Tab.runs.sfSymbol, size: .sm) {
                        navigate(to: .runs)
                    }
                    .help("Open the Runs tab.")
                    PNPButton(title: L("Schedules"), icon: Tab.schedules.sfSymbol, size: .sm) {
                        navigate(to: .schedules)
                    }
                    .help("Open the Schedules tab.")
                }
            }
        }
    }

    private func stabilityTrendPoints(_ summaries: [DailySummary]) -> [StabilityTrendPoint] {
        summaries.compactMap { summary in
            guard let value = summary.stabilityIndex else { return nil }
            let date = summary.parsedDate
            guard date != .distantPast else { return nil }
            return StabilityTrendPoint(date: date, value: value)
        }
    }

    private func stabilityTrendCard(for row: FleetWorkspaceOverview) -> some View {
        let points = stabilityTrendPoints(row.summaries)
        return Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Stability Trend"))
                    Spacer()
                    if !points.isEmpty {
                        Pill(text: (points.count == 1 ? L("\(points.count) snapshot") : L("\(points.count) snapshots")),
                             tone: .muted)
                    }
                }
                if points.isEmpty {
                    stabilityEmptyState
                } else if points.count == 1 {
                    // One point draws axes and no line.
                    stabilityOnePointState
                } else {
                    stabilityChart(points: points)
                }
            }
        }
    }

    private var stabilityEmptyState: some View {
        EmptyStateView(
            systemImage: "chart.line.uptrend.xyaxis",
            title: L("No trend summaries yet"),
            message: L("Stability history is built from daily summary snapshots written by each collect run.")
        )
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .padding(.horizontal, 4)
    }

    private var stabilityOnePointState: some View {
        EmptyStateView(
            systemImage: "chart.line.uptrend.xyaxis",
            title: L("One daily summary so far"),
            message: L("The trend line starts once a second day's summary is written.")
        )
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .padding(.horizontal, 4)
    }

    private func stabilityChart(points: [StabilityTrendPoint]) -> some View {
        let stability = Theme.ChartColors.color(forMetric: .stability)
        return Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    y: .value("Stability", point.value)
                )
                .foregroundStyle(LinearGradient(
                    colors: [stability.opacity(0.35),
                             stability.opacity(0)],
                    startPoint: .top, endPoint: .bottom
                ))
                .interpolationMethod(.linear)

                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Stability", point.value)
                )
                .foregroundStyle(stability)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.linear)
            }
        }
        .chartYScale(domain: 0...100)
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                // WCAG 1.4.4: .caption.monospaced() scales with Accessibility text size.
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(),
                               centered: false)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                AxisValueLabel(horizontalSpacing: 6) {
                    if let pct = value.as(Double.self) {
                        Text("\(Int(pct))%")
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        }
        .frame(height: 200)
        .accessibilityLabel(Self.stabilityChartLabel)
        .accessibilityChartDescriptor(TrendLineChartDescriptor(
            title: L("Stability Trend"),
            seriesName: L("Stability Index"),
            dates: points.map(\.date),
            values: points.map(\.value),
            unit: "%",
            percentFormat: percentFormat
        ))
    }

    /// VoiceOver container label for the fleet stability trend chart.
    /// `nonisolated` so unit tests can assert it without View `@MainActor` isolation.
    nonisolated static var stabilityChartLabel: String { L("Fleet stability trend over time") }

    private func profileMetricRow(_ label: String, value: Double?, inverse: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.Colors.fg2)
                .frame(minWidth: 112, alignment: .leading)
            GeometryReader { geo in
                let normalized = max(0, min(value ?? 0, 100)) / 100
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.06))
                    Capsule()
                        .fill(inverse ? Theme.Colors.warn : Theme.Colors.tealBright)
                        .frame(width: geo.size.width * normalized)
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Mono(text: percentFormat.text(value, missing: "--"),
                 color: Theme.Colors.fg)
                .frame(width: 56, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(percentFormat.text(value, missing: L("no data")))")
    }

    private func openComputers(_ filter: DevicesView.DeviceFilter) {
        NotificationCenter.default.post(
            name: .navigateToTab, object: nil, userInfo: filter.navigationUserInfo())
    }

    private func navigate(to tab: Tab) {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: ["tab": tab.rawValue]
        )
    }

    /// The task is cancelled when the profile, demo mode or `reloads` changes, so a result
    /// that arrives after is dropped, and the spinner is left to the load that replaced it.
    private func load() async {
        // A reload from disk: nothing is collected, so it neither writes the shared status
        // line (a running collect owns it) nor claims the data was refreshed.
        let source = workspace.fleetOverviewLoadKey
        if loadedSource != source { loadedSource = nil; overview = nil }
        isLoading = true
        let loaded = await workspace.loadFleetOverview()
        guard !Task.isCancelled, source == workspace.fleetOverviewLoadKey,
              let loaded = loaded.shown(for: workspace.profile) else { return }
        overview = loaded
        loadedSource = source
        isLoading = false
    }
}

private struct StabilityTrendPoint: Identifiable, Sendable {
    let date: Date
    let value: Double
    var id: Date { date }
}

/// The word the tone encodes, on the tone's own thresholds.
func stabilityWord(_ value: Double?) -> String? {
    guard let value else { return nil }
    if value >= 85 { return L("Healthy") }
    if value >= 70 { return L("Watch") }
    return L("Low")
}

func stabilityPillText(_ value: Double?, format: PercentFormat) -> String {
    guard let word = stabilityWord(value) else { return stabilityLabel(value, format: format) }
    return "\(word) · \(stabilityLabel(value, format: format))"
}

func stabilityAccessibilityLabel(
    _ value: Double?, hasSummary: Bool, format: PercentFormat
) -> String {
    guard hasSummary, let value, let word = stabilityWord(value) else {
        return hasSummary ? L("Stability unknown") : L("Stability: no data")
    }
    return L("Stability \(word), \(format.numberText(value)) percent")
}

private func stabilityLabel(_ value: Double?, format: PercentFormat) -> String {
    format.text(value, missing: "--")
}

private func stabilityTone(_ value: Double?) -> Pill.Tone {
    guard let value else { return .muted }
    if value >= 85 { return .teal }
    if value >= 70 { return .warn }
    return .danger
}
