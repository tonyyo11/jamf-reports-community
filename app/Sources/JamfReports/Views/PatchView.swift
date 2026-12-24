import SwiftUI
import AppKit
import Charts

/// Patch management dashboard. Surfaces Jamf Pro patch-management status and
/// failure detail from `pro report patch-status` and `patch-status --scan-failures`
/// snapshots. Lifts the v3.5 "Patch Management Report" Excel sheet into a live,
/// on-screen dashboard.
struct PatchView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: PatchStatusService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    /// The caption: these figures count every device whatever the unmanaged switch says.
    @State private var wholeFleetNote: FleetScopeNote?
    @State private var reloads = 0
    /// title_id → release_date from the patch-release-dates snapshot.
    /// Empty when the snapshot hasn't been collected yet — table column shows "—".
    @State private var releaseLookup: [String: String] = [:]
    /// Per-title adoption velocity, computed off-main from dated patch-status
    /// history. Empty until a few days of collected history exist.
    @State private var velocity: [TitleVelocity] = []
    /// Every version window and the definitions sidecar, for the Version History card.
    @State private var versions: [VersionVelocity] = []
    @State private var versionDates: VersionDatesRead = .absent
    @State private var versionTitleId: String?
    @State private var versionsLoaded = false
    /// The Version History card's fleet figure and model key, set once per history load.
    @State private var versionSummary = FleetVersionSummary()
    @State private var historyRevision = 0
    /// Band the titles table is filtered to; a tile sets it and its chip clears it.
    @State private var titleFilter: TitleFilter?

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Operations"),
                title: L("Patch Compliance"),
                subtitle: subtitle,
                // The demo dataset is frozen on purpose; an age warning on it is noise.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: wholeFleetNote)
            // Shared StaleDataBanner surfaces snapshot freshness above the main content.
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("patch compliance"))
            } else {
                // Suppressed in demo mode (the demo dataset is intentionally static and
                // not user-perceivably "stale"). Renders nothing when source is .fresh.
                if !workspace.demoMode {
                    CollectNowBanner(source: snapshot.cacheSource, tiers: [.refresh, .scan])
                    // Per-kind file dates are the honest per-screen signal here;
                    // digest-level collectionSources belongs on summary screens only.
                    FreshnessChipRow(
                        sourceDates: snapshot.sourceDates,
                        expectedKinds: Self.expectedKinds(snapshot)
                    )
                }
                if snapshot.totalTitles == 0 {
                    emptyState
                    PatchUnreadableNotes(snapshot: snapshot)
                } else {
                    kpiGrid
                    patchTitlesCard
                    // Velocity needs dated patch history, which the demo does not
                    // have; the card would only show its placeholder.
                    if !workspace.demoMode {
                        patchVelocityCard
                    }
                    PatchVersionHistoryCard(
                        titles: snapshot.titles, versions: versions, dates: versionDates,
                        loaded: versionsLoaded, summary: versionSummary,
                        revision: historyRevision, titleId: $versionTitleId)
                    if !snapshot.failures.isEmpty {
                        recentFailuresCard
                    }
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

    private var subtitle: String? {
        guard snapshot.totalTitles > 0 else { return nil }
        return (snapshot.totalTitles == 1 ? L("\(snapshot.totalTitles) patch title tracked across the fleet.") : L("\(snapshot.totalTitles) patch titles tracked across the fleet."))
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source {
            loadedSource = nil
            snapshot = .empty
            releaseLookup = [:]
            velocity = []
            versions = []
            versionDates = .absent
            versionTitleId = nil
            versionsLoaded = false
            titleFilter = nil
        }
        // Demo mode shows no velocity card: the static demo dataset has no dated
        // history to derive a trend from.
        guard !workspace.demoMode else {
            snapshot = DemoData.patchStatus
            releaseLookup = DemoData.patchReleaseLookup
            velocity = []
            (versions, versionDates) = DemoData.patchVersionHistory
            versionSummary = PatchVelocityBuilder.summary(versions, now: daysBehindReferenceDate)
            historyRevision += 1
            versionsLoaded = true
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { (PatchStatusService.load(profile: profile),
                     PatchReleaseDateService.load(profile: profile)) }
        ) else { return }
        snapshot = loaded.0
        versionTitleId = Self.validTitle(versionTitleId, in: snapshot.titles)
        releaseLookup = PatchReleaseDateService.releaseDateLookup(from: loaded.1)
        loadedSource = source
        // The slow part: it walks every dated patch-status snapshot, so the table paints first.
        let releaseRows = loaded.1
        guard let computed = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { () -> ([TitleVelocity], [VersionVelocity], VersionDatesRead, Date) in
                let dir: URL
                do {
                    dir = try WorkspacePaths.dataDir(for: profile)
                } catch {
                    // Refused is not "not collected yet".
                    return ([], [], .unreadable(WorkspacePaths.dataDirRefusal(
                        error, profile: profile)), Date())
                }
                let built = PatchVelocityBuilder.computeWithVersions(
                    dataDir: dir, releaseRows: releaseRows)
                return (built.velocities, built.versions, built.versionDates, built.now)
            }
        ) else { return }
        (velocity, versions, versionDates) = (computed.0, computed.1, computed.2)
        versionSummary = PatchVelocityBuilder.summary(versions, now: computed.3)
        historyRevision += 1
        versionsLoaded = true
    }

    /// The chosen Version History title, or nil when a reload dropped it from `patch-status`.
    nonisolated static func validTitle(_ id: String?, in titles: [PatchStatusRow]) -> String? {
        guard let id, titles.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// The date Days Behind counts to: the demo's own "now", or today.
    private var daysBehindReferenceDate: Date {
        workspace.demoMode ? DemoData.referenceDate : Date()
    }

    // MARK: - Sections

    /// The kinds the chips expect: one that could not be read and has no file date is not "never
    /// collected", so no chip is drawn for it and the note says what is wrong.
    nonisolated static func expectedKinds(_ snapshot: PatchStatusService.Snapshot) -> [String] {
        let unread = [
            "patch-status": snapshot.summaryUnreadable,
            "patch-device-failures": snapshot.failuresUnreadable,
        ]
        return ["patch-status", "patch-device-failures"].filter {
            snapshot.sourceDates[$0] != nil || unread[$0] != true
        }
    }

    /// What is on disk and could not be read, for the state with no title: there the Failures
    /// tile that says a scan could not be read is not drawn.
    nonisolated static func unreadableNotes(_ snapshot: PatchStatusService.Snapshot) -> [String] {
        guard snapshot.totalTitles == 0 else { return [] }
        return (snapshot.summaryUnreadable ? [L("Status summary could not be read")] : [])
            + (snapshot.failuresUnreadable ? [L("Failure scan could not be read")] : [])
    }

    /// The empty card's title and message: a summary on disk that could not be read is not a
    /// collect never run.
    nonisolated static func emptyTitle(_ snapshot: PatchStatusService.Snapshot) -> String {
        snapshot.summaryUnreadable ? L("Patch status could not be read") : L("No patch data yet")
    }

    nonisolated static func emptyMessage(_ snapshot: PatchStatusService.Snapshot) -> String {
        snapshot.summaryUnreadable
            ? L("The patch status summary could not be read, so there is nothing to show here. Collect again, or check that the data folder holds a readable file.")
            : L("Collect data for this screen with the Collect now banner when it shows, or run this command.")
    }

    /// The empty card's one announcement when the summary was not read: what failed, how to
    /// fix it, and a failure scan not read either. Two posted at once cut each other off.
    nonisolated static func emptyAnnouncement(
        _ snapshot: PatchStatusService.Snapshot
    ) -> String? {
        guard snapshot.summaryUnreadable else { return nil }
        // The first note is the summary, which the card's title and message already say.
        return (["\(emptyTitle(snapshot)). \(emptyMessage(snapshot))"]
            + unreadableNotes(snapshot).dropFirst()).joined(separator: " ")
    }

    /// What the notes under the card say: nothing when the card says it.
    nonisolated static func notesAnnouncement(
        _ snapshot: PatchStatusService.Snapshot
    ) -> String? {
        snapshot.summaryUnreadable ? nil : unreadableNotes(snapshot).joined(separator: " ")
    }

    @ViewBuilder private var emptyState: some View {
        if let refusal = snapshot.folderRefusal {
            ReadFailureCard(refusedFolder: refusal) { reloads += 1 }
        } else {
            Self.emptyCard(
                snapshot, profile: workspace.profile,
                action: workspace.collectEmptyAction(tiers: [.refresh]))
        }
    }

    /// Takes what it draws, so a preview can draw it: the screen loads its own snapshot.
    fileprivate static func emptyCard(
        _ snapshot: PatchStatusService.Snapshot, profile: String, action: EmptyStateAction?
    ) -> some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: snapshot.summaryUnreadable
                    ? "exclamationmark.triangle" : "shippingbox",
                title: Self.emptyTitle(snapshot),
                message: Self.emptyMessage(snapshot),
                commands: [EmptyStateView.collectCommand(
                    profile: profile, kinds: ["patch-status"])],
                primaryAction: action
            )
            .announces(Self.emptyAnnouncement(snapshot))
        }
    }

    private var kpiGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            StatTile(
                label: L("Total Titles"),
                value: "\(snapshot.totalTitles)",
                sub: L("Patch titles tracked"),
                fillsHeight: true
            )
            StatTile(
                label: L("Fleet Compliance"),
                value: percentFormat.text(snapshot.fleetCompliancePct),
                sub: L("Weighted across all devices"),
                fillsHeight: true
            )
            .countHelp(.patchFleetCompliance)
            StatTile(
                label: L("Compliant Titles"),
                value: "\(snapshot.compliantTitleCount)",
                sub: L("≥90% compliance rate"),
                fillsHeight: true,
                action: titleFilterAction(.compliant, count: snapshot.compliantTitleCount),
                actionHint: L("Filters the patch titles table to compliant titles")
            )
            StatTile(
                label: L("Failing Titles"),
                value: "\(snapshot.failingTitleCount)",
                sub: L("<50% compliance rate"),
                fillsHeight: true,
                action: titleFilterAction(.failing, count: snapshot.failingTitleCount),
                actionHint: L("Filters the patch titles table to failing titles")
            )
            let failing = snapshot.devicesWithFailures
            let failingTile = Self.failuresTile(failing, unreadable: snapshot.failuresUnreadable)
            StatTile(
                label: L("Devices With Failures"),
                value: failingTile.value,
                sub: failingTile.sub,
                fillsHeight: true,
                // The 0 only keeps an unread count from linking: the tile shows a dash for nil.
                action: (failing ?? 0) > 0 ? {
                    Self.failuresQuery(failing ?? 0).open()
                } : nil,
                actionHint: L("Opens Devices, listing the Macs with a failed patch")
            )
        }
    }

    /// The Devices With Failures tile's figure and caption. No failure scan read: a dash and
    /// the reason, as the Failures column shows, where 0 would claim a fleet with none failing.
    /// A scan file that is there and cannot be read says so, not that no scan was run.
    nonisolated static func failuresTile(
        _ count: Int?, unreadable: Bool
    ) -> (value: String, sub: String) {
        guard let count else {
            let reason = unreadable
                ? L("Failure scan could not be read") : L("Failure scan not run")
            return ("—", reason)
        }
        return ("\(count)", L("Requiring attention"))
    }

    /// The Failures column's text for a title when no failure scan was read.
    nonisolated static func failuresColumnFallback(unreadable: Bool) -> String {
        unreadable ? L("Failure scan could not be read") : L("No failure scan collected")
    }

    /// The Macs with a failed patch, carrying the count the tile shows. The tile counts every
    /// Mac whatever the switch says, so the list opens with unmanaged ones included.
    nonisolated static func failuresQuery(_ count: Int) -> DeviceQuery {
        DeviceQuery(platforms: [.macOS], predicates: [.reading(.patchFailures, .some)],
                    shown: ShownFigure(count: count, figure: .other), listsWholeFleet: true)
    }

    /// Rows in the PNG export: the most that fit between the canvas's title and its source
    /// footer, with the "more titles not shown" line under them (`DashboardChartExportTests`
    /// renders this many and compares those two strips).
    nonisolated static let pngExportRowCap = 9

    /// The two title bands the KPI tiles count.
    enum TitleFilter {
        case compliant, failing

        var label: String {
            switch self {
            case .compliant: L("Compliant titles")
            case .failing: L("Failing titles")
            }
        }
    }

    /// The Title column's ideal: what the other five columns' `ideals` leave of the card (the
    /// page's table width less the card's 18 pt padding each side), between `titleFloor` and
    /// 130. Below the floor the table scrolls sideways instead.
    nonisolated static func titleWidth(others ideals: [CGFloat]) -> CGFloat {
        min(130, max(titleFloor, PageTableMetrics.pageTableWidth - 2 * 18
            - PageTableMetrics.columnsWidth(ideals + [0])))
    }

    /// "Google Chrome" (90 pt) and "Mozilla Firefox" (84) whole in callout medium; at 73 German
    /// read "Google Ch…".
    nonisolated static let titleFloor: CGFloat = 96

    /// The titles a tile counts: the same ratios `PatchStatusService.Snapshot` counts with.
    nonisolated static func titles(_ titles: [PatchStatusRow], in filter: TitleFilter?) -> [PatchStatusRow] {
        guard let filter else { return titles }
        return titles.filter { title in
            guard title.total > 0 else { return false }
            let pct = Double(title.onLatest) / Double(title.total) * 100.0
            return filter == .compliant ? pct >= 90.0 : pct < 50.0
        }
    }

    private func titleFilterAction(_ filter: TitleFilter, count: Int) -> (() -> Void)? {
        count > 0 ? { titleFilter = filter } : nil
    }

    private var patchTitlesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader(
                        title: L("Patch Titles"),
                        trailing: titleFilter == nil
                            ? nil : L("\(sortedTitles.count) of \(snapshot.titles.count) shown"))
                    if let titleFilter {
                        FilterChip(label: titleFilter.label) { self.titleFilter = nil }
                    }
                    PNPButton(
                        title: L("Export CSV"),
                        icon: "tablecells",
                        style: .neutral,
                        size: .sm,
                        action: exportPatchComplianceCSV
                    )
                    .accessibilityLabel("Export patch compliance report as CSV")
                    .help("Save the full patch compliance report as a CSV file")
                    PNPButton(
                        title: L("Export PNG"),
                        icon: "square.and.arrow.down",
                        style: .neutral,
                        size: .sm,
                        action: exportPatchTitlesTable
                    )
                    .accessibilityLabel("Export patch titles table as PNG")
                    .help("Save the patch titles table as a PNG image")
                }
                let failingDevices = snapshot.failingDevicesByTitle
                let noFailureScan = Self.failuresColumnFallback(
                    unreadable: snapshot.failuresUnreadable)
                // The longer headers ("Latest Version", "Days Behind") did not fit their columns
                // on a 640 pt page; the workbook keeps those names. Each header title keeps its
                // width in any language, and Title gives up what that costs: it takes what the
                // other five leave of the card (the page's table width less the card's 18 pt
                // padding each side), down to its floor; past that the table scrolls sideways
                // rather than cut the last column.
                let latest = PageTableMetrics.headerFit(
                    L("Latest"), min: 56, ideal: 60, max: 72)
                let released = PageTableMetrics.headerFit(
                    L("Released"), min: 58, ideal: 62, max: 70)
                let behind = PageTableMetrics.headerFit(
                    L("Behind"), min: 46, ideal: 48, max: 56)
                let compliance = PageTableMetrics.headerFit(
                    L("Compliance"), min: 76, ideal: 80, max: 90)
                let failures = PageTableMetrics.headerFit(
                    L("Failures"), min: 54, ideal: 56, max: 64)
                let others = [latest, released, behind, compliance, failures].map(\.ideal)
                let titleIdeal = Self.titleWidth(others: others)
                Table(sortedTitles) {
                    TableColumn("Title") { title in
                        Text(title.title)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.Colors.fg)
                            .lineLimit(1)
                            .help(title.title)
                            .accessibilityLabel("\(title.title), patch title")
                    }
                    .width(min: Self.titleFloor, ideal: titleIdeal)

                    // Seven columns did not fit the card on a 640 pt page, so On Latest is not
                    // drawn here; the workbook keeps it. Ideals plus spacing stay inside the
                    // card, and Title is the one uncapped column.
                    TableColumn("Latest") { title in
                        Text(title.latest)
                            .font(Theme.Fonts.mono(11))
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(title.latest)
                    }
                    .width(min: latest.min, ideal: latest.ideal, max: latest.max)

                    TableColumn("Released") { title in
                        let dateStr = releaseLookup[title.id] ?? ""
                        Text(dateStr.isEmpty ? "—" : IssuesBlockText.day(dateStr, yearUnlessCurrent: true))
                            .font(Theme.Fonts.mono(11))
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .accessibilityLabel(dateStr.isEmpty ? L("No release date") : L("Released \(dateStr)"))
                    }
                    .width(min: released.min, ideal: released.ideal, max: released.max)

                    TableColumn("Behind") { title in
                        let dateStr = releaseLookup[title.id] ?? ""
                        let days = PatchReleaseDateService.daysBehind(
                            releaseDate: dateStr, referenceDate: daysBehindReferenceDate)
                        // >30 days behind the latest release is the warn threshold —
                        // matches the failure-count warn styling in the Failures column. A title
                        // every device has at its latest version is behind nothing.
                        let allLatest =
                            PatchStatusService.parseCompliancePct(title.compliancePct) == 100
                        Text(days.map { "\($0)d" } ?? "—")
                            .font(Theme.Fonts.mono(11))
                            .foregroundStyle((days ?? 0) > 30 && !allLatest
                                             ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
                            .monospacedDigit()
                            .accessibilityLabel(days.map {
                                $0 == 1 ? L("\($0) day behind the latest release")
                                    : L("\($0) days behind the latest release")
                            } ?? L("Days behind unavailable"))
                    }
                    .width(min: behind.min, ideal: behind.ideal, max: behind.max)

                    TableColumn("Compliance") { title in
                        let pct = PatchStatusService.parseCompliancePct(title.compliancePct)
                        HStack(spacing: 3) {
                            Image(systemName: complianceIcon(for: pct))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(complianceColor(for: pct))
                            Text(pct == nil ? "—" : title.compliancePct)
                                .font(Theme.Fonts.mono(11, weight: .semibold))
                                .foregroundStyle(complianceColor(for: pct))
                                .monospacedDigit()
                        }
                        .accessibilityLabel(pct == nil ? L("No data yet")
                                            : L("\(title.compliancePct) compliance rate"))
                    }
                    .width(min: compliance.min, ideal: compliance.ideal, max: compliance.max)

                    TableColumn("Failures") { title in
                        // No failure scan read: a dash, not 0 failing devices.
                        let failureCount = failingDevices.map { $0[title.title] ?? 0 }
                        Text(failureCount.map { "\($0)" } ?? "—")
                            .font(Theme.Fonts.mono(11))
                            .foregroundStyle((failureCount ?? 0) > 0 ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
                            .monospacedDigit()
                            .accessibilityLabel(failureCount.map {
                                $0 == 1 ? L("\($0) device with patch failures")
                                    : L("\($0) devices with patch failures")
                            } ?? noFailureScan)
                            .countHelp(.patchFailures(failureCount))
                    }
                    .width(min: failures.min, ideal: failures.ideal, max: failures.max)
                }
                .pageTableHeight(
                    rows: sortedTitles.count, rowHeight: PageTableMetrics.textRowHeight,
                    columns: [titleIdeal] + others)
            }
        }
    }

    private var sortedTitles: [PatchStatusRow] {
        Self.titles(snapshot.titles, in: titleFilter).sorted(by: PatchStatusService.sortsBefore)
    }

    // MARK: - Patch Velocity

    /// The 5 titles adopting slowest (lowest known adoption %), oldest-data-first
    /// for ties. `nil` adoptionPct titles (no dated history yet) are excluded —
    /// they can't be ranked.
    private var slowestVelocityTitles: [TitleVelocity] {
        velocity
            .filter { $0.adoptionPct != nil }
            .sorted { ($0.adoptionPct ?? 0) < ($1.adoptionPct ?? 0) }
            .prefix(5)
            .map { $0 }
    }

    @ViewBuilder
    private var patchVelocityCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Patch Velocity"))
                if slowestVelocityTitles.isEmpty {
                    Text("Velocity appears after a few days of collected patch history.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    velocityRows
                    velocityChart
                    if releaseDatesUnavailable {
                        releaseDatesUnavailableCaption
                    }
                }
            }
        }
    }

    /// True when every displayed velocity row lacks a release date — the
    /// patch-release-dates snapshot has never been collected, so Days Behind
    /// and the 50%/90% milestones read "—" with no explanation otherwise.
    private var releaseDatesUnavailable: Bool {
        !slowestVelocityTitles.isEmpty
            && slowestVelocityTitles.allSatisfy { $0.releaseDate == nil }
    }

    private var releaseDatesUnavailableCaption: some View {
        Text("Release dates unavailable — days behind and adoption speed need the patch-release-dates snapshot.")
            .font(.caption2)
            .foregroundStyle(Theme.Colors.warn)
    }

    private var velocityRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(slowestVelocityTitles) { title in
                velocityRow(for: title)
            }
        }
    }

    private func velocityRow(for title: TitleVelocity) -> some View {
        let pctText = percentFormat.text(title.adoptionPct)
        let daysBehindText = title.daysBehind.map { L("\($0)d behind") } ?? "—"
        let milestoneText = velocityMilestoneText(for: title)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title.title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Theme.Colors.fg)
                Text(milestoneText)
                    .font(.caption2)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            Spacer(minLength: 8)
            Text(daysBehindText)
                .font(Theme.Fonts.mono(11))
                .foregroundStyle((title.daysBehind ?? 0) > 30 ? Theme.Colors.warn : Theme.Text.tertiary(contrast))
            Text(pctText)
                .font(Theme.Fonts.mono(12, weight: .semibold))
                .foregroundStyle(Theme.Colors.fg2)
                .frame(minWidth: 56, alignment: .trailing)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title.title), \(pctText) adopted, \(daysBehindText), \(milestoneText)")
    }

    private func velocityMilestoneText(for title: TitleVelocity) -> String {
        switch (title.daysTo50, title.daysTo90) {
        case let (d50?, d90?):
            return L("50% in \(d50)d · 90% in \(d90)d")
        case let (d50?, nil):
            return L("50% in \(d50)d")
        case let (nil, d90?):
            return L("90% in \(d90)d")
        default:
            return L("Adoption pace not yet available")
        }
    }

    /// Compact multi-series adoption chart for the slowest titles — same
    /// `ForEach` + `.foregroundStyle(by:)` + `.chartForegroundStyleScale`
    /// idiom TrendsView uses for its stacked mSCP band series. Values are
    /// precomputed as typed `let`s before the chart body; inline mixed-literal
    /// arithmetic inside a Chart body has previously broken the Swift 6.1 CI
    /// type-checker on this class.
    private var velocityChart: some View {
        let titles = slowestVelocityTitles
        let labels: [String] = titles.map(\.title)
        let colors: [Color] = Theme.ChartColors.colors(forTitles: labels)
        let guided = workspace.chartStory.tellsTakeaway
        return Chart {
            ForEach(titles) { title in
                ForEach(Array(title.series.enumerated()), id: \.offset) { _, point in
                    let pct: Double = point.adoptionPct
                    LineMark(
                        x: .value("Date", point.date),
                        y: .value("Adoption %", pct)
                    )
                    .foregroundStyle(by: .value("Title", title.title))
                    .interpolationMethod(.linear)
                    // The line's own symbol, not a second mark per point; a title with one
                    // measured day has no line, and the symbol keeps it visible.
                    .symbol(.circle)
                    .symbolSize(16)
                    .accessibilityLabel("\(title.title): \(percentFormat.text(pct)) adopted")
                }
            }
            if guided {
                velocityMilestoneMarks(titles)
                velocityEndLabels(titles, colors: colors)
            }
        }
        .chartYScale(domain: 0...100)
        .chartForegroundStyleScale(domain: labels, range: colors)
        // Guided, each line is named at its end, so the colour legend would say it twice;
        // `charts.story: plain` keeps the legend.
        .chartLegend(guided ? .hidden : .automatic)
        .chartXScale(range: .plotDimension(endPadding: guided ? Self.velocityLabelWidth + 6 : 0))
        .chartXAxis {
            AxisMarks {
                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                AxisValueLabel().font(.caption2.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) {
                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                AxisValueLabel().font(.caption2.monospaced())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
        .frame(height: 160)
        .accessibilityLabel("Adoption velocity for the \(titles.count) slowest-adopting patch titles")
    }

    nonisolated static let velocityLabelWidth: CGFloat = 140

    /// Faint 50% and 90% guides, and a diamond where each title first reached one: the
    /// crossings the rows below count in days.
    @ChartContentBuilder
    private func velocityMilestoneMarks(_ titles: [TitleVelocity]) -> some ChartContent {
        ForEach([50.0, 90.0], id: \.self) { level in
            RuleMark(y: .value("Milestone", level))
                .foregroundStyle(Theme.Colors.hairlineStrong)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .annotation(position: .top, alignment: .leading, spacing: 1) {
                    Text(PercentFormat.whole.text(level))
                        .font(.caption2)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
        }
        ForEach(titles) { title in
            ForEach(Self.milestoneCrossings(title.series), id: \.level) { crossing in
                PointMark(x: .value("Date", crossing.date), y: .value("Adoption %", crossing.pct))
                    .foregroundStyle(by: .value("Title", title.title))
                    .symbol(.diamond)
                    .symbolSize(44)
                    .accessibilityLabel(L("\(title.title) reached \(PercentFormat.whole.text(crossing.level))"))
            }
        }
    }

    /// Each title's name at the end of its line, spread so no two overlap.
    @ChartContentBuilder
    private func velocityEndLabels(_ titles: [TitleVelocity], colors: [Color]) -> some ChartContent {
        let ends = titles.map { $0.series.last }
        let placed = Self.spreadLabels(ends.map { $0?.adoptionPct ?? 0 }, minGap: 11, range: 4...100)
        ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
            if let end = ends[index] {
                PointMark(x: .value("Date", end.date), y: .value("Adoption %", placed[index]))
                    .symbolSize(0)
                    .annotation(position: .trailing, alignment: .leading, spacing: 6,
                                overflowResolution: TrendLineEndLabel.overflow) {
                        Text(title.title)
                            .font(.caption2)
                            .foregroundStyle(colors[safe: index] ?? Theme.Colors.fg2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: Self.velocityLabelWidth, alignment: .leading)
                    }
                    .accessibilityHidden(true)
            }
        }
    }

    /// The first day a series reached 50% and 90%, at the value it had that day.
    nonisolated static func milestoneCrossings(
        _ series: [(date: Date, adoptionPct: Double)]
    ) -> [(level: Double, date: Date, pct: Double)] {
        [50.0, 90.0].compactMap { level in
            series.first { $0.adoptionPct >= level }.map { (level, $0.date, $0.adoptionPct) }
        }
    }

    /// Label heights for line ends, in the input's order: each at its value, then moved apart
    /// by at least `minGap`, highest first, and kept inside `range`.
    nonisolated static func spreadLabels(
        _ values: [Double], minGap: Double, range: ClosedRange<Double>
    ) -> [Double] {
        let order = values.indices.sorted { values[$0] > values[$1] }
        var placed = values.map { min(max($0, range.lowerBound), range.upperBound) }
        // Down from the top, then back up from the floor, so a crowd at either edge fits.
        for (above, below) in zip(order, order.dropFirst()) {
            placed[below] = min(placed[below], placed[above] - minGap)
        }
        if let last = order.last { placed[last] = max(placed[last], range.lowerBound) }
        for (below, above) in zip(order.reversed(), order.reversed().dropFirst()) {
            placed[above] = max(placed[above], placed[below] + minGap)
        }
        return placed
    }

    private func complianceColor(for pct: Double?) -> Color {
        guard let pct else { return Theme.Colors.fgMuted }
        switch pct {
        case ..<50:  return Theme.Colors.danger
        case ..<80:  return Theme.Colors.warn
        case 90...:  return Theme.Colors.ok
        default:     return Theme.Colors.fgMuted  // gray for 80-89
        }
    }

    private func complianceIcon(for pct: Double?) -> String {
        guard let pct else { return "minus.circle" }
        switch pct {
        case ..<80:  return "exclamationmark.triangle"
        case ..<90:  return "exclamationmark.circle"
        default:     return "checkmark.circle"
        }
    }

    @ViewBuilder
    private var recentFailuresCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Recent Failures"))
                if snapshot.failures.isEmpty {
                    Text("No recent patch failures recorded.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    Table(recentFailures) {
                        TableColumn("Device") { failure in
                            Text(failure.device)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Theme.Colors.fg)
                                .accessibilityLabel("\(failure.device), device name")
                        }
                        .width(min: 150, ideal: 180)

                        TableColumn("Policy") { failure in
                            Text(failure.policy)
                                .font(.footnote)
                                .foregroundStyle(Theme.Colors.fg2)
                        }
                        .width(min: 120, ideal: 160)

                        TableColumn("Last Action") { failure in
                            Text(failure.lastAction)
                                .font(Theme.Fonts.mono(11))
                                .foregroundStyle(actionColor(for: failure.lastAction))
                                .accessibilityLabel("Last action \(failure.lastAction)")
                        }
                        .width(min: 100, ideal: 200)

                        TableColumn("Status Date") { failure in
                            Text(Self.shortStatusDate(failure.statusDate))
                                .help(failure.statusDate)
                                .font(Theme.Fonts.mono(10.5))
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        .width(min: 90, ideal: 130)
                    }
                    .pageTableHeight(rows: recentFailures.count, columns: [180, 160, 200, 130])
                }
            }
        }
    }

    private var recentFailures: [PatchFailureRow] {
        // Show up to 20 most recent failures (newest status date first)
        snapshot.failures
            .sorted { $0.statusDate > $1.statusDate }
            .prefix(20)
            .map { $0 }
    }

    /// A timestamp as its local day in the Mac's region (the tooltip keeps it whole); anything
    /// else as it came.
    static func shortStatusDate(
        _ raw: String, locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        if let date = ISO8601Time.parse(raw) {
            return FileDisplay.day(date, locale: locale, timeZone: timeZone)
        }
        // jamf-cli's patch scan names no zone: the day as written, never shifted.
        guard let stamp = ISO8601Time.strictText(raw), let date = ISO8601Time.parse(stamp + "Z")
        else { return raw }
        return FileDisplay.day(date, locale: locale, timeZone: .gmt)
    }

    private func actionColor(for action: String) -> Color {
        let lowercased = action.lowercased()
        switch true {
        case lowercased.contains("fail"), lowercased.contains("error"):
            return Theme.Colors.danger
        case lowercased.contains("retry"):
            return Theme.Colors.warn
        case lowercased.contains("success"):
            return Theme.Colors.ok
        default:
            return Theme.Colors.fgMuted
        }
    }

    private func exportPatchTitlesTable() {
        let result = DashboardChartExport.run(
            title: "Patch Titles",
            subtitle: "Fleet patch compliance summary",
            source: FigureSource.named(FigureSource.jamfCLI, demo: workspace.demoMode),
            suggestedFilename: DashboardChartExport.filename(for: "patch-titles-table", profile: workspace.profile),
            percentFormat: percentFormat
        ) {
            PatchTitlesTableExport(
                titles: Array(sortedTitles.prefix(Self.pngExportRowCap)),
                omitted: max(0, sortedTitles.count - Self.pngExportRowCap))
        }
        if case .failure(let error) = result {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    /// Export the full patch compliance report as a standalone CSV — the same
    /// column shape as the workbook's "Patch Compliance" sheet. Unlike the PNG
    /// export (capped and sorted for on-screen readability), this writes every
    /// tracked title in collected order.
    private func exportPatchComplianceCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = ExportNaming.filename(
            kind: "patch-compliance", profile: workspace.profile, ext: "csv"
        )
        panel.title = L("Export Patch Compliance CSV")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Localization.english { PatchStatusService.complianceCSV(snapshot.titles) }
                .write(to: url, atomically: true, encoding: .utf8)
            workspace.toast = Toast(
                message: L("Exported \(snapshot.totalTitles) patch titles to \(url.lastPathComponent)"),
                style: .success
            )
        } catch {
            workspace.toast = Toast(
                message: L("Could not export CSV: \(error.localizedDescription)"),
                style: .danger
            )
        }
    }
}

// MARK: - Patch Titles Table Export View

/// The table inside `DashboardExportCanvas`, which draws the title above it and the source below,
/// so it takes the room between them and carries no frame, title or background of its own.
struct PatchTitlesTableExport: View {
    let titles: [PatchStatusRow]
    /// Titles past the export's row cap, named under the table.
    var omitted = 0

    /// "+ 1 more title not shown", "+ 1,234 more titles not shown": the image is English.
    nonisolated static func omittedLine(_ omitted: Int) -> String {
        omitted == 1
            ? "+ 1 more title not shown"
            : "+ \(ExportText.count(omitted)) more titles not shown"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                // Header row
                HStack(spacing: 12) {
                    Text("Title")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 200, alignment: .leading)
                    Text("Latest Version")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 120, alignment: .leading)
                    Text("On Latest")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 80, alignment: .trailing)
                    Text("On Other")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 80, alignment: .trailing)
                    Text("Total")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 80, alignment: .trailing)
                    Text("Compliance %")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(width: 100, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.gray.opacity(0.1))

                // Data rows
                ForEach(Array(titles.enumerated()), id: \.element.id) { index, title in
                    HStack(spacing: 12) {
                        // One line each, so every row is as tall as the cap assumes.
                        Text(title.title)
                            .font(.system(size: 11))
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .frame(width: 200, alignment: .leading)
                        Text(title.latest)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .frame(width: 120, alignment: .leading)
                        Text("\(title.onLatest)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.black)
                            .frame(width: 80, alignment: .trailing)
                        Text("\(title.onOther)")
                            .font(.system(size: 11))
                            .foregroundStyle(.black)
                            .frame(width: 80, alignment: .trailing)
                        Text("\(title.total)")
                            .font(.system(size: 11))
                            .foregroundStyle(.black)
                            .frame(width: 80, alignment: .trailing)
                        Text(title.compliancePct)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.black)
                            .frame(width: 100, alignment: .trailing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    if index < titles.count - 1 {
                        Divider()
                            .background(.gray.opacity(0.3))
                    }
                }
            }
            .background(.white)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.gray.opacity(0.3), lineWidth: 1)
            )
            if omitted > 0 {
                Text(Self.omittedLine(omitted))
                    .font(.system(size: 11))
                    .foregroundStyle(.gray)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .colorScheme(.light)
    }
}

/// Under the empty state, where no tile would say that something on disk could not be read.
struct PatchUnreadableNotes: View {
    let snapshot: PatchStatusService.Snapshot

    var body: some View {
        let notes = PatchView.unreadableNotes(snapshot)
        ForEach(notes, id: \.self) { note in
            // One announcement for them all: several at once cut each other off.
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                announcement: note == notes.first ? PatchView.notesAnnouncement(snapshot) : nil
            ) { Text(note) }
        }
    }
}

#if DEBUG
#Preview("Patch") { pagePreview(PatchView()) }

/// Nothing readable on disk: the summary and the failure scan are both there and cannot be read.
/// The screen loads its own snapshot, so this draws the notes and the empty card alone.
#Preview("Patch: nothing could be read") {
    var snapshot = PatchStatusService.Snapshot.empty
    snapshot.summaryUnreadable = true
    snapshot.failuresUnreadable = true
    return VStack(alignment: .leading, spacing: 16) {
        PatchView.emptyCard(
            snapshot, profile: "demo",
            action: EmptyStateAction(label: "Collect now", icon: "arrow.down.circle") {})
        PatchUnreadableNotes(snapshot: snapshot)
    }
    .padding(20)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Patch: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(PatchView(), workspace: workspace)
}

/// The Devices With Failures tile with no failure scan read, a scan file that cannot be read, a
/// scan that found none, and one that found some. Demo data always has a scan, so the dashes are
/// not reachable from the screen.
#Preview("Patch failures tile: scanned or not") {
    EqualHeightTileGrid(minTileWidth: 220) {
        let cases: [(count: Int?, unreadable: Bool)] = [
            (nil, false), (nil, true), (0, false), (12, false)]
        ForEach(Array(cases.enumerated()), id: \.offset) { _, item in
            let tile = PatchView.failuresTile(item.count, unreadable: item.unreadable)
            StatTile(
                label: L("Devices With Failures"), value: tile.value, sub: tile.sub,
                fillsHeight: true)
        }
    }
    .padding(20)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

/// The PNG export's table on its canvas, as saved: demo titles, then the worst case (titles and
/// versions far wider than their columns, a count past a thousand under the rows).
#Preview("Patch titles export") {
    DashboardExportCanvas(
        title: "Patch Titles", subtitle: "Fleet patch compliance summary", footnote: nil,
        source: FigureSource.demo
    ) {
        PatchTitlesTableExport(
            titles: Array(DemoData.patchStatus.titles.prefix(PatchView.pngExportRowCap)))
    }
    .preferredColorScheme(.dark)
}

#Preview("Patch titles export: longest names") {
    DashboardExportCanvas(
        title: "Patch Titles", subtitle: "Fleet patch compliance summary", footnote: nil,
        source: FigureSource.demo
    ) {
        PatchTitlesTableExport(
            titles: (0..<PatchView.pngExportRowCap).map { index in
                PatchStatusRow(
                    title: "An application title far longer than its column, number \(index)",
                    id: "t\(index)", onLatest: 1_100, onOther: 134, total: 1_234,
                    latest: "2024.12.3.1234567-beta.2.rc1", compliancePct: "89%")
            },
            omitted: 1_234)
    }
    .preferredColorScheme(.dark)
}
#endif
