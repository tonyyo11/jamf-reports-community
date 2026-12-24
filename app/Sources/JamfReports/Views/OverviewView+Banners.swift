import SwiftUI

extension OverviewView {
    /// Mirrors StaleDataBanner's visual language but adds the action button —
    /// heavy collections only ever run when the operator asks.
    var heavyTierStalePrompt: some View {
        InlineBanner(
            icon: "clock.badge.exclamationmark",
            tone: .warn,
            action: InlineBannerAction(
                label: isRefreshingHeavyTiers ? L("Refreshing…") : L("Refresh now"),
                icon: isRefreshingHeavyTiers ? "hourglass" : "arrow.clockwise",
                help: L("Run the per-device collections now. Can take several minutes on on-prem servers.")
            ) {
                guard !isRefreshingHeavyTiers else { return }
                Task {
                    isRefreshingHeavyTiers = true
                    defer { isRefreshingHeavyTiers = false }
                    await workspace.runHeavyTierRefresh()
                    await loadTrendsOffMain()
                    await loadLiveSectionsOffMain()
                }
            }
        ) {
            Text(heavyTierStaleMessage)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.warn)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(heavyTierStaleMessage)
    }

    private var heavyTierStaleMessage: String {
        let tiers = workspace.staleHeavyTiers
        let names = Localization.joined(tiers.map(\.shownName))
        // All stale tiers produced no data in a recent collect → "missing"
        // would contradict the just-succeeded collection (#181 field report).
        if !tiers.isEmpty, workspace.heavyTiersWithNoData.isSuperset(of: tiers) {
            return L("\(names) data couldn't be collected in the last run. Run History shows why; Refresh now collects it again.")
        }
        // The shortest window among the stale tiers holds for every one of them.
        let window = tiers.map(\.staleAfter).min() ?? CollectionTier.inventory.staleAfter
        let days = Int(window / 86_400)
        return L("\(names) data is missing or more than \(days) days old — Patch, Updates, and EA dashboards show stale values.")
    }

    /// Run the trend-store disk scan (summaries + ea-results) OFF the main
    /// thread, then publish on the main actor. That scan is what froze the UI
    /// when it ran synchronously from `.onAppear`; cached data stays on screen
    /// while it runs, so re-entering Overview never beachballs.
    func loadTrendsOffMain() async {
        let profile = workspace.profile
        guard !workspace.demoMode else {
            workspace.revalidateLens(
                platforms: TrendPlatforms.lensChoices(
                    DemoData.platforms(for: profile, scope: workspace.demoFleetScope)),
                for: profile)
            return
        }
        // Re-entry keeps the store's data on screen, so the control does not wait for the scan.
        if trendStore.isLoaded(for: profile) { revalidateLens(for: profile) }
        // On a profile switch, drop the previous tenant's data so the overlay
        // (not stale data) shows during the new scan; same-profile is a no-op.
        trendStore.clearForProfileSwitch(to: profile)
        let generation = trendStore.beginLoading()
        let snapshot = await Task.detached(priority: .userInitiated) {
            TrendStore.computeSnapshot(profile: profile)
        }.value
        // The range as it is now: a range changed during the scan already filtered the store.
        trendStore.apply(
            snapshot, profile: profile, range: defaultTrendRange, generation: generation)
        await trendStore.backfillHistory(profile: profile)
        // `backfillHistory` returns without a signal when the load was overtaken.
        if !Task.isCancelled, trendStore.isLoaded(for: profile) { revalidateLens(for: profile) }
    }

    private func revalidateLens(for profile: String) {
        workspace.revalidateLens(
            platforms: TrendPlatforms.lensChoices(trendStore.platforms), for: profile)
    }

    /// First-load overlay: shown only while the initial scan runs with no cached
    /// data. Re-entry keeps data visible (no overlay) and refreshes silently.
    var trendsLoadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
                .accessibilityLabel("Loading fleet data")
            Text("Loading fleet data…")
                .font(.callout)
                .foregroundStyle(Theme.Colors.fg2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    /// #181: the collecting line's "Collect now". Full first collect via
    /// the workspace, then reload the trend store so the banner clears as soon
    /// as the first summary.json lands.
    func runFirstCollect() {
        guard !isRunningFirstCollect else { return }
        Task {
            isRunningFirstCollect = true
            defer { isRunningFirstCollect = false }
            await workspace.runFirstCollect()
            await loadTrendsOffMain()
            await loadLiveSectionsOffMain()
            await reloadChecklist()
        }
    }

    /// Clears the current drill-down, returning to the Overview root. Called
    /// by breadcrumb "Overview" links inside drill-down detail views. We
    /// don't use `@Environment(\.dismiss)` here because the property is read
    /// on the root `OverviewView`; closures captured at that scope dismiss
    /// the root, which on a top-level macOS window closes the window itself.
    func popDrillDown() {
        drill = nil
    }

    var workspaceInitBanner: some View {
        Card(padding: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "folder.badge.plus")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.Colors.gold)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Configuration incomplete")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Text(workspace.workspaceInitMessage ?? workspaceInitDefaultMessage)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if workspace.isInitializingWorkspace {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Setting up the workspace")
                } else {
                    PNPButton(title: L("Choose existing folder…"), icon: "folder", size: .sm) {
                        chooseExistingRoot()
                    }
                    .help("Point the app at a folder that already holds this profile's workspace.")
                    PNPButton(title: L("Initialize"), style: .gold, size: .sm) {
                        Task { await workspace.initializeWorkspace() }
                    }
                    .help("Create the workspace directory and seed it with a default config.yaml.")
                }
            }
        }
        .sharedFolderConsent(pending: $pendingSharedRoot) { adoptExistingRoot($0) }
    }

    /// The shell-side twin of the setup screen's "Already have a workspace
    /// folder?" card: an operator who once pressed Skip never sees that screen
    /// again, and this banner is where they land instead.
    private func chooseExistingRoot() {
        guard let url = WorkspaceFolderPicker.choose() else { return }
        if CloudStorage.isSharedStorage(url) {
            pendingSharedRoot = url
        } else {
            adoptExistingRoot(url)
        }
    }

    private func adoptExistingRoot(_ url: URL) {
        if let message = workspace.adoptExistingRoot(url) {
            workspace.workspaceInitMessage = message
        }
    }

    private var workspaceInitDefaultMessage: String {
        guard let url = ProfileService.workspaceURL(for: workspace.profile) else {
            let problem = ProfileName.problem(with: workspace.profile) ?? .empty
            return ProfileService.UnusableReason.unsupportedName(problem).explanation
        }
        let config = url.appendingPathComponent("config.yaml")
        if FileManager.default.fileExists(atPath: url.path) {
            return L("\(config.path) is missing. Initialize it to seed config.yaml and helper folders.")
        }
        return L("\(url.path) does not exist yet. Initialize it to seed config.yaml and helper folders.")
    }

    var liveWorkspaceState: some View {
        Card(padding: Theme.Metrics.cardPad) {
            VStack(alignment: .leading, spacing: Theme.Metrics.cardContentGap) {
                HStack {
                    SectionHeader(title: L("Live Workspace"))
                    Spacer()
                    Pill(text: workspace.profile, tone: .gold)
                }

                HStack(spacing: 12) {
                    // Paths stay in the help tag, off a screen that is presented or captured.
                    liveStateTile(
                        label: "jamf-cli",
                        value: workspace.jamfCLIVersion ?? L("Missing"),
                        sub: workspace.jamfCLIPath == nil ? L("Not found") : L("Installed"),
                        ok: workspace.jamfCLIPath != nil,
                        help: workspace.jamfCLIPath
                    )
                    // Every summary, as the sidebar's Trends badge counts them, not the chart range.
                    liveStateTile(
                        label: L("Trend summaries"),
                        value: "\(trendStore.summaryCount)",
                        sub: trendStore.oldestSummaryDay.map {
                            L("since \(IssuesBlockText.day($0))")
                        } ?? L("None yet"),
                        ok: trendStore.summaryCount > 0,
                        help: WorkspaceRootStore.displayPath(profile: workspace.profile) + "/"
                    )
                }

                if trendStore.summaryCount == 0 {
                    Divider().background(Theme.Colors.hairline)
                    Text("No cached tenant summaries are available for this profile yet.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private func liveStateTile(
        label: String, value: String, sub: String, ok: Bool, help: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Kicker(text: label, tone: ok ? .teal : .muted, isHeading: false)
            Text(value)
                .font(Theme.Fonts.serif(summaryKPISize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .lineLimit(2)
            Mono(text: sub, size: 10.5, color: Theme.Text.tertiary(contrast))
                .lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(ok ? Theme.Colors.hairlineStrong : Theme.Colors.warn.opacity(0.45), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(help ?? "")
    }
}
