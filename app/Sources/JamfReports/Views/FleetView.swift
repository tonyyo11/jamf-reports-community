import SwiftUI

/// The active workspace's fleet: what it is made of, from its latest summary. Another workspace
/// can be a different Jamf Pro server, so this screen never shows two; the sidebar profile
/// switcher changes what it shows. The issues, stale and patch figures are on the Overview, and
/// stability is a Trends figure.
struct FleetView: View {
    @Environment(WorkspaceStore.self) private var workspace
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

    /// The workspace, a collect or background run ending, and Refresh. No percent format: Fleet
    /// draws no percentage.
    private var loadKey: String {
        "\(workspace.fleetOverviewLoadKey)|\(workspace.overviewReloadCount)|\(reloads)"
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
        .task(id: loadKey) { await load() }
    }

    private var header: some View {
        PageHeader(
            kicker: workspace.profile,
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigate(to: .overview) })],
            title: L("Fleet"),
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
        if let summary = row.summary {
            let query = Self.totalQuery(summary, isSchool: row.isSchool)
            StatTile(
                label: row.isSchool ? L("Devices") : L("Macs"),
                value: "\(summary.totalDevices)",
                sub: L("Latest successful summary"),
                action: { query.open() },
                actionHint: row.isSchool
                    ? L("Opens Devices, every device in the latest inventory")
                    : L("Opens Devices, every Mac in the latest inventory")
            )
            PlatformOverviewSection(overview: row.platforms)
            FleetDeviceMapsSection(summary: summary)
        } else {
            Card(padding: 18) {
                Text("Run a schedule or generate a report for this workspace to create its first summary.")
                    .font(.callout)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The total tile's list: every Mac on Jamf Pro; every device on Jamf School, whose summary
    /// total counts School devices and holds no Macs.
    static func totalQuery(_ summary: DailySummary, isSchool: Bool) -> DeviceQuery {
        DeviceQuery(platforms: isSchool ? [] : [.macOS],
                    shown: ShownFigure(count: summary.totalDevices, figure: .other))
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
