import Foundation

/// What Fleet Overview shows: the active workspace's daily summaries. Two workspaces can be
/// different Jamf Pro servers, so the screen never reads another profile; cross-environment
/// figures exist only in the report-group exports (`FleetReportEmitter`, `FleetWorkbookEmitter`).
struct FleetWorkspaceOverview: Sendable {
    let profile: String
    let summary: DailySummary?
    var summaries: [DailySummary] = []
    /// A Jamf School workspace; the platform section reads it.
    var isSchool = false
    /// Built off the main actor with `summaries` (`PlatformOverview.build`).
    var platforms: PlatformOverview = .empty
    /// The issues block's rows, built with `summaries` off the main actor.
    var health: OverviewHealth = OverviewHealth.build(
        summaries: [], rules: [], products: EnvironmentProducts(products: [], composition: .unknown))

    /// This overview when it was loaded for `profile`, else nil: a load that finished after
    /// the sidebar moved to another workspace must not show under that workspace's name.
    func shown(for profile: String) -> FleetWorkspaceOverview? {
        self.profile == profile ? self : nil
    }
}

extension WorkspaceStore {
    /// Changes with the sidebar profile, so switching it reloads Fleet Overview.
    var fleetOverviewLoadKey: String { "\(demoMode)|\(profile)" }

    /// `fleetOverviewLoadKey` plus what changes the issues without a profile switch: the percent
    /// format and a count raised when a collect, a Refresh or a config save ends.
    var overviewHealthLoadKey: String {
        "\(fleetOverviewLoadKey)|\(percentFormat.decimals)|\(overviewReloadCount)"
    }

    /// The active workspace's `alerts.rules`; unreadable when config.yaml exists and does not
    /// decode, so the block can say it fell back to the built-in levels. Same reader as
    /// `AlertLevel.load`.
    nonisolated static func overviewRules(profile: String) -> (rules: [AlertRule], unreadable: Bool) {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return ([], false) }
        let url = workspace.appendingPathComponent("config.yaml")
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], false) }
        guard let config = try? ConfigLoader.load(from: url) else { return ([], true) }
        return (config.alerts?.resolvedRules ?? [], false)
    }

    /// `summaries` with the mobile backfill, judged against the workspace's rules. Runs off the
    /// main actor.
    nonisolated static func overviewHealth(
        profile: String, summaries: [DailySummary], products: EnvironmentProducts
    ) -> OverviewHealth {
        let alerts = overviewRules(profile: profile)
        return OverviewHealth.build(
            summaries: TrendStore.resolvingMobile(summaries, profile: profile),
            rules: alerts.rules, products: products, rulesUnreadable: alerts.unreadable,
            summaryWrittenAt: TrendStore.readLatestSnapshotMTime(profile: profile))
    }

    /// What the Overview hosts show: the issues, the judged day and the data's age. Demo mode
    /// reads the demo's own summaries with the built-in levels, never a real workspace's config.
    func loadOverviewHealth(
        readSummaries: @escaping @Sendable (String) -> [DailySummary] = {
            TrendStore.readSummaries(profile: $0)
        }
    ) async -> OverviewHealth {
        let products = environmentProducts
        if demoMode {
            return OverviewHealth.build(
                summaries: DemoData.fleetSummaries(for: profile), rules: [], products: products)
        }
        let name = profile
        return await Task.detached(priority: .utility) {
            Self.overviewHealth(profile: name, summaries: readSummaries(name), products: products)
        }.value
    }

    /// Reads the active profile's summaries off the main actor; no other profile is read.
    func loadFleetOverview(
        readSummaries: @escaping @Sendable (String) -> [DailySummary] = {
            TrendStore.readSummaries(profile: $0)
        }
    ) async -> FleetWorkspaceOverview {
        if demoMode { return demoFleetOverview() }
        let name = profile
        let isSchool = isSchoolWorkspace
        let products = environmentProducts
        let (summaries, platforms, health) = await Task.detached(priority: .utility) {
            let summaries = readSummaries(name)
            return (
                summaries, PlatformOverview.build(summaries),
                Self.overviewHealth(profile: name, summaries: summaries, products: products))
        }.value
        return FleetWorkspaceOverview(
            profile: name, summary: summaries.last, summaries: summaries, isSchool: isSchool,
            platforms: platforms, health: health)
    }

    /// The demo workspace's own summaries (`DemoData.fleetSummaries(for:)`); every demo trend
    /// date is a summary, so the stability trend has the Overview's history, not one point.
    private func demoFleetOverview() -> FleetWorkspaceOverview {
        let summaries = DemoData.fleetSummaries(for: profile)
        return FleetWorkspaceOverview(
            profile: profile, summary: summaries.last, summaries: summaries,
            isSchool: DemoData.environmentProducts(for: profile).isSchool,
            platforms: DemoData.platformOverview(for: profile),
            health: OverviewHealth.build(
                summaries: summaries, rules: [], products: environmentProducts))
    }
}
