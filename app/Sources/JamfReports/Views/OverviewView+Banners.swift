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
        let names = tiers.map(\.displayName).joined(separator: " and ")
        // All stale tiers produced no data in a recent collect → "missing"
        // would contradict the just-succeeded collection (#181 field report).
        if !tiers.isEmpty, workspace.heavyTiersWithNoData.isSuperset(of: tiers) {
            return L("\(names) data couldn't be collected in the last run. Run History shows why; Retry collects it again.")
        }
        // The shortest window among the stale tiers holds for every one of them.
        let window = tiers.map(\.staleAfter).min() ?? CollectionTier.inventory.staleAfter
        let days = Int(window / 86_400)
        return L("\(names) data is missing or more than \(days) days old — Patch, Updates, and EA dashboards show stale values.")
    }

    /// 2.6 dead-man switch banner — one summary of overdue/failing scheduled
    /// runs, with a jump to the Automation screen. Only rendered when
    /// `automationHealthIssues` is non-empty (gated in `body`).
    var automationHealthBanner: some View {
        InlineBanner(
            icon: "clock.badge.xmark",
            tone: .warn,
            action: InlineBannerAction(
                label: L("Open Automation"),
                icon: "gearshape.2",
                help: L("Review scheduled runs that are overdue or failing.")
            ) {
                navigate(to: .schedules)
            }
        ) {
            Text(automationHealthMessage)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.warn)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(automationHealthMessage)
    }

    private var automationHealthMessage: String {
        let issues = workspace.automationHealthIssues
        if issues.contains(where: { $0.kind == .tickerDisabled }) {
            return L("Automation is off — JamfReports is not allowed to run in the background. Open Automation to fix it.")
        }
        let overdue = issues.filter { $0.kind == .overdue }
        let failing = issues.filter { $0.kind == .failing }
        // Shared by BOTH branches: the failing branch used to show no timestamp
        // at all while its overdue sibling did (#213).
        let formatter = Self.relativeFormatter
        if let first = overdue.first {
            let when = first.expectedFire.map {
                formatter.localizedString(for: $0, relativeTo: Date())
            } ?? L("on schedule")
            let last = first.lastRunFinishedAt.map {
                formatter.localizedString(for: $0, relativeTo: Date())
            } ?? L("never")
            let more = overdue.count > 1 ? L(" (+\(overdue.count - 1) more)") : ""
            if first.isMulti {
                // Global all-profiles managed agent — label it fleet-wide so a
                // fresh per-profile operator doesn't read it as this workspace's
                // own backup/collect.
                return L("Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName(first.displayName)) should have run \(when); last success \(last)\(more).")
            }
            return L("Scheduled run overdue — \(first.displayName) should have run \(when); last success \(last)\(more).")
        }
        let more = failing.count > 1 ? L(" (+\(failing.count - 1) more)") : ""
        guard let firstFailing = failing.first else {
            return L("A scheduled run failed on its last run\(more) — check Automation.")
        }
        // Global all-profiles managed agent — same fleet-wide framing the
        // overdue branch uses.
        let name: String
        if firstFailing.isMulti {
            name = L("Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName(firstFailing.displayName))")
        } else {
            name = firstFailing.displayName
        }
        let last = firstFailing.lastRunFinishedAt.map {
            formatter.localizedString(for: $0, relativeTo: Date())
        } ?? L("never")
        // Name the cause when the run recorded an exit code, so the banner
        // says WHY (401 / 403 / 429 / network) rather than just "failed".
        if let reason = firstFailing.reason { return L("\(name) can't run\(more). \(reason)") }
        if let code = firstFailing.lastRunExitCode {
            return L("\(name) failed \(last)\(more). \(CLIBridge.explainExit(code, operation: L("Last run")))")
        }
        return L("\(name) failed on its last run \(last)\(more) — check Automation.")
    }


    /// Run the trend-store disk scan (summaries + ea-results) OFF the main
    /// thread, then publish on the main actor. That scan is what froze the UI
    /// when it ran synchronously from `.onAppear`; cached data stays on screen
    /// while it runs, so re-entering Overview never beachballs.
    func loadTrendsOffMain() async {
        guard !workspace.demoMode else { return }
        let profile = workspace.profile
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

    /// #181: the never-fetched banner's "Collect now". Full first collect via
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
                    .font(.system(size: 18, weight: .semibold))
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
                    liveStateTile(
                        label: "jamf-cli",
                        value: workspace.jamfCLIVersion ?? L("Missing"),
                        sub: workspace.jamfCLIPath ?? L("Not found"),
                        ok: workspace.jamfCLIPath != nil
                    )
                    liveStateTile(
                        label: L("Trend summaries"),
                        value: "\(trendStore.filteredSummaries.count)",
                        sub: WorkspaceRootStore.displayPath(profile: workspace.profile) + "/",
                        ok: !trendStore.filteredSummaries.isEmpty
                    )
                }

                if trendStore.filteredSummaries.isEmpty {
                    Divider().background(Theme.Colors.hairline)
                    Text("No cached tenant summaries are available for this profile yet.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private func liveStateTile(label: String, value: String, sub: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Kicker(text: label, tone: ok ? .teal : .muted)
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
    }
}
