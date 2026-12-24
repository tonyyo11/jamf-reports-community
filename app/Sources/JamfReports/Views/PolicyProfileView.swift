import SwiftUI

/// Policy and Profile health dashboard. Surfaces Jamf Pro policy configuration
/// findings and profile assignment failures from `pro report policy-status` and
/// `pro report profile-status` snapshots. Lifts the policy health monitoring
/// from Excel reports into a live, on-screen dashboard.
struct PolicyProfileView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: PolicyHealthService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// The caption: these figures count every device whatever the unmanaged switch says.
    @State private var wholeFleetNote: FleetScopeNote?
    @State private var selectedTab: Tab
    /// Each table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is its default.
    @AppStorage("tableSort.policies.findings") private var findingsSortRaw = ""
    @AppStorage("tableSort.policies.profiles") private var profilesSortRaw = ""

    /// What demo mode shows; a preview passes a snapshot with a failure in it.
    private let demoSnapshot: PolicyHealthService.Snapshot

    init(
        demoSnapshot: PolicyHealthService.Snapshot = DemoData.policyHealth,
        selectedTab: Tab = .policies
    ) {
        self.demoSnapshot = demoSnapshot
        _selectedTab = State(initialValue: selectedTab)
    }

    enum Tab: String, CaseIterable {
        case policies = "policies"
        case profiles = "profiles"

        var label: String {
            switch self {
            case .policies: L("Policies")
            case .profiles: L("Profiles")
            }
        }

        var icon: String? {
            switch self {
            case .policies: "doc.text"
            case .profiles: "gear"
            }
        }
    }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Operations"),
                title: L("Policy & Profile Health"),
                subtitle: subtitle,
                // The demo dataset is frozen on purpose; an age warning on it is noise.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: wholeFleetNote)

            SegmentedControl(
                selection: $selectedTab,
                options: Tab.allCases.map { ($0, $0.label, $0.icon) }
            )

            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("policies and profiles"))
            } else if let failure = snapshot.loadError, !snapshot.hasData {
                ReadFailureCard(
                    title: L("Couldn't read policy and profile data"),
                    text: PolicyHealthService.text(for: failure),
                    remedy: failure.remedyTab) { reloads += 1 }
            } else {
                if let failure = snapshot.loadError {
                    PartialReadBanner(
                        text: PolicyHealthService.text(for: failure), retry: { reloads += 1 })
                }
                // Shared StaleDataBanner surfaces snapshot freshness above the main content.
                // Suppressed in demo mode (the demo dataset is intentionally static and
                // not user-perceivably "stale"). Renders nothing when source is .fresh.
                if !workspace.demoMode {
                    CollectNowBanner(source: snapshot.cacheSource, tiers: [.refresh, .inventory])
                    // Per-kind file dates are the honest per-screen signal here;
                    // digest-level collectionSources belongs on summary screens only.
                    FreshnessChipRow(
                        sourceDates: snapshot.sourceDates,
                        expectedKinds: Self.expectedFreshnessKinds(snapshot)
                    )
                }

                switch (selectedTab, Self.content(of: snapshot, selectedTab)) {
                case (.policies, .figures):
                    policyKpiGrid
                    if !snapshot.findings.isEmpty {
                        findingsCard
                    }
                case (.policies, .unread):
                    unreadHalfCard(L("The policy snapshot could not be read, so there are no policy figures to show."))
                case (.policies, .empty):
                    policyEmptyState
                case (.profiles, .figures):
                    profileKpiGrid
                    if snapshot.profiles.isEmpty {
                        profileHealthyCard
                    } else {
                        profileStatusCard
                    }
                case (.profiles, .unread):
                    unreadHalfCard(L("The profile snapshot could not be read, so there are no profile figures to show."))
                case (.profiles, .empty):
                    profileEmptyState
                }
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .wholeFleetCaption(note: $wholeFleetNote)
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    /// What a tab shows: its figures, a line saying its file could not be read, or the "no data
    /// yet" state. A half that was never collected beside a damaged one stays `.empty`.
    enum TabContent: Equatable { case figures, unread, empty }

    /// A kind that is there and did not read has no date, so a "never" chip would sit beside the
    /// banner that says it could not be read.
    static func expectedFreshnessKinds(_ snapshot: PolicyHealthService.Snapshot) -> [String] {
        ["policy-status", "profile-status"].filter { !snapshot.unreadableKinds.contains($0) }
    }

    nonisolated static func content(
        of snapshot: PolicyHealthService.Snapshot, _ tab: Tab
    ) -> TabContent {
        let (hasFigures, kind) = tab == .policies
            ? (snapshot.summary != nil || !snapshot.findings.isEmpty, "policy-status")
            : (snapshot.hasProfileData, "profile-status")
        if hasFigures { return .figures }
        return snapshot.unreadableKinds.contains(kind) ? .unread : .empty
    }

    /// What a tab says when the half it shows could not be read.
    private func unreadHalfCard(_ text: String) -> some View {
        Card(padding: 24) {
            Text(text)
                .font(.callout)
                .foregroundStyle(Theme.Text.secondary)
        }
    }

    private var subtitle: String? {
        switch selectedTab {
        case .policies:
            guard let summary = snapshot.summary else { return nil }
            let totalFindings = snapshot.findings.count
            return (totalFindings == 1 ? L("\(summary.totalPolicies) policies tracked, \(totalFindings) finding identified.") : L("\(summary.totalPolicies) policies tracked, \(totalFindings) findings identified."))
        case .profiles:
            guard snapshot.hasProfileData else { return nil }
            let count = snapshot.profilesWithFailures
            guard let days = snapshot.profileLookbackDays else {
                return count == 1 ? L("\(count) profile with failures.") : L("\(count) profiles with failures.")
            }
            return count == 1
                ? L("\(count) profile with failures in the last \(days) days.")
                : L("\(count) profiles with failures in the last \(days) days.")
        }
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source { loadedSource = nil; snapshot = .empty }
        guard !workspace.demoMode else {
            snapshot = demoSnapshot
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { PolicyHealthService.load(profile: profile) }
        ) else { return }
        snapshot = loaded
        loadedSource = source
    }

    // MARK: - Policy Sections

    private var policyEmptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "list.bullet.indent",
                title: L("No policy data yet"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or run this command."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: ["policy-status"])],
                primaryAction: workspace.collectEmptyAction(tiers: [.refresh, .inventory])
            )
        }
    }

    private var policyKpiGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            if let summary = snapshot.summary {
                StatTile(
                    label: L("Total Policies"),
                    value: "\(summary.totalPolicies)",
                    sub: L("Tracked in Jamf Pro"),
                    fillsHeight: true
                )
                StatTile(
                    label: L("Enabled"),
                    value: "\(summary.enabled)",
                    sub: L("Active policies"),
                    fillsHeight: true
                )
                StatTile(
                    label: L("Disabled"),
                    value: "\(summary.disabled)",
                    sub: L("Inactive policies"),
                    fillsHeight: true
                )
                StatTile(
                    label: L("Config Findings"),
                    value: "\(summary.configFindings)",
                    sub: Self.configFindingsCaption(warnings: summary.warnings, info: summary.info),
                    fillsHeight: true
                )
                StatTile(
                    label: L("Warnings"),
                    value: "\(summary.warnings)",
                    sub: L("Configuration warnings"),
                    fillsHeight: true
                )
                StatTile(
                    label: L("Info"),
                    value: "\(summary.info)",
                    sub: L("Informational notices"),
                    fillsHeight: true
                )
            }
        }
    }

    private var findingsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Configuration Findings"), trailingTag: snapshot.findings.count <= 100 ? nil : L("\(min(100, snapshot.findings.count)) of \(snapshot.findings.count)"))
                // Its widest pill with the icon every severity pill draws, and its title.
                let severity = PageTableMetrics.pillColumn(
                    ManagementDetail.findingSeverityLabels, floor: 90, title: L("Severity"),
                    glyph: true, icons: [Theme.Severity.critical, .high, .low].map(\.systemImage),
                    sortable: true)
                let rows = sortedFindings
                Table(rows, sortOrder: findingsSort) {
                    TableColumn("Severity", sortUsing: findingToken(.severity)) { finding in
                        Pill(
                            text: ManagementDetail.severityValue(finding.severity),
                            tone: Self.severityTone(for: finding.severity),
                            icon: Self.severityIcon(for: finding.severity)
                        )
                        .accessibilityLabel("\(ManagementDetail.severityValue(finding.severity)) severity")
                    }
                    .width(min: severity, ideal: severity)

                    TableColumn("Policy", sortUsing: findingToken(.policy)) { finding in
                        Text(finding.policy)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.Colors.fg)
                            .tableCellText(finding.policy)
                            .accessibilityLabel("\(finding.policy), policy name")
                    }
                    .width(min: 180, ideal: 180)

                    // jamf-cli's detail restates the check ("No scope" beside "No targets in
                    // scope"), so one column shows its sentence, or the check's name without one.
                    TableColumn("Finding", sortUsing: findingToken(.finding)) { finding in
                        let text = Self.findingText(finding)
                        Text(text)
                            .font(.callout)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .tableCellText(text)
                    }
                    .width(min: 200, ideal: 270)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let finding = rows.first(where: { $0.id == ids.first }) {
                        Button(L("Copy Policy Name")) { SystemActions.copyToClipboard(finding.policy) }
                        OpenInJamfProItem(
                            url: Int(finding.policyId).flatMap { workspace.consoleURL(forPolicyID: $0) })
                    }
                }
                .pageTableHeight(rows: rows.count, columns: [severity, 180, 270])
            }
        }
    }

    private var sortedFindings: [PolicyFinding] {
        AppLogger.signpost("table-sort") {
            Self.sortedShownFindings(snapshot.findings, by: findingsSort.wrappedValue.first)
        }
    }

    /// The cap picks the rows (the worst 100); the sort only orders them (D6).
    nonisolated static func sortedShownFindings(
        _ findings: [PolicyFinding], by sort: TableSort<PolicyFinding>?, limit: Int = 100
    ) -> [PolicyFinding] {
        TableSort.sorted(shownFindings(findings, limit: limit), by: sort, value: findingSortValue)
    }

    private var findingsSort: Binding<[TableSort<PolicyFinding>]> {
        TableSort.binding(
            raw: $findingsSortRaw, default: Self.findingDefaultSort, columns: Self.findingColumns)
    }

    private var sortedProfiles: [PolicyHealthService.ProfileFailure] {
        AppLogger.signpost("table-sort") {
            TableSort.sorted(
                snapshot.profiles, by: profilesSort.wrappedValue.first,
                value: Self.profileSortValue)
        }
    }

    private var profilesSort: Binding<[TableSort<PolicyHealthService.ProfileFailure>]> {
        TableSort.binding(
            raw: $profilesSortRaw, default: nil, columns: Self.profileColumns)
    }

    /// The first click sorts in `order`: a count opens largest first, severity most severe first.
    private func findingToken(
        _ column: FindingColumn, order: SortOrder = .forward
    ) -> TableSort<PolicyFinding> {
        TableSort(column: column.rawValue, order: order)
    }

    private func profileToken(
        _ column: ProfileColumn, order: SortOrder = .forward
    ) -> TableSort<PolicyHealthService.ProfileFailure> {
        TableSort(column: column.rawValue, order: order)
    }

    /// The most severe findings: sorted before the cut, so a critical one is never left out.
    nonisolated static func shownFindings(
        _ findings: [PolicyFinding], limit: Int = 100
    ) -> [PolicyFinding] {
        Array(findings.sorted {
            severityPriority($0.severity) < severityPriority($1.severity)
        }.prefix(limit))
    }

    nonisolated static func severityTone(for severity: String) -> Pill.Tone {
        switch severityPriority(severity) {
        case 0: .danger
        case 1: .warn
        default: .muted
        }
    }

    nonisolated static func severityIcon(for severity: String) -> String {
        switch severityPriority(severity) {
        case 0: Theme.Severity.critical.systemImage
        case 1: Theme.Severity.high.systemImage
        default: Theme.Severity.low.systemImage
        }
    }

    /// The one rule for a finding's severity text: the cap, the sort, the pill and its icon all
    /// read it, so a word that is neither critical nor warning is Info in every one of them.
    nonisolated static func severityPriority(_ severity: String) -> Int {
        let lower = severity.lowercased()
        if lower.contains("critical") { return 0 }
        if lower.contains("warning") { return 1 }
        return 2
    }

    // MARK: - Profile Sections

    private var profileEmptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "doc.badge.gearshape",
                title: L("No profile data yet"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or run this command."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: ["profile-status"])],
                primaryAction: workspace.collectEmptyAction(tiers: [.refresh, .inventory])
            )
        }
    }

    private var profileHealthyCard: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "checkmark.seal",
                title: L("No profile failures"),
                message: lookbackMessage
            )
        }
    }

    private var lookbackMessage: String {
        let days = snapshot.profileLookbackDays.map { L("the last \($0) days") } ?? L("the lookback window")
        return L("No configuration profile reported installation errors in \(days).")
    }

    private var profileKpiGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            StatTile(
                label: L("Total Errors"),
                value: Self.countText(snapshot.profileTotalErrors),
                sub: L("Profile installation errors"),
                fillsHeight: true
            )
            StatTile(
                label: L("Profiles with Failures"),
                value: "\(snapshot.profilesWithFailures)",
                sub: L("Requiring attention"),
                fillsHeight: true
            )
            StatTile(
                label: L("Devices Affected"),
                value: snapshot.profileDevicesAffected.map { "\($0)" } ?? "—",
                sub: L("Unique devices with errors"),
                fillsHeight: true
            )
            StatTile(
                label: L("Lookback"),
                value: snapshot.profileLookbackDays.map { "\($0)d" } ?? "—",
                sub: L("Report window"),
                fillsHeight: true
            )
        }
    }

    private var profileStatusCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Profile Failures"))
                // Headers keep room for the sort chevron beside their title.
                let deviceType = PageTableMetrics.headerFit(
                    L("Device Type"), min: 90, ideal: 90, sortable: true)
                let errors = PageTableMetrics.headerFit(
                    L("Errors"), min: 60, ideal: 60, sortable: true)
                let devices = PageTableMetrics.headerFit(
                    L("Devices"), min: 60, ideal: 60, sortable: true)
                let lastError = PageTableMetrics.headerFit(
                    L("Last Error"), min: 90, ideal: 90, sortable: true)
                Table(sortedProfiles, sortOrder: profilesSort) {
                    TableColumn("Profile", sortUsing: profileToken(.profile)) { profile in
                        Text(profile.name)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(profile.failed ? Theme.Colors.danger : Theme.Colors.fg)
                            .tableCellText(profile.name)
                            .accessibilityLabel("\(profile.name), profile name")
                    }
                    .width(min: 180, ideal: 180)

                    TableColumn("Device Type", sortUsing: profileToken(.deviceType)) { profile in
                        let shown = ManagementDetail.deviceTypeValue(profile.deviceType)
                        Text(shown)
                            .font(.callout)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .tableCellText(shown)
                    }
                    .width(min: deviceType.min, ideal: deviceType.ideal)

                    TableColumn("Errors", sortUsing: profileToken(.errors, order: .reverse)) { profile in
                        Text(Self.countText(profile.errors))
                            .font(.caption.monospaced())
                            .foregroundStyle(profile.failed ? Theme.Colors.danger : Theme.Text.tertiary(contrast))
                            .monospacedDigit()
                            .accessibilityLabel(Self.errorsLabel(profile.errors))
                    }
                    .width(min: errors.min, ideal: errors.ideal)

                    TableColumn("Devices", sortUsing: profileToken(.devices, order: .reverse)) { profile in
                        let shown = Self.countText(profile.devices)
                        Text(shown)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .monospacedDigit()
                            .tableCellText(shown)
                    }
                    .width(min: devices.min, ideal: devices.ideal)

                    TableColumn("Last Error", sortUsing: profileToken(.lastError, order: .reverse)) { profile in
                        let shown = profile.lastError.isEmpty ? "—" : profile.lastError
                        Text(shown)
                            .font(.callout)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .tableCellText(shown, nothing: profile.errors == 0)
                    }
                    .width(min: lastError.min, ideal: lastError.ideal)

                    TableColumn("Top Error", sortUsing: profileToken(.topError)) { profile in
                        let shown = profile.topError.isEmpty ? "—" : profile.topError
                        Text(shown)
                            .font(.callout)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .tableCellText(shown, nothing: profile.errors == 0)
                    }
                    .width(min: 180, ideal: 180)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let profile = snapshot.profiles.first(where: { $0.id == ids.first }) {
                        Button(L("Copy Profile Name")) { SystemActions.copyToClipboard(profile.name) }
                    }
                }
                .pageTableHeight(
                    rows: snapshot.profiles.count,
                    columns: [180, deviceType.ideal, errors.ideal, devices.ideal, lastError.ideal,
                              180])
            }
        }
    }

}

/// The sortable columns of the two tables and the value each sorts by. Column ids are fixed
/// English ids: they are also stored (`TableSort.stored`), so a title never stands in.
extension PolicyProfileView {
    enum FindingColumn: String, CaseIterable { case severity, policy, finding }
    enum ProfileColumn: String, CaseIterable {
        case profile, deviceType, errors, devices, lastError, topError
    }

    static let findingColumns = FindingColumn.allCases.map(\.rawValue)
    static let profileColumns = ProfileColumn.allCases.map(\.rawValue)

    /// Findings open most severe first, as the cap picks them. Profiles have no default: they
    /// open in the order the snapshot lists them.
    static let findingDefaultSort = TableSort<PolicyFinding>(column: FindingColumn.severity.rawValue)

    /// What the Finding cell shows: jamf-cli's sentence, or the check's name without one.
    nonisolated static func findingText(_ finding: PolicyFinding) -> String {
        finding.detail.isEmpty
            ? ManagementDetail.policyCheckValue(finding.check)
            : ManagementDetail.detailText(finding.detail)
    }

    /// Severity sorts by its rank (critical first), not its raw text.
    nonisolated static func findingSortValue(_ finding: PolicyFinding, _ column: String) -> SortValue? {
        switch FindingColumn(rawValue: column) {
        case .severity: .number(Double(severityPriority(finding.severity)))
        case .policy: SortValue.nonEmpty(finding.policy)
        case .finding: SortValue.nonEmpty(findingText(finding))
        case nil: nil
        }
    }

    /// The text a cell shows, absent where it is the dash.
    nonisolated private static func shownSortValue(_ shown: String) -> SortValue? {
        shown == "—" ? nil : SortValue.nonEmpty(shown)
    }

    /// An empty Last Error or Top Error and an unreported Device Type are dashes in the cell, so
    /// they are absent here.
    nonisolated static func profileSortValue(
        _ profile: PolicyHealthService.ProfileFailure, _ column: String
    ) -> SortValue? {
        switch ProfileColumn(rawValue: column) {
        case .profile: SortValue.nonEmpty(profile.name)
        case .deviceType: shownSortValue(ManagementDetail.deviceTypeValue(profile.deviceType))
        case .errors: profile.errors.map { .number(Double($0)) }
        case .devices: profile.devices.map { .number(Double($0)) }
        case .lastError: SortValue.nonEmpty(profile.lastError)
        case .topError: SortValue.nonEmpty(profile.topError)
        case nil: nil
        }
    }
}

extension PolicyProfileView {
    /// A count that was not reported or does not read is a dash, never 0.
    nonisolated static func countText(_ count: Int?) -> String { count.map { "\($0)" } ?? "—" }

    nonisolated static func errorsLabel(_ errors: Int?) -> String {
        guard let errors else { return L("Not reported") }
        return errors == 1 ? L("\(errors) error") : L("\(errors) errors")
    }

    /// "Requiring attention" only when a finding is a warning; info-only findings say so.
    nonisolated static func configFindingsCaption(warnings: Int, info: Int) -> String {
        guard warnings == 0, info > 0 else { return L("Requiring attention") }
        return L("\(info) informational")
    }
}

#if DEBUG
#Preview("Policy and profiles") { sortedPagePreview(PolicyProfileView(), sorts: [:]) }

/// The policy file is damaged and the profile file reads.
@MainActor private func policyFileUnreadable() -> PolicyHealthService.Snapshot {
    let demo = DemoData.policyHealth
    return PolicyHealthService.Snapshot(
        summary: nil, findings: [], profiles: demo.profiles,
        profileSummary: demo.profileSummary, sourceFile: demo.sourceFile,
        snapshotDate: demo.snapshotDate, sourceDates: demo.sourceDates,
        loadError: .damaged("policy-status_2026-12-20.json"),
        unreadableKinds: ["policy-status"])
}

/// The Policies tab, which the damaged file empties: the banner, and a line saying why there
/// is nothing to show.
#Preview("Policy and profiles: policy file unreadable") {
    pagePreview(PolicyProfileView(demoSnapshot: policyFileUnreadable(), selectedTab: .policies))
}

/// The Profiles tab beside the same damaged file: the banner over the profile rows that read.
#Preview("Policy and profiles: policy file unreadable, Profiles tab") {
    pagePreview(PolicyProfileView(demoSnapshot: policyFileUnreadable(), selectedTab: .profiles))
}

/// Nothing read: the error card.
#Preview("Policy and profiles: nothing read") {
    pagePreview(PolicyProfileView(
        demoSnapshot: .failed(.damaged("policy-status_2026-12-20.json"))))
}

#Preview("Policy and profiles: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(PolicyProfileView(), workspace: workspace)
}
#Preview("Profile failures") {
    sortedPagePreview(PolicyProfileView(selectedTab: .profiles), sorts: [:])
}
/// One profile's counts did not read: dashes in its row, and in the total that needs them.
#Preview("Profile failures, a count that does not read") {
    let unread = PolicyHealthService.ProfileFailure(
        id: "unread", name: "Wi-Fi Office", deviceType: "Computer", errors: nil, devices: nil,
        lastError: "", topError: "")
    pagePreview(PolicyProfileView(
        demoSnapshot: PolicyHealthService.Snapshot(
            summary: nil, findings: [], profiles: DemoData.policyHealth.profiles + [unread],
            profileSummary: nil, sourceFile: nil, snapshotDate: nil, loadError: nil),
        selectedTab: .profiles))
}
#Preview("Profile failures, sorted by errors") {
    sortedPagePreview(
        PolicyProfileView(selectedTab: .profiles),
        sorts: ["tableSort.policies.profiles": "errors:desc"])
}
#Preview("Policy and profiles, sorted") {
    sortedPagePreview(
        PolicyProfileView(),
        sorts: [
            "tableSort.policies.findings": "policy:asc",
            "tableSort.policies.profiles": "errors:desc",
        ])
}
#endif
