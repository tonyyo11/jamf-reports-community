import SwiftUI

/// The Overview on a Jamf School workspace: today's device counts and School's own resource
/// counts from the newest snapshots (`SchoolFleetService`), and the Getting Started steps School
/// has. The history is on Trends (the School daily summary); the Jamf Pro Overview's cards
/// have nothing to read on School.
struct SchoolOverviewView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: SchoolFleetService.Snapshot = .empty
    /// The fleet scope the device tiles count under, read with the snapshot.
    @State private var scope: FleetScope = .whole
    /// The caption under the header, built once per load: what the scope left out of the device
    /// tiles, or that they could not be counted when config.yaml could not be read.
    @State private var scopeNote: FleetScopeNote?
    @State private var scanTurnedOff = false
    @State private var checklist: GettingStartedChecklist?
    /// From the School daily summaries, which the snapshot does not hold.
    @State private var platforms: PlatformOverview = .empty
    @State private var changes: OverviewChanges?
    @Environment(\.percentFormat) private var percentFormat
    /// The `dataSource` `snapshot` and `checklist` were read for; the content waits for it to
    /// match.
    @State private var loadedSource: String?
    @State private var reloads = 0
    @State private var health: OverviewHealth?
    @State private var collecting = CollectingSignals()
    @State private var isCollecting = false

    private var staleDays: Int { workspace.configState.staleRule.days }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Jamf School"),
                title: L("Overview"),
                subtitle: workspace.profile,
                // The demo dataset is fixed; an age measured from today would keep growing.
                lastModified: workspace.demoMode ? nil : snapshot.collectedAt
            )
            if workspace.showsPlatformLens { PlatformLensControl() }
            if loadedSource == dataSource { ScopeFootnote(note: scopeNote) }
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("overview"))
            } else {
                if let checklist, !checklist.isComplete {
                    GettingStartedCard(checklist: checklist, onAction: perform)
                }
                CollectingLine(
                    health: health, signals: collecting, isCollecting: isCollecting,
                    onCollect: collect, navigate: { navigate(to: $0) })
                OverviewIssuesBlock(health: health) { navigate(to: $0) }
                deviceTiles
                if let changes {
                    captioned {
                        OverviewChangesCard(
                            changes: changes,
                            today: workspace.demoMode
                                ? changes.day
                                : SummaryJSONParser.dateFormatter.string(from: Date()))
                    }
                }
                let shown = platforms.showing(workspace.platformLens)
                PlatformOverviewSection(overview: shown.overview, unlisted: shown.unlisted)
                if let health = SchoolDeviceHealth(snapshot, scanTurnedOff: scanTurnedOff) {
                    captioned { SchoolDeviceHealthCard(health: health) }
                }
                if !snapshot.depDevices.isEmpty {
                    captioned { SchoolADECard(devices: snapshot.depDevices) }
                } else if snapshot.unreadable.contains(SchoolFleetService.depDevicesKind) {
                    captioned { SchoolUnreadCard(title: L("Automated Device Enrollment")) }
                }
                resources
                if snapshot.nothingCollected { emptyState }
            }
        }
        .tint(Theme.Colors.goldBright)
        .loadsOverviewHealth(into: $health)
        .tracksCollecting(into: $collecting)
        .onChange(of: collecting.folderRefusal) { _, _ in reloads += 1 }
        .task(id: "\(dataSource)|\(reloads)|\(scopeKey)") {
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    private func captioned<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        AllPlatformsCaptioned(lensed: workspace.platformLens != nil, content: content)
    }

    @ViewBuilder private var deviceTiles: some View {
        if let values = schoolOverviewTileValues(
            snapshot, staleDays: staleDays, demoMode: workspace.demoMode, scope: scope) {
            captioned { SchoolDeviceTiles(values: values) { values.query($0).open() } }
        } else if snapshot.unreadable.contains(SchoolFleetService.devicesKind) {
            captioned { SchoolUnreadCard(title: L("Devices")) }
        }
    }

    @ViewBuilder private var resources: some View {
        if snapshot.unreadable.contains(SchoolFleetService.overviewKind) {
            captioned { SchoolUnreadCard(title: L("In Jamf School")) }
        } else if !snapshot.overview.isEmpty {
            captioned { resourcesCard }
        }
    }

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "graduationcap",
                title: L("No Jamf School data yet"),
                message: L("Collect from Jamf School to see its devices, users and classes here."),
                primaryAction: workspace.firstCollectEmptyAction()
            )
        }
    }

    /// One tile per line `jamf-cli school overview` prints, in its order.
    private var resourcesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("In Jamf School"))
                EqualHeightTileGrid(minTileWidth: 160) {
                    ForEach(snapshot.overview) { row in
                        StatTile(label: row.resource, value: row.value.isEmpty ? "—" : row.value,
                                 sub: row.section == row.resource ? nil : row.section,
                                 fillsHeight: true)
                            .countHelp(.inJamfSchool(resource: row.resource))
                    }
                }
            }
        }
    }

    // MARK: - Loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// What reloads the scope: a save or a collect for a live workspace (the saved file is what
    /// counts, so an unsaved toggle reloads nothing), the live setting for the demo.
    private var scopeKey: String {
        workspace.demoMode
            ? "\(workspace.demoFleetScope.excludesUnmanaged)" : "\(workspace.overviewReloadCount)"
    }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source {
            loadedSource = nil; snapshot = .empty; checklist = nil; platforms = .empty; changes = nil
            scopeNote = nil
        }
        let profile = workspace.profile
        guard let scope = await ScreenLoad.scope(
            of: workspace, stillCurrent: { source == dataSource }) else { return }
        if workspace.demoMode {
            // The demo district, never this Mac's workspace; its checklist is done.
            self.scope = scope
            snapshot = DemoData.schoolSnapshot
            scopeNote = Self.scopeNote(snapshot: snapshot, scope: scope)
            platforms = DemoData.platformOverview(for: profile, scope: scope)
            workspace.revalidateLens(
                platforms: TrendPlatforms.lensChoices(
                    DemoData.platforms(for: profile, scope: scope)),
                for: profile)
            changes = DemoData.overviewChanges(
                for: profile, format: percentFormat, scope: scope)
            loadedSource = source
            return
        }
        guard ProfileService.isValid(profile) else {
            loadedSource = source
            return
        }
        let connected = !workspace.profiles.isEmpty
        let format = percentFormat
        guard let (
            loaded, scheduled, scheduleUnknown, reported, scanOff, built, changed, choices, refusal
        ) = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: {
                let loaded = SchoolFleetService.load(profile: profile)
                let scanOff = ReportEngine.schoolScanTurnedOff(profile: profile)
                // A list that cannot be read says nothing about hand-built schedules: not "none".
                let stored = ScheduleStore().readLogged()
                let policy = AutomationPolicy.current()
                let scheduled = scheduleCovered(
                    hasAgent: hasRunnableSchedule(stored, profile: profile),
                    policyIsManaged: policy.isManaged,
                    excluded: policy.excludedWorkspaces.contains(profile))
                let reported = !ReportLibrary().list(profile: profile).isEmpty
                let summaries = TrendStore.readSummaries(profile: profile)
                let built = PlatformOverview.build(summaries)
                let changed = OverviewChanges.build(summaries: summaries, format: format)
                let choices = TrendPlatforms.lensChoices(TrendPlatforms.ordered(summaries))
                return (loaded, scheduled, stored == nil && !scheduled, reported, scanOff, built,
                        changed, choices, CollectingSignals.refusal(for: profile))
            }
        ) else { return }
        snapshot = loaded
        self.scope = scope
        scopeNote = Self.scopeNote(snapshot: loaded, scope: scope)
        scanTurnedOff = scanOff
        platforms = built
        changes = changed
        workspace.revalidateLens(platforms: choices, for: profile)
        checklist = .buildSchool(
            connected: connected, collected: loaded.hasCollectedSnapshot,
            scheduled: scheduled, scheduleUnknown: scheduleUnknown, reported: reported,
            folderNotUsed: refusal.map {
                SourcesView.dataFolderNotUsedText($0, doctorAvailable: false)
            })
        loadedSource = source
    }

    /// The caption: what the scope left out of the device tiles with the switch on, that neither
    /// Macs nor mobile devices could be counted when config.yaml could not be read, nil with the
    /// switch off.
    static func scopeNote(
        snapshot: SchoolFleetService.Snapshot, scope: FleetScope
    ) -> FleetScopeNote? {
        if scope.unreadable { return snapshot.unreadableScopeNote }
        return scope.excludesUnmanaged ? snapshot.scoped(by: scope).scopeNote : nil
    }

    private func navigate(to tab: Tab) {
        NotificationCenter.default.post(
            name: .navigateToTab, object: nil, userInfo: ["tab": tab.rawValue])
    }

    private func collect() {
        guard !isCollecting else { return }
        isCollecting = true
        Task {
            await workspace.runFirstCollect()
            reloads += 1
            isCollecting = false
        }
    }

    private func perform(_ step: GettingStartedStep) {
        switch step.kind {
        case .collect where step.blockedByFolder:
            navigate(to: .sources)
        case .collect:
            collect()
        default:
            NotificationCenter.default.post(
                name: .navigateToTab, object: nil,
                userInfo: ["tab": step.destinationTab])
        }
    }
}

/// The School Overview's device tiles; nil when no device file was read, so no count shows.
/// Check-in ages are judged at that file's date, never later than `now`, as the Devices list
/// judges them.
func schoolOverviewTileValues(
    _ snapshot: SchoolFleetService.Snapshot, staleDays: Int, demoMode: Bool, scope: FleetScope,
    now: Date = Date()
) -> SchoolTileValues? {
    guard let collected = snapshot.devicesDate else { return nil }
    return SchoolTileValues.make(
        snapshot: snapshot, staleDays: staleDays,
        now: demoMode ? DemoData.referenceDate : JudgingDate.file(collected, run: now).day,
        scope: scope)
}

/// A list that did not read keeps its place on the page and says so.
struct SchoolUnreadCard: View {
    let title: String

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                SectionHeader(title: title)
                Text(L("could not be read")).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

#if DEBUG
#Preview("School Overview") {
    sortedPagePreview(
        SchoolOverviewView(), sorts: [:], height: 4_800, workspace: schoolPreviewWorkspace())
}

/// The unmanaged switch on: the device tiles' scope note at the top of the page.
#Preview("School Overview: unmanaged left out") {
    let workspace = schoolPreviewWorkspace()
    workspace.configState.excludeUnmanaged = true
    return sortedPagePreview(SchoolOverviewView(), sorts: [:], height: 1_400, workspace: workspace)
}

#Preview("School Overview, device and overview lists not read") {
    pagePreview(
        VStack(spacing: Theme.Metrics.pagePadH) {
            SchoolUnreadCard(title: L("Devices"))
            SchoolUnreadCard(title: L("In Jamf School"))
        }
        .padding(Theme.Metrics.pagePadH))
}

/// Only the users list collected: the health card has its figures, and the page no longer says
/// there is no Jamf School data.
#Preview("School Overview: only users collected") {
    var snapshot = SchoolFleetService.Snapshot.empty
    snapshot.users = [2, 0, 1].map { SchoolFleetService.UserRow(deviceCount: $0) }
    snapshot.listRead = true
    return pagePreview(
        VStack {
            if let health = SchoolDeviceHealth(snapshot) {
                SchoolDeviceHealthCard(health: health)
            }
        }
        .padding(Theme.Metrics.pagePadH))
}

#Preview("School Overview, enrollment sorted by status") {
    sortedPagePreview(
        SchoolOverviewView(), sorts: ["tableSort.school.ade": "status:asc"], height: 4_800,
        workspace: schoolPreviewWorkspace())
}
#endif
