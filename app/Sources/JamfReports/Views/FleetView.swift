import SwiftUI

/// The active workspace's fleet: what it is made of. The platform bar, platform cards and
/// last-seen bands read its latest summary; the encryption, supervision, enrolment and School
/// cards read `FleetDeviceStore`, so each count opens the devices it counts. Another workspace
/// can be a different Jamf Pro server, so this screen never shows two. The issues, stale and
/// patch figures are on the Overview, and stability is a Trends figure.
struct FleetView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var overview: FleetWorkspaceOverview?
    @State private var isLoading = false
    /// The `fleetOverviewLoadKey` `overview` was read for.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// The store-backed counts and the store revision they were worked out for.
    @State private var counts: (revision: Int, value: FleetCounts)?

    private var store: FleetDeviceStore { workspace.fleetDevices }

    /// The loaded overview, only while it was read for the current profile and demo mode.
    private var current: FleetWorkspaceOverview? {
        loadedSource == workspace.fleetOverviewLoadKey
            ? overview?.shown(for: workspace.profile) : nil
    }

    /// The workspace, a collect or background run ending, and Refresh. No percent format: the
    /// percentages are formatted as they are drawn.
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
                        .accessibilityLabel("Loading Fleet")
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
        .task(id: workspace.overviewHealthLoadKey) { await workspace.loadFleetDevices() }
        .task(id: "\(store.revision)|\(store.state == .loaded)") { await computeCounts() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            pageHeader
            ScopeFootnote(notes: FleetScopeNote.forSummary(current?.summary, saved: store.loadedScope))
        }
    }

    private var pageHeader: some View {
        PageHeader(
            kicker: workspace.profile,
            breadcrumbs: [Breadcrumb(label: L("Overview"), action: { navigate(to: .overview) })],
            title: L("Fleet"),
            subtitle: current?.summary.map { L("Latest summary \(IssuesBlockText.day($0.date))") }
                ?? L("No successful summary found for this workspace")
        ) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Refreshing Fleet")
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
            let tile = Self.totalTile(summary)
            // The bar sits below the tile, not in it: inside the tile's button its legend links
            // would neither click dependably nor reach VoiceOver.
            VStack(alignment: .leading, spacing: 4) {
                totalTile(tile)
                if let breakdown = tile.breakdown {
                    Card(padding: 12) {
                        let isSchool = workspace.isSchoolWorkspace
                        DevicePlatformBar(breakdown: breakdown) {
                            Self.segmentQuery($0, isSchool: isSchool)
                        }
                    }
                }
            }
            PlatformOverviewSection(overview: row.platforms, figure: .fleet)
            FleetStoreCards(counts: currentCounts)
            FleetDeviceMapsSection(summary: summary, isSchool: workspace.isSchoolWorkspace)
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

    /// The counts, only while they were worked out for the store's current devices.
    private var currentCounts: FleetCounts? {
        FleetCounts.current(counts, revision: store.revision, loaded: store.state == .loaded)
    }

    /// The fleet's total tile. Two platforms or more: every device, with the platform bar. One
    /// platform: Macs, or every device when the fleet has no Mac. Both products' summaries
    /// count Macs in `totalDevices` and every other platform in `mobileDeviceCount`.
    struct TotalTile: Equatable {
        var label: String
        var count: Int
        var query: DeviceQuery
        var breakdown: DevicePlatformBreakdown?
    }

    static func totalTile(_ summary: DailySummary) -> TotalTile {
        let macs = summary.totalDevices
        let total = macs + (summary.mobileDeviceCount ?? 0)
        let breakdown = DevicePlatformBreakdown.build(
            computers: macs, mobile: summary.mobileDeviceCount,
            formFactors: summary.mobileFormFactorCounts)
        let macsOnly = breakdown == nil && macs > 0
        let count = macsOnly ? macs : total
        return TotalTile(
            label: macsOnly ? L("Macs") : L("Devices"), count: count,
            query: DeviceQuery(platforms: macsOnly ? [.macOS] : [],
                               shown: ShownFigure(count: count, figure: .fleet)),
            breakdown: breakdown)
    }

    private func totalTile(_ tile: TotalTile) -> some View {
        StatTile(
            label: tile.label,
            value: "\(tile.count)",
            sub: L("Latest successful summary"),
            action: { tile.query.open() },
            actionHint: tile.query.platforms == [.macOS]
                ? L("Opens Devices, every Mac in the latest inventory")
                : L("Opens Devices, every device in the latest inventory")
        )
    }

    /// A platform bar segment's devices, carrying its count as Fleet's figure; nil for Other.
    static func segmentQuery(
        _ segment: DevicePlatformBreakdown.Segment, isSchool: Bool
    ) -> DeviceQuery? {
        segment.platforms(school: isSchool).map {
            DeviceQuery(platforms: $0, shown: ShownFigure(count: segment.count, figure: .fleet))
        }
    }

    /// Works the store's devices into the cards off the main actor; a later revision cancels
    /// this one before it lands.
    private func computeCounts() async {
        guard store.state == .loaded else { return }
        let revision = store.revision
        let devices = store.devices
        let isSchool = workspace.isSchoolWorkspace
        let unreadable = store.unreadable
        let warnings = store.readWarnings
        let notCollected = store.notCollected
        let scope = store.fleetScope
        let value = await Task.detached(priority: .userInitiated) {
            FleetCounts(devices: devices, isSchool: isSchool, unreadable: unreadable,
                        warnings: warnings, notCollected: notCollected, scope: scope)
        }.value
        guard !Task.isCancelled, revision == store.revision else { return }
        counts = (revision, value)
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

#if DEBUG
#Preview("Fleet") { pagePreview(FleetView()) }
#endif
