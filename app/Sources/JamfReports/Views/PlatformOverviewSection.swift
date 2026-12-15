import Charts
import SwiftUI

/// The cross-platform overview (`PlatformOverview`): one card per platform with its counts, OS
/// breakdown and version adoption over time, and the button that opens its devices in the
/// device list. Draws nothing when the newest summary has no OS map.
struct PlatformOverviewSection: View {
    let overview: PlatformOverview
    /// A platform the caller narrowed to that has no card; one line names it where the card
    /// would be.
    var unlisted: DevicePlatform? = nil
    /// What the Devices list says a count was: Fleet's (`.fleet`) or another screen's.
    var figure: ShownFigure.Figure = .other
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(WorkspaceStore.self) private var workspace

    var body: some View {
        if let unlisted {
            Text(L("No version data for \(LShown(unlisted.rawValue)) in the latest collect"))
                .font(.callout)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        } else if !overview.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(overview.platforms, id: \.name) { platform in
                    PlatformOverviewCard(
                        platform: platform, opens: query(for: platform), figure: figure)
                }
                if overview.platformsOmitted > 0 {
                    Text("\(overview.platforms.count) of \(overview.platforms.count + overview.platformsOmitted) shown")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                if overview.mobileOSCurrent != nil || overview.mobileJailbroken != nil {
                    MobileFiguresCard(
                        osCurrent: overview.mobileOSCurrent, jailbroken: overview.mobileJailbroken,
                        jailbreakQuery: overview.mobileJailbroken.flatMap { count in
                            Self.jailbreakQuery(
                                count: count, figure: figure,
                                collected: workspace.opensDeviceList
                                    && workspace.fleetDevices.state == .loaded
                                    && workspace.fleetDevices.notCollected[.jailbreak] == nil)
                        })
                }
            }
        }
    }

    /// The platform's devices; nil where the workspace has no device list.
    private func query(for platform: PlatformOverview.Platform) -> DeviceQuery? {
        Self.query(for: platform, opensDeviceList: workspace.opensDeviceList)
    }

    static func query(
        for platform: PlatformOverview.Platform, opensDeviceList: Bool
    ) -> DeviceQuery? {
        opensDeviceList ? platform.query : nil
    }

    /// Every device of the platform, carrying the card's count.
    static func allQuery(_ platform: PlatformOverview.Platform, figure: ShownFigure.Figure)
        -> DeviceQuery {
        var query = platform.query
        query.shown = ShownFigure(count: platform.devices, figure: figure)
        return query
    }

    /// A version row's devices, carrying its count; nil for the pooled "or older" bar.
    static func versionQuery(
        _ platform: PlatformOverview.Platform, _ version: PlatformOverview.Platform.Version,
        figure: ShownFigure.Figure
    ) -> DeviceQuery? {
        guard var query = platform.query(for: version) else { return nil }
        query.shown?.figure = figure
        return query
    }

    /// The jailbroken mobile devices, where the store collected the reading; nil leaves the
    /// count as text with help saying why.
    static func jailbreakQuery(
        count: Int, figure: ShownFigure.Figure, collected: Bool
    ) -> DeviceQuery? {
        guard collected else { return nil }
        return DeviceQuery(
            platforms: DevicePlatform.mobile, predicates: [.reading(.jailbreak, .on)],
            shown: ShownFigure(count: count, figure: figure))
    }
}

private struct PlatformOverviewCard: View {
    let platform: PlatformOverview.Platform
    let opens: DeviceQuery?
    let figure: ShownFigure.Figure

    private func versionQuery(_ version: PlatformOverview.Platform.Version) -> DeviceQuery? {
        opens == nil ? nil : PlatformOverviewSection.versionQuery(platform, version, figure: figure)
    }

    private var allQuery: DeviceQuery? {
        opens.map { _ in PlatformOverviewSection.allQuery(platform, figure: figure) }
    }
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                header
                tiles
                Text("OS versions")
                    .font(.headline)
                PlatformVersionBars(versions: platform.versions, opens: versionQuery)
                Text("Version adoption over time")
                    .font(.headline)
                PlatformAdoptionChart(platform: platform)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var header: some View {
        HStack {
            SectionHeader(title: platform.name)
            Spacer(minLength: 8)
            if let allQuery {
                PNPButton(title: L("View all \(platform.name) devices"),
                          icon: Tab.devices.sfSymbol, size: .sm) { allQuery.open() }
                    .help(L("Open \(Tab.devices.label)"))
            }
        }
    }

    private var tiles: some View {
        EqualHeightTileGrid(minTileWidth: 140) {
            StatTile(label: L("Devices"), value: "\(platform.devices)",
                     sub: L("Reporting an OS version"), fillsHeight: true, labelLineLimit: 2,
                     action: allQuery.map { query in { query.open() } },
                     actionHint: L("Opens Devices filtered to these devices."))
            if let families = platform.modelFamilies {
                StatTile(label: L("Model families"), value: "\(families)",
                         sub: L("Kinds of Mac reported"), fillsHeight: true, labelLineLimit: 2)
            }
            if let current = platform.onCurrentRelease {
                StatTile(label: L("Current release"), value: percentFormat.text(current),
                         sub: L("Latest release of their major version"), fillsHeight: true, labelLineLimit: 2)
            }
            if let gaps = platform.securityGaps {
                StatTile(label: L("Security gaps"), value: "\(gaps)",
                         sub: L("Failed FileVault, SIP and Firewall checks, summed over Macs"),
                         fillsHeight: true, labelLineLimit: 2)
                    .help(CountHelp.platformSecurityGaps.text)
            }
        }
    }

    private var caption: String {
        let weeks = PlatformOverview.windowWeeks
        let base = L("Shares of the devices reporting an OS version, from the daily summaries of the last \(weeks) weeks that record versions.")
        guard platform.versionsPooled > 0 else { return base }
        let drawn = platform.versionsSeen - platform.versionsPooled
        return base + " " + L("\(drawn) of \(platform.versionsSeen) versions are drawn; the older ones are pooled as Other.")
    }
}

/// The newest day's majors as rows: version, a bar of its share of the platform, then count and
/// share. The majors the adoption chart pools as Other end in one "N or older" bar.
private struct PlatformVersionBars: View {
    let versions: [PlatformOverview.Platform.Version]
    /// A row's device list; nil leaves the row as text.
    let opens: (PlatformOverview.Platform.Version) -> DeviceQuery?
    @Environment(\.percentFormat) private var percentFormat

    private func label(_ version: PlatformOverview.Platform.Version) -> String {
        version.orOlder.map { L("\($0) or older") } ?? version.key
    }

    var body: some View {
        let colors = Theme.ChartColors.colors(forVersions: versions.map(\.key))
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(versions.enumerated()), id: \.element.key) { index, version in
                if let query = opens(version) {
                    Button(action: query.open) { row(version, color: colors[index]) }
                        .buttonStyle(.plain)
                        .help(L("Open \(Tab.devices.label)"))
                        .accessibilityHint(L("Opens \(Tab.devices.label)"))
                } else {
                    row(version, color: colors[index])
                }
            }
        }
    }

    private func row(_ version: PlatformOverview.Platform.Version, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: label(version))
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 150, alignment: .leading)
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(color)
                    .frame(width: max(2, geometry.size.width * version.percent / 100))
            }
            .frame(height: 10)
            Text(verbatim: "\(version.count) · \(percentFormat.text(version.percent))")
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(Theme.Colors.fg)
                .lineLimit(1)
                .frame(minWidth: 96, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(version.count == 1
            ? L("\(label(version)): \(version.count) device, \(percentFormat.text(version.percent))")
            : L("\(label(version)): \(version.count) devices, \(percentFormat.text(version.percent))"))
        .contentShape(Rectangle())
    }
}

/// A line per drawn major (and Other), share per day on 0 to 100. Linear lines: a curve
/// overshoots below 0 where a new major sits at 0 before it rises. Point marks keep a one-day
/// series visible.
private struct PlatformAdoptionChart: View {
    let platform: PlatformOverview.Platform
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast

    private func label(_ key: String) -> String {
        guard key == PlatformOverview.otherKey else { return key }
        return platform.versionsPooled == 1
            ? L("Other (1 version)") : L("Other (\(platform.versionsPooled) versions)")
    }

    var body: some View {
        let series = platform.adoption
        let colors = Theme.ChartColors.colors(forVersions: series.map(\.key))
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(Array(series.enumerated()), id: \.element.key) { index, line in
                    ForEach(line.points, id: \.date) { point in
                        LineMark(x: .value("Date", point.date),
                                 y: .value("Share", point.percent),
                                 series: .value("Version", line.key))
                            .foregroundStyle(colors[index])
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round))
                            .interpolationMethod(.linear)
                            .symbol(.circle)
                            .symbolSize(14)
                    }
                }
            }
            .chartXScale(range: .plotDimension(startPadding: 14, endPadding: TrendAxis.endLabelPadding))
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                    AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                    AxisValueLabel {
                        if let share = value.as(Double.self) {
                            Text(PercentFormat.whole.text(share))
                        }
                    }
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            .chartLegend(.hidden)
            .frame(height: 180)
            .accessibilityChartDescriptor(MultiLineChartDescriptor(
                title: L("\(platform.name) version adoption over time"),
                seriesList: series.map {
                    .init(name: label($0.key), dates: $0.points.map(\.date),
                          values: $0.points.map(\.percent))
                },
                percentFormat: percentFormat))
            WrappingRow(spacing: 14) {
                ForEach(Array(series.enumerated()), id: \.element.key) { index, line in
                    HStack(spacing: 6) {
                        Circle().fill(colors[index]).frame(width: 8, height: 8)
                        Text(label(line.key))
                            .font(.caption)
                            .foregroundStyle(Theme.Colors.fg2)
                        // The latest share, so versions whose lines coincide still read apart.
                        if let latest = line.points.last?.percent {
                            Text(percentFormat.text(latest))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                }
            }
        }
    }
}

/// `MobileSummary` figures cover every non-Mac device together, so they sit apart from the
/// per-platform cards.
private struct MobileFiguresCard: View {
    let osCurrent: MobileSummary.Share?
    let jailbroken: Int?
    let jailbreakQuery: DeviceQuery?
    @Environment(\.percentFormat) private var percentFormat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: L("All mobile devices"))
                    Text("The daily summary holds these for mobile devices together, not per platform.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                EqualHeightTileGrid(minTileWidth: 140) {
                    if let osCurrent {
                        StatTile(label: L("Current release"),
                                 value: percentFormat.text(osCurrent.met, of: osCurrent.of),
                                 sub: L("\(osCurrent.met) of \(osCurrent.of) mobile devices"),
                                 fillsHeight: true, labelLineLimit: 2)
                    }
                    if let jailbroken {
                        StatTile(label: L("Jailbroken"), value: "\(jailbroken)",
                                 sub: L("Mobile devices of every type"), fillsHeight: true,
                                 action: jailbreakQuery.map { query in { query.open() } },
                                 actionHint: L("Opens Devices filtered to these devices."))
                            .help(jailbreakQuery == nil ? CountHelp.jailbreakNotCollected.text : "")
                    }
                }
            }
        }
    }
}
