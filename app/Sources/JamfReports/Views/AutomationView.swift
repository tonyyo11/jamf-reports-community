import SwiftUI
import TipKit

/// Routes the Automation tab between its two modes. Managed automation
/// (`isManaged`) is the "set policy, not cron jobs" editor (`AutomationView`);
/// when it is off the operator manages hand-built LaunchAgents directly
/// (`SchedulesView`). The master toggle lives in BOTH screens so switching modes
/// is always reachable — flipping it here re-routes and reconciles.
///
/// Demo mode always gets `SchedulesView`, which lists the demo's schedules
/// with every control disabled. This Mac's own policy used to pick the demo's
/// screen, and in managed mode that was a card saying automation was
/// unavailable in demo mode.
struct AutomationTab: View {
    @Environment(WorkspaceStore.self) private var workspace
    @AppStorage(AutomationPolicy.storageKey) private var policyRaw: String = ""

    var body: some View {
        Group {
            if !workspace.demoMode && AutomationPolicy.parse(policyRaw).isManaged {
                AutomationView()
            } else {
                SchedulesView()
            }
        }
        // Reconcile on every settled policy change HERE, on the stable parent —
        // toggling managed off swaps the child view, so a reconcile owned by
        // AutomationView would be cancelled mid-debounce before the teardown
        // (managed-agent removal) ran. AutomationTab is never unmounted by the
        // toggle, so the reconcile always completes. (Relocated from 6101086.)
        .task(id: policyRaw) { await reconcileOnPolicyChange() }
    }

    /// Debounce, then make Login Items agree with the policy. No toast — there
    /// are no per-plist install/remove counts any more, just one ticker.
    private func reconcileOnPolicyChange() async {
        guard !workspace.demoMode else { return }
        do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
        await workspace.applyAutomationPolicy()
    }
}

/// v2.2.0 Phase 5 — the "set policy, not cron jobs" Automation screen.
///
/// Edits the single app-level `AutomationPolicy` (@AppStorage). When "Manage
/// automation" is on, the bundled ticker derives the daily-freshness /
/// weekly-scan / reports / backup schedules from this policy on every wake;
/// turning it off stops them. Report groups drive the consolidated fleet
/// report.
struct AutomationView: View {
    @Environment(WorkspaceStore.self) private var workspace

    @AppStorage(AutomationPolicy.storageKey) private var policyRaw: String = ""

    // Decoded once per policyRaw change (not on every body pass). `update` still
    // reads/writes `policyRaw`; the `.onChange(of: policyRaw)` below round-trips
    // the new raw back into this @State so bindings and gates read the fresh
    // value. Writing the same value assigns an identical struct (no re-write to
    // policyRaw), so there is no feedback loop.
    @State private var policy: AutomationPolicy = .init()

    // Discovered profiles for the exclusions checklist and new-group form.
    // `ProfileService.discoverLocal()` spawns a jamf-cli subprocess and scans
    // directories, so it runs off-main once per profile switch rather than on
    // every body evaluation.
    @State private var discoveredProfiles: [String] = []

    // Consolidation (retire hand-built agents the managed policy now duplicates).
    @State private var consolidationCandidates: [ScheduleConsolidation.Candidate] = []
    @State private var selectedForRemoval: Set<String> = []
    @State private var showRemovalConfirm = false

    // Whether any hand-built schedule exists — feeds `tickerDisabledBannerShouldShow`
    // so the banner doesn't fire when nothing wants the ticker running. Refreshed
    // alongside `consolidationCandidates`, which already reads the same store.
    @State private var hasHandBuiltSchedule = false

    var body: some View {
        PageScaffold(spacing: 16) {
            PageHeader(
                kicker: L("Automation"),
                title: L("Automation Policy"),
                subtitle: L("Set how often data refreshes and reports generate — it applies to every profile automatically, adjusting as profiles are added or removed.")
            )
            .modifier(AppCopyNotices())
            if workspace.demoMode {
                Card { Text("Automation is unavailable in demo mode.")
                    .foregroundStyle(Theme.Colors.fgMuted) }
            } else {
                if let note = tickerOffNoteText(
                    policy: policy, hasHandBuilt: hasHandBuiltSchedule,
                    tickerStatus: workspace.tickerStatus,
                    issues: workspace.automationHealthIssues
                ) {
                    InlineBanner(
                        icon: "exclamationmark.triangle", tone: .danger,
                        action: .init(label: L("Open Login Items")) {
                            workspace.tickerRegistrar.openLoginItems()
                        },
                        announcement: note
                    ) {
                        Text(note)
                            .font(.callout)
                    }
                } else if workspace.tickerStatus == .unavailable,
                          !SMAppServiceRegistrar.isBundled() {
                    InlineBanner(icon: "hammer", tone: .info) {
                        Text("Ticker unavailable in this build — schedules run only via `JamfReports --tick` until the app is installed.")
                            .font(.callout)
                    }
                }
                masterCard
                if !workspace.automationHealthIssues.isEmpty || policy.isManaged {
                    HealthCard(issues: workspace.automationHealthIssues)
                }
                SplitCollectCard()
                // Notifications apply to any scheduled run — hand-built or managed —
                // so this card shows regardless of `isManaged`.
                NotificationsCard(profile: workspace.profile)
                if policy.isManaged {
                    freshnessCard
                    reportsCard
                    backupsCard
                    scheduleCard
                    exclusionsCard
                    GroupsCard(
                        reportGroups: policy.reportGroups,
                        discoveredProfiles: discoveredProfiles,
                        existingGroupNames: policy.reportGroups.map(\.name),
                        onRemove: removeGroup,
                        onAdd: addGroup
                    )
                }
                // About imported legacy plists, so not gated on the policy. This screen is managed-only.
                if !consolidationCandidates.isEmpty, let reason =
                    ScheduleConsolidation.retireBlockedReason(workspace.tickerStatus) {
                    RetireBlockedCard(candidates: consolidationCandidates, reason: reason)
                } else if !consolidationCandidates.isEmpty {
                    ConsolidationCard(
                        candidates: consolidationCandidates,
                        selectedForRemoval: $selectedForRemoval,
                        showRemovalConfirm: $showRemovalConfirm,
                        onConfirmRemoval: { Task { await removeSelectedAgents() } }
                    )
                }
            }
        }
        // Apply policy edits without a relaunch: `.task(id:)` re-runs (cancelling
        // the prior) on every change, so rapid edits debounce and only the
        // settled state refreshes what this screen shows.
        .task(id: policyRaw) { await applyPolicyChange() }
        // Keep the decoded `policy` @State in step with the persisted raw so
        // bindings and visibility gates read the fresh value after any write.
        .onChange(of: policyRaw) { _, newValue in
            policy = AutomationPolicy.parse(newValue)
        }
        // Seed the decoded policy on first appearance (onChange only fires on
        // subsequent edits).
        .task { policy = AutomationPolicy.parse(policyRaw) }
        // Discover profiles off-main once per profile switch (subprocess + I/O).
        .task(id: workspace.profile) { await loadDiscoveredProfiles() }
    }

    /// Refresh the consolidation candidates after a policy edit. Registering
    /// or unregistering the background item is owned by `AutomationTab` (the
    /// stable parent), so this view only recomputes what it displays. Candidate
    /// detection is a pure label comparison (`ManagedAutomation.owns`) over the
    /// legacy plists still on disk, independent of the ticker, so the two tasks
    /// need no ordering.
    private func applyPolicyChange() async {
        guard !workspace.demoMode else { return }
        do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
        await refreshConsolidationCandidates()
    }

    /// Load the discovered profiles off the main actor (subprocess + directory
    /// scan) and assign on main. Reset to empty in demo mode.
    private func loadDiscoveredProfiles() async {
        guard !workspace.demoMode else {
            discoveredProfiles = []
            return
        }
        let policy = self.policy
        let names = await Task.detached {
            ProfileService.listableWorkspaceNames(ProfileService.discoverLocal(), policy: policy)
        }.value
        discoveredProfiles = names
    }

    /// Recompute imported plists still loaded by launchd. About legacy
    /// plists, not the managed policy — reads the installed agents and the store once per call,
    /// off the main actor (L50).
    private func refreshConsolidationCandidates() async {
        guard !workspace.demoMode else {
            consolidationCandidates = []
            selectedForRemoval = []
            hasHandBuiltSchedule = false
            return
        }
        let (candidates, hasHandBuilt) = await Task.detached(priority: .utility) {
            let installed = LaunchAgentService.installedLegacy().schedules
            let records = ScheduleStore().loadOrEmpty()
            let fileNames = Set((try? FileManager.default.contentsOfDirectory(
                atPath: LaunchAgentService.agentsDir.path)) ?? [])
            return (ScheduleConsolidation.stillLoaded(
                installed: installed,
                storeLabels: ScheduleConsolidation.reproducedLabels(
                    records, agentsDir: LaunchAgentService.agentsDir),
                fileNames: fileNames), !records.isEmpty)
        }.value
        hasHandBuiltSchedule = hasHandBuilt
        consolidationCandidates = candidates
        let live = Set(consolidationCandidates.map(\.label))
        selectedForRemoval = selectedForRemoval.intersection(live)
    }

    /// Archive + remove the user-confirmed hand-built agents, then refresh. Under the tick lock,
    /// so no job is booted out while a collect, a report or a scheduled run holds it; refused
    /// with the usual notice then.
    private func removeSelectedAgents() async {
        let labels = Array(selectedForRemoval)
        guard !labels.isEmpty else { return }
        let result: LaunchAgentService.ConsolidationRemovalResult
        do {
            result = try await ScheduleConsolidation.retire(labels)
        } catch {
            workspace.toast = WorkspaceStore.collectFailureToast(
                error, operation: L("Retire & archive"))
            return
        }
        await refreshConsolidationCandidates()
        let n = result.removed.count
        let skipped = result.rejected.count + result.declined.count
        let message: String
        switch (n == 1, skipped > 0) {
        case (true, false): message = L("Retired \(n) hand-built schedule — archived under Application Support/JamfReports/archived-launchagents")
        case (true, true): message = L("Retired \(n) hand-built schedule (\(skipped) skipped) — archived under Application Support/JamfReports/archived-launchagents")
        case (false, false): message = L("Retired \(n) hand-built schedules — archived under Application Support/JamfReports/archived-launchagents")
        case (false, true): message = L("Retired \(n) hand-built schedules (\(skipped) skipped) — archived under Application Support/JamfReports/archived-launchagents")
        }
        workspace.toast = Toast(
            message: message,
            style: skipped == 0 ? .success : .danger
        )
    }

    // MARK: - Master

    private var masterCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: binding(\.isManaged)) {
                    Text("Manage automation").font(.headline)
                }
                .toggleStyle(.switch)
                Text("When on, the background item keeps every profile's jamf-cli data fresh and generates reports on the cadence below — no hand-built schedules needed. When off, nothing runs automatically from this policy.")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fgMuted)
            }
        }
    }

    // MARK: - Data freshness

    private var freshnessCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(L("Data Freshness"))
                Toggle("Keep data fresh daily", isOn: binding(\.freshnessEnabled))
                    .toggleStyle(.switch)
                Text(workspace.isSchoolWorkspace
                    ? "A daily collect of every Jamf School source, so the Overview, Devices and reports stay current."
                    : "A daily collect (everything except the two heavy per-device scans) so Trends and reports stay current.")
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                Divider().background(Theme.Colors.hairline)
                if workspace.environmentProducts.has(.jamfPro) || workspace.isSchoolWorkspace {
                    Toggle("Weekly deep scan", isOn: binding(\.scanEnabled))
                        .toggleStyle(.switch)
                    if policy.scanEnabled {
                        weekdayPicker(L("Scan day"), binding(\.scanWeekday))
                    }
                }
                // The policy covers every workspace; Jamf Pro and Jamf School each have a scan.
                Text(workspace.isSchoolWorkspace
                    ? "Once a week, reads each device's details (enrollment type, storage, battery) one device at a time. This setting applies to every workspace."
                    : "The two heavy per-device scans (patch and update failures) can stall on-prem Jamf Pro. Run them weekly, never daily.")
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
            }
        }
    }

    // MARK: - Reports

    private var reportsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(L("Reports"))
                Picker("Generate reports", selection: binding(\.reportsCadence)) {
                    Text("Off").tag(AutomationPolicy.ReportsCadence.off)
                    Text("Daily").tag(AutomationPolicy.ReportsCadence.daily)
                    Text("Weekly").tag(AutomationPolicy.ReportsCadence.weekly)
                    Text("Monthly").tag(AutomationPolicy.ReportsCadence.monthly)
                }
                .pickerStyle(.segmented)
                switch policy.reportsCadence {
                case .weekly:
                    weekdayPicker(L("Report day"), binding(\.reportsWeekday))
                case .monthly:
                    Stepper("Day of month: \(policy.reportsDayOfMonth)",
                            value: binding(\.reportsDayOfMonth), in: 1...28)
                case .daily, .off:
                    EmptyView()
                }
                Text("Reports generate from the already-fresh cache for every profile.")
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
            }
        }
    }

    // MARK: - Backups

    private var backupsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(L("Configuration Backups"))
                Toggle("Weekly configuration backup", isOn: binding(\.backupsEnabled))
                    .toggleStyle(.switch)
                if policy.backupsEnabled {
                    weekdayPicker(L("Backup day"), binding(\.backupsWeekday))
                }
            }
        }
    }

    // MARK: - Schedule time

    private var scheduleCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle(L("Run Time"))
                HStack {
                    Text("Run automation at")
                    TextField("06:00", text: binding(\.runTime))
                        .accessibilityLabel("Run automation at")
                        .frame(width: 80)
                        .textFieldStyle(.roundedBorder)
                }
                Text("Shared base time (24-hour HH:mm). Freshness, scan, reports, and backup are "
                    + "staggered a few minutes apart so on-prem Jamf Pro isn't hit all at once.")
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
            }
        }
    }

    // MARK: - Exclusions

    private var exclusionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle(L("Excluded Profiles"))
                if discoveredProfiles.isEmpty {
                    Text("No profiles discovered.").font(.footnote)
                        .foregroundStyle(Theme.Colors.fgMuted)
                } else {
                    ForEach(discoveredProfiles, id: \.self) { profile in
                        Toggle(profile, isOn: exclusionBinding(profile))
                            .toggleStyle(.checkbox)
                    }
                    Text("Excluded profiles are skipped by all managed automation (e.g. a dummy/test tenant).")
                        .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                }
            }
        }
    }

    // MARK: - Report group actions

    private func addGroup(name: String, profiles: [String]) {
        update {
            $0.reportGroups.append(ReportGroup(name: name, workspaces: profiles))
        }
    }

    private func removeGroup(_ group: ReportGroup) {
        update { $0.reportGroups.removeAll { $0.id == group.id } }
    }

    // MARK: - Helpers

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.headline)
    }

    private func weekdayPicker(_ label: String, _ value: Binding<Int>) -> some View {
        Picker(label, selection: value) {
            ForEach(0..<7, id: \.self) { index in
                Text(AutomationCardShared.weekdays[index]).tag(index)
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 220, alignment: .leading)
    }

    /// Two-way binding into the persisted policy for a single field.
    private func binding<T>(_ keyPath: WritableKeyPath<AutomationPolicy, T>) -> Binding<T> {
        Binding(
            get: { policy[keyPath: keyPath] },
            set: { newValue in update { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func exclusionBinding(_ profile: String) -> Binding<Bool> {
        Binding(
            get: { policy.excludedWorkspaces.contains(profile) },
            set: { excluded in
                update { p in
                    if excluded {
                        if !p.excludedWorkspaces.contains(profile) {
                            p.excludedWorkspaces.append(profile)
                        }
                    } else {
                        p.excludedWorkspaces.removeAll { $0 == profile }
                    }
                }
            }
        )
    }

    private func update(_ mutate: (inout AutomationPolicy) -> Void) {
        var p = AutomationPolicy.parse(policyRaw)
        mutate(&p)
        policyRaw = p.serialize()
    }
}

// MARK: - Shared card constants

private enum AutomationCardShared {
    static var weekdays: [String] {
        [L("Sun"), L("Mon"), L("Tue"), L("Wed"), L("Thu"), L("Fri"), L("Sat")]
    }

    static func sectionTitle(_ text: String) -> some View {
        Text(text).font(.headline)
    }
}

// MARK: - Automation health (dead-man switch, 2.6)

/// Overdue / failing scheduled runs — or a quiet "on time" row when managed
/// and everything is healthy. Absence of a run is signal, so the healthy
/// state is explicit rather than blank.
private struct HealthCard: View {
    let issues: [AutomationHealthIssue]

    @Environment(WorkspaceStore.self) private var workspace
    // Labels with a kickstart in flight — disables that row's button so a
    // double-click can't fire two overlapping "Run now" requests.
    @State private var runningLabels: Set<String> = []

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                AutomationCardShared.sectionTitle(L("Automation Health"))
                if issues.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(Theme.Colors.ok)
                            .accessibilityHidden(true)
                        Text("All scheduled runs on time.")
                            .font(.callout)
                            .foregroundStyle(Theme.Colors.fgMuted)
                    }
                } else {
                    ForEach(issues) { issue in
                        healthRow(issue)
                        Divider().background(Theme.Colors.hairline)
                    }
                }
            }
        }
    }

    private func healthRow(_ issue: AutomationHealthIssue) -> some View {
        // The buttons sit OUTSIDE the combined-accessibility group below so
        // VoiceOver still exposes each as its own tappable element — nesting a
        // Button inside `.accessibilityElement(children: .combine)` would
        // fold it into the row's summary label and lose its action.
        HStack(alignment: .top, spacing: 8) {
            healthSummary(issue)
            if issue.kind == .tickerDisabled {
                // Nothing is firing — the fix is in Login Items, not a re-run.
                PNPButton(title: L("Open Login Items"), size: .sm) {
                    workspace.tickerRegistrar.openLoginItems()
                }
            } else {
                // Only a MANAGED row is eligible — a hand-built agent's own
                // "Run now" lives on the Schedules screen, not here.
                if issue.isManagedAgent {
                    runNowButton(issue)
                }
                // A failing row now has somewhere to GO: the run log that
                // explains the failure. Overdue rows have no log to read
                // (nothing ran).
                if issue.offersRunHistory {
                    runHistoryButton
                }
            }
        }
    }

    /// Secondary action on a failing row — jumps to Run History via the app's
    /// `.navigateToTab` notification (same shape the other views post).
    private var runHistoryButton: some View {
        PNPButton(
            title: L("Run History"),
            icon: "list.bullet.rectangle",
            style: .ghost,
            size: .sm
        ) {
            NotificationCenter.default.post(
                name: .navigateToTab,
                object: nil,
                userInfo: ["tab": Tab.runs.rawValue]
            )
        }
        .help("Open Run History to read this schedule's run log.")
    }

    private func healthSummary(_ issue: AutomationHealthIssue) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: healthIcon(issue))
                .foregroundStyle(Theme.Colors.warn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.displayName).font(.callout.weight(.semibold))
                // The detail string is now multi-sentence (cause + remediation),
                // so let it wrap onto as many lines as it needs instead of being
                // squeezed by the trailing status label and buttons.
                Text(issue.rowDetail)
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(healthStatusLabel(issue))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.Colors.warn)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(healthAccessibilityLabel(issue))
    }

    private func runNowButton(_ issue: AutomationHealthIssue) -> some View {
        let isRunning = runningLabels.contains(issue.label)
        return PNPButton(
            title: isRunning ? L("Running…") : L("Run now"),
            icon: isRunning ? "hourglass" : "play.fill",
            size: .sm
        ) {
            Task { await runNow(issue) }
        }
        .disabled(isRunning)
        .help("Run this schedule now.")
    }

    private func runNow(_ issue: AutomationHealthIssue) async {
        guard !runningLabels.contains(issue.label) else { return }
        runningLabels.insert(issue.label)
        defer { runningLabels.remove(issue.label) }
        let started = await workspace.runNowFromHealthRow(label: issue.label)
        workspace.toast = Toast(
            message: started
                ? L("Run started for \(issue.displayName) — health updates when it finishes.")
                : L("Couldn't start \(issue.displayName) — see Console for details."),
            style: started ? .success : .danger
        )
    }

    private func healthAccessibilityLabel(_ issue: AutomationHealthIssue) -> String {
        "\(issue.displayName), \(healthStatusLabel(issue)). \(issue.rowDetail)"
    }

    private func healthStatusLabel(_ issue: AutomationHealthIssue) -> String {
        switch issue.kind {
        case .overdue: L("Overdue")
        case .failing: L("Failing")
        case .tickerDisabled:
            if issue.ticker == .notRegistered { L("Not starting") } else { L("Disabled") }
        case .warning: L("Warning")
        case .tickerSilent: L("Not starting")
        case .tickerUncheckable: L("Cannot check")
        }
    }

    private func healthIcon(_ issue: AutomationHealthIssue) -> String {
        switch issue.kind {
        case .overdue: "clock.badge.xmark"
        case .failing, .tickerDisabled, .tickerSilent: "xmark.octagon"
        case .warning, .tickerUncheckable: "exclamationmark.triangle"
        }
    }
}

// MARK: - Report groups

/// Lists the configured report groups and hosts the add-group form. Group
/// mutation flows back to the parent's persisted policy via the callbacks.
private struct GroupsCard: View {
    let reportGroups: [ReportGroup]
    let discoveredProfiles: [String]
    let existingGroupNames: [String]
    let onRemove: (ReportGroup) -> Void
    let onAdd: (String, [String]) -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                AutomationCardShared.sectionTitle(L("Report Groups"))
                Text("Each group's profiles roll up into one consolidated fleet report; profiles in no group get a per-profile report. Combine prod/dev/sandbox into one fleet, or make one group per customer.")
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)

                ForEach(reportGroups) { group in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name).font(.callout.weight(.semibold))
                            Text(group.workspaces.joined(separator: ", "))
                                .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                        }
                        Spacer()
                        Button(role: .destructive) { onRemove(group) } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove group \(group.name)")
                        .help("Remove this report group.")
                    }
                    Divider().background(Theme.Colors.hairline)
                }

                AddGroupForm(
                    discoveredProfiles: discoveredProfiles,
                    existingGroupNames: existingGroupNames,
                    onAdd: onAdd
                )
            }
        }
    }
}

/// The "new group" entry form. Owns the in-progress name/selection @State so a
/// keystroke here invalidates only this subtree, not the whole screen.
private struct AddGroupForm: View {
    let discoveredProfiles: [String]
    let existingGroupNames: [String]
    let onAdd: (String, [String]) -> Void

    @State private var newGroupName: String = ""
    @State private var newGroupProfiles: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("New group").font(.footnote.weight(.semibold))
            TextField("Group name (e.g. Production Fleet)", text: $newGroupName)
                .textFieldStyle(.roundedBorder)
            if !discoveredProfiles.isEmpty {
                ForEach(discoveredProfiles, id: \.self) { profile in
                    Toggle(profile, isOn: newGroupProfileBinding(profile))
                        .toggleStyle(.checkbox)
                }
            }
            PNPButton(title: L("Add group"), style: .gold, size: .sm) { addGroup() }
                .disabled(!canAddGroup)
        }
    }

    private var canAddGroup: Bool {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty
            && !newGroupProfiles.isEmpty
            && !existingGroupNames.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    private func addGroup() {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespaces)
        guard canAddGroup else { return }
        onAdd(trimmed, discoveredProfiles.filter(newGroupProfiles.contains))
        newGroupName = ""
        newGroupProfiles = []
    }

    private func newGroupProfileBinding(_ profile: String) -> Binding<Bool> {
        Binding(
            get: { newGroupProfiles.contains(profile) },
            set: { on in
                if on { newGroupProfiles.insert(profile) } else { newGroupProfiles.remove(profile) }
            }
        )
    }
}

// MARK: - Consolidation

/// Offers to retire imported LaunchAgent plists still loaded by launchd now
/// that their schedules run from the app's background item.
private struct ConsolidationCard: View {
    let candidates: [ScheduleConsolidation.Candidate]
    @Binding var selectedForRemoval: Set<String>
    @Binding var showRemovalConfirm: Bool
    let onConfirmRemoval: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                AutomationCardShared.sectionTitle(L("Schedules now run by \(ProductName.display)"))
                Text("""
                    These schedules were imported and now run from the \(ProductName.display) \
                    background item, but their old LaunchAgent files are still loaded — each runs \
                    twice per fire until retired. Retiring archives the file to this Mac's \
                    Application Support first.
                    """)
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)

                ForEach(candidates) { candidate in
                    Toggle(isOn: removalBinding(candidate.label)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.displayName).font(.callout.weight(.semibold))
                            Text("""
                                \(candidate.mode.displayTitle) · now run by the \
                                \(ProductName.display) background item
                                """)
                                .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                        }
                    }
                    .toggleStyle(.checkbox)
                    Divider().background(Theme.Colors.hairline)
                }

                PNPButton(
                    title: L("Retire \(selectedForRemoval.count) selected"),
                    style: .danger, size: .sm
                ) { showRemovalConfirm = true }
                .disabled(selectedForRemoval.isEmpty)
            }
        }
        .confirmationDialog(
            selectedForRemoval.count == 1
                ? L("Retire \(selectedForRemoval.count) hand-built schedule?")
                : L("Retire \(selectedForRemoval.count) hand-built schedules?"),
            isPresented: $showRemovalConfirm, titleVisibility: .visible
        ) {
            Button("Retire & archive", role: .destructive) {
                onConfirmRemoval()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each schedule is archived in Application Support/JamfReports/archived-launchagents and can be restored by copying its plist back to ~/Library/LaunchAgents.")
        }
    }

    private func removalBinding(_ label: String) -> Binding<Bool> {
        Binding(
            get: { selectedForRemoval.contains(label) },
            set: { isOn in
                if isOn { selectedForRemoval.insert(label) } else { selectedForRemoval.remove(label) }
            }
        )
    }
}

/// The consolidation card while Retire is not offered: why, and which schedules it is about.
private struct RetireBlockedCard: View {
    let candidates: [ScheduleConsolidation.Candidate]
    let reason: String

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                AutomationCardShared.sectionTitle(L("Old schedule files are still loaded"))
                Text(verbatim: reason)
                    .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                ForEach(candidates) { candidate in
                    Text(verbatim: candidate.displayName).font(.callout.weight(.semibold))
                }
            }
        }
    }
}

#if DEBUG
#Preview("Retire while the background item is off") {
    pagePreview(RetireBlockedCard(
        candidates: ["Nightly collect for the whole fleet, every workspace", "Weekly reports"]
            .map { .init(label: $0, displayName: $0, mode: .jamfCLIFull) },
        reason: ScheduleConsolidation.retireBlockedReason(.requiresApproval) ?? ""))
}

#Preview("Retire imported schedules") {
    pagePreview(ConsolidationCard(
        candidates: ["Nightly collect for the whole fleet, every workspace", "Weekly reports"]
            .map { .init(label: $0, displayName: $0, mode: .jamfCLIFull) },
        selectedForRemoval: .constant(["Weekly reports"]), showRemovalConfirm: .constant(false),
        onConfirmRemoval: {}))
}
#endif

// MARK: - Pure helpers (testable)

/// Whether the "Automation is off — not allowed to run in the background"
/// banner should show. `tickerStatus` alone isn't enough: a ticker that is
/// `.notRegistered`/`.requiresApproval` because NOTHING wants it running
/// (managed automation off, no hand-built schedules) is the correct state,
/// not a problem — only show the banner when something actually needs the
/// ticker. Shared by `AutomationView` and `SchedulesView` so both surfaces
/// agree.
func tickerDisabledBannerShouldShow(
    policy: AutomationPolicy, hasHandBuilt: Bool, tickerStatus: TickerStatus
) -> Bool {
    WorkspaceStore.wantsTicker(policy: policy, hasHandBuilt: hasHandBuilt)
        && (tickerStatus == .requiresApproval || tickerStatus == .notRegistered)
}

/// The sentence of that banner, or nil for none. An item that is not registered says so only
/// once a health pass has: the pass leaves it out while a registration holds the lock.
func tickerOffNoteText(
    policy: AutomationPolicy, hasHandBuilt: Bool, tickerStatus: TickerStatus,
    issues: [AutomationHealthIssue]
) -> String? {
    guard tickerDisabledBannerShouldShow(
        policy: policy, hasHandBuilt: hasHandBuilt, tickerStatus: tickerStatus)
    else { return nil }
    guard tickerStatus == .requiresApproval else {
        return issues.first { $0.ticker == .notRegistered }?.rowDetail
    }
    return L("""
        Automation is off: \(ProductName.display) is not allowed to run in the background. \
        Turn it on under Login Items › Allow in the Background (Login Items may list it as \
        \(ProductName.listedName)).
        """)
}

#if DEBUG
#Preview("Automation") { pagePreview(AutomationView()) }

#Preview("Automation health: scheduled runs not starting") {
    pagePreview(HealthCard(
        issues: AutomationHealth.silentTicker(.silent).map { [$0] } ?? []).padding())
}

#Preview("Automation health: a linked workspaces folder") {
    let reason = "The workspaces folder is a link into shared storage, which a teammate could "
        + "repoint; point Settings > Workspace at the folder it leads to"
    return pagePreview(HealthCard(issues: [
        AutomationHealthIssue(
            label: "nightly", displayName: "Managed: collect jamf-cli snapshots for every workspace",
            kind: .warning, isMulti: true, profile: "",
            expectedFire: nil, lastRunFinishedAt: nil, reason: reason),
        AutomationHealthIssue(
            label: "weekly", displayName: "Weekly report for prod", kind: .overdue,
            isMulti: false, profile: "prod",
            expectedFire: Date(timeIntervalSinceNow: -86_400), lastRunFinishedAt: nil,
            reason: reason),
    ]).padding())
}

#Preview("Automation health: failed runs with their cause") {
    // The longest cause on a managed row, which adds the Run now hint, and a hand-built one.
    pagePreview(HealthCard(issues: [
        AutomationHealthIssue(
            label: ManagedAutomation.label(for: .backup),
            displayName: "Managed: back up every workspace", kind: .failing, isMulti: true,
            profile: "", expectedFire: nil,
            lastRunFinishedAt: Date(timeIntervalSinceNow: -3_600), lastRunExitCode: 1,
            lastRunCause: .folderRefused),
        AutomationHealthIssue(
            label: "weekly", displayName: "Weekly report for school", kind: .failing,
            isMulti: false, profile: "school", expectedFire: nil,
            lastRunFinishedAt: Date(timeIntervalSinceNow: -7_200), lastRunExitCode: 1,
            lastRunCause: .signInRejected),
    ]).padding())
}
#endif
