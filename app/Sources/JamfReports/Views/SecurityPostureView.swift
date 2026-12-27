import SwiftUI
import Charts

/// Detailed security posture screen. Surfaces the v3.5 weighted Security Score
/// and per-control KPIs that previously only existed inside the Excel Fleet
/// Health Dashboard. Reads the latest `pro security report` snapshot via
/// `SecurityPostureService`.
struct SecurityPostureView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @AppStorage(OSVersionName.groupsSmallVersionsKey) private var groupsSmallOSVersions = true
    @Environment(\.colorSchemeContrast) private var contrast

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .title) private var actionTileSize: CGFloat = 22
    @State private var snapshot: SecurityPostureService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match, so the
    /// screen never says there is no data, or shows another profile's, while one loads.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// A snapshot to draw instead of reading one, for a state the demo data does not reach.
    private let pinned: SecurityPostureService.Snapshot?

    init(pinned: SecurityPostureService.Snapshot? = nil) { self.pinned = pinned }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Posture"),
                title: L("Security Posture"),
                subtitle: subtitle,
                // The demo dataset is fixed; an age measured from today would grow
                // for as long as the demo stays open.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: snapshot.scopeNote)

            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("security posture"))
            } else {
                content
            }
        }
        .tint(Theme.Colors.goldBright)
        .task(id: workspace.savedScopeLoadKey(reloads: reloads)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    /// A snapshot that failed to read has no dates, so "security · never collected" would sit
    /// beside the card that says the read failed.
    static func expectedFreshnessKinds(_ snapshot: SecurityPostureService.Snapshot) -> [String] {
        snapshot.loadError == nil ? ["security"] : []
    }

    /// The same for the "never collected" banner above the chips.
    static func showsCollectNowBanner(_ snapshot: SecurityPostureService.Snapshot) -> Bool {
        snapshot.loadError == nil
    }

    @ViewBuilder
    private var content: some View {
        // Shared StaleDataBanner surfaces snapshot freshness above the main content.
        // Suppressed in demo mode (the demo dataset is intentionally static and
        // not user-perceivably "stale"). Renders nothing when source is .fresh.
        if !workspace.demoMode {
            if Self.showsCollectNowBanner(snapshot) {
                CollectNowBanner(source: snapshot.cacheSource, tiers: [.refresh])
            }
            // Per-kind file dates are the honest per-screen signal here;
            // digest-level collectionSources belongs on summary screens only.
            FreshnessChipRow(
                sourceDates: snapshot.sourceDates,
                expectedKinds: Self.expectedFreshnessKinds(snapshot)
            )
        }

        if let failure = snapshot.loadError {
            Card(padding: 24) {
                ErrorStateView(
                    title: L("Couldn't read security data"),
                    message: SecurityPostureService.text(for: failure),
                    remedy: failure.remedyTab,
                    retry: { reloads += 1 }
                )
            }
        } else if snapshot.hasTotal, snapshot.totalDevices == 0 {
            emptyState
            if Self.showsActionItemsWithNoKeptMac(snapshot) { actionItemsCard }
        } else {
            heroScoreCard
            kpiGrid
            aiInsightCard
            actionItemsCard
            exposureCard
            osDistributionCard
            evidenceFootnotes
        }
    }

    /// Where a reader finds this screen's figures as evidence, and why the Macs figure in the
    /// coverage row above can differ from the Total Computers tile.
    private var evidenceFootnotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Evidence: the workbook's \("Security Posture") sheet, the HTML report's \("Security controls") block, or Devices filtered to a control that is off and exported to CSV."))
            Text(L("Total Computers counts the security report; the Macs figure above counts the inventory."))
        }
        .font(.footnote)
        .foregroundStyle(Theme.Text.tertiary(contrast))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitle: String {
        // The report is of Macs; School and mobile-only workspaces show devices beside it.
        let covers = L("Covers: \("macOS")")
        if !snapshot.hasTotal || snapshot.totalDevices == 0 { return covers }
        let count = snapshot.totalDevices
        let weighted = count == 1 ? L("Weighted across \(count) computer.")
            : L("Weighted across \(count) computers.")
        return "\(covers) • \(weighted)"
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if let pinned {
            snapshot = pinned
            loadedSource = source
            return
        }
        if loadedSource != source { loadedSource = nil; snapshot = .empty }
        guard !workspace.demoMode else {
            snapshot = DemoData.securityPostureSnapshot
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: {
                // An unreadable config.yaml counts the whole fleet (the read logs it).
                SecurityPostureService.load(
                    profile: profile, scope: FleetScope.load(profile: profile))
            }
        ) else { return }
        snapshot = loaded
        loadedSource = source
    }

    // MARK: - Computed values

    private var score: SecurityScore { Self.score(snapshot) }

    /// The ring's score, over the workspace's factors, from the same inputs as summary.json's
    /// `securityScore` and the workbook's Executive Summary.
    static func score(_ snapshot: SecurityPostureService.Snapshot) -> SecurityScore {
        SecurityScoreCalculator.score(
            factors: snapshot.scoreFactors, measures: snapshot.scoreMeasures)
    }

    private var actionItems: (p0: Int?, p1: Int?) { Self.actionItems(snapshot) }

    /// P0 = FileVault, SIP or Firewall failures under the workspace's policy; P1 = Gatekeeper
    /// failures. Nil (a dash) where the report has no device total or no count to judge.
    static func actionItems(
        _ snapshot: SecurityPostureService.Snapshot
    ) -> (p0: Int?, p1: Int?) {
        guard snapshot.hasTotal else { return (nil, nil) }
        return (p0TileCount(snapshot.actionCounts), snapshot.actionCounts.p1)
    }

    /// An Action Items caption with the values the tile leaves out because Jamf did not
    /// report them.
    /// The list counts device rows, the tile Jamf's security report, so the hint says which.
    static func controlDrillHint(_ control: SecurityControl, notReported: Int) -> String {
        let base = L("Opens Devices, listing the Macs whose inventory reads \(control.displayName) off")
        return notReported > 0 ? L("\(base); \(notReported) not reported are not listed") : base
    }

    static func actionCaption(_ base: String, notReported: Int) -> String {
        notReported > 0 ? L("\(base) · not reported: \(notReported)") : base
    }

    /// summary.json writes no P0 without a FileVault count; the tile still sums the
    /// controls the report does carry, as it always has.
    static func p0TileCount(_ fleet: SecurityFleetCounts) -> Int {
        fleet.p0 ?? [SecurityControl.sip, .firewall].compactMap { fleet.controls[$0]?.fail }
            .reduce(0, +)
    }

    /// A KPI tile's sub-line. The tile's value stays the fact; this says how the
    /// workspace's policy counts the Macs where the control is off.
    static func kpiTileSub(
        _ control: SecurityControl, on: Int, total: Int, fleet: SecurityFleetCounts
    ) -> String {
        let counts = fleet.controls[control]
        if counts?.level == .ignore { return L("Not counted by this workspace's policy") }
        var base = L("\(on) of \(total)")
        if let missing = counts?.notReported, missing > 0 { base = L("\(base) · not reported: \(missing)") }
        let lowered = fleet.fileVaultOffHardwareEncrypted
        if control == .fileVault, lowered > 0 {
            return L("\(base) · \(lowered) more hardware-encrypted, FileVault off")
        }
        if let warnings = counts?.warning, warnings > 0 {
            return warnings == 1 ? L("\(base) · \(warnings) warning") : L("\(base) · \(warnings) warnings")
        }
        return base
    }

    // MARK: - Sections

    @ViewBuilder
    private var emptyState: some View {
        let line = SecurityPostureService.allMacsLeftOutLine(snapshot.scopeNote)
            ?? SecurityPostureService.mobileOnlyLine(composition: workspace.environmentComposition)
        if let line {
            Card(padding: 24) {
                Text(line)
                    .font(.body)
                    .foregroundStyle(Theme.Colors.fg)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            noSnapshotState
        }
    }

    private var noSnapshotState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "lock.shield",
                title: L("No security snapshot yet"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or run this command."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: ["security"])]
            )
        }
    }

    @ViewBuilder
    private var heroScoreCard: some View {
        Card {
            HStack(alignment: .center, spacing: 28) {
                ScoreRing(score: score)
                    .frame(width: 168, height: 168)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Security Score")
                            .font(.headline)
                            .foregroundStyle(Theme.Colors.fg)
                        if !score.parts.isEmpty {
                            Pill(text: score.grade.rawValue,
                                 tone: pillTone(for: score.grade))
                        }
                    }
                    if score.parts.isEmpty {
                        Text(Self.noScoreCaption)
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else {
                        ScoreBreakdownList(
                            score: score, staleDays: snapshot.staleDays,
                            staleBasis: snapshot.staleBasis, configured: snapshot.configured)
                    }
                    // The demo cannot collect, so it never tells its viewer to.
                    if !score.missing.isEmpty && !workspace.demoMode {
                        Text(Self.missingText(
                            score, fleet: snapshot.fleetCounts, staleDays: snapshot.staleDays,
                            staleBasis: snapshot.staleBasis, configured: snapshot.configured))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
                Spacer()
            }
        }
    }

    static var noScoreCaption: String { L("No factor had data") }

    /// The ring's number: a dash when nothing was scored, never a 0.0 that reads as grade F.
    static func scoreText(_ score: SecurityScore, format: PercentFormat) -> String {
        guard !score.parts.isEmpty, score.value.isFinite else { return "—" }
        return format.numberText(score.value)
    }

    /// The hero card's line for metrics the ring does not score. FileVault, when the report
    /// carries it but the hardware rule left no Mac to score it over, gets its own reason.
    static func missingText(
        _ score: SecurityScore, fleet: SecurityFleetCounts, staleDays: Int? = nil,
        staleBasis: [StaleBasis] = StaleBasis.default,
        configured: ConfiguredNames = ConfiguredNames()
    ) -> String {
        // The hardware reason only when the rule dropped Macs; a FileVault no Mac reported is
        // "no data", as for any other factor.
        let fileVaultNotCounted = score.missing.contains { $0.kind == .fileVault }
            && fleet.fileVaultNotCountedByHardware > 0
        let targets = score.targetLabels(configured: configured)
        let names = score.missing
            .filter { !(fileVaultNotCounted && $0.kind == .fileVault) }
            .map { $0.label(staleDays: staleDays, staleBasis: staleBasis, targetLabels: targets) }
            .joined(separator: ", ")
        var sentences: [String] = []
        // A factor has no data when its snapshot was not collected, or when it judged no Mac
        // (an agent no Mac reports, a SOFA feed not yet cached). The line says what has no
        // data and asks for no collect.
        if !names.isEmpty {
            sentences.append(L("No data for \(names), so not scored."))
        }
        if fileVaultNotCounted {
            sentences.append(L("FileVault is not scored: every Mac with it off is hardware-encrypted and not counted by this workspace's policy."))
        }
        return sentences.joined(separator: " ")
    }

    private func pillTone(for grade: SecurityScore.Grade) -> Pill.Tone {
        switch grade {
        case .aPlus, .a, .b: return .teal
        case .c:             return .gold
        case .d:             return .warn
        case .f:             return .danger
        }
    }

    private var kpiGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            kpiTile(label: L("FileVault"), control: .fileVault, count: snapshot.fileVaultEncrypted)
            kpiTile(label: L("SIP"), control: .sip, count: snapshot.sipEnabled)
            kpiTile(label: L("Firewall"), control: .firewall, count: snapshot.firewallEnabled)
            kpiTile(label: L("Gatekeeper"), control: .gatekeeper, count: snapshot.gatekeeperEnabled)
            StatTile(
                label: L("Total Computers"),
                value: snapshot.hasTotal ? "\(snapshot.totalDevices)" : "—",
                sub: snapshot.hasTotal ? L("Across active and recently inactive")
                    : L("Not reported"),
                fillsHeight: true,
                action: {
                    Self.tileQuery(
                        shown: snapshot.hasTotal
                            ? ShownFigure(count: snapshot.totalDevices, figure: .other) : nil,
                        recounted: snapshot.wholeFleetCounts != nil).open()
                },
                actionHint: L("Opens Devices, every Mac in the latest inventory")
            )
        }
    }

    @ViewBuilder
    private func kpiTile(label: String, control: SecurityControl, count: Int?) -> some View {
        let total = snapshot.totalDevices
        if let count, total > 0 {
            let pct = (Double(count) / Double(total)) * 100
            let counted = snapshot.fleetCounts.controls[control]?.level != .ignore
            StatTile(
                label: label,
                value: percentFormat.text(pct),
                sub: Self.kpiTileSub(
                    control, on: count, total: total, fleet: snapshot.fleetCounts),
                fillsHeight: true,
                // The tile is the share with the control on; the rows are the Macs that read
                // off, the rest of the Macs that report it. A control the policy ignores has
                // no gap to list.
                action: counted ? {
                    Self.tileQuery(
                        .reading(control.fact, .off), recounted: snapshot.wholeFleetCounts != nil
                    ).open()
                } : nil,
                actionHint: counted ? Self.controlDrillHint(
                    control, notReported: snapshot.fleetCounts.controls[control]?.notReported ?? 0)
                    : nil
            )
        } else {
            StatTile(
                label: label,
                value: "—",
                sub: L("Not in snapshot"),
                fillsHeight: true
            )
        }
    }

    /// macOS 27, opt-in: which control to work first. The card hides itself while
    /// `ai.enabled` is off; the input is built only where it can show.
    @ViewBuilder
    private var aiInsightCard: some View {
        if AIInsightCard.isOffered(demoMode: workspace.demoMode),
           let input = Localization.english { FleetInsightInput.posture(.security(snapshot)) } {
            AIInsightCard(
                title: L("AI Posture Insight"),
                idleText: L("Suggest which security control to work first using on-device intelligence."),
                provenanceText: L("AI-generated from the counts on this screen — verify against the tiles above."),
                input: input
            )
        }
    }

    private var actionItemsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Action Items"), trailing: L("By priority"))
                HStack(spacing: 12) {
                    actionTile(level: "P0", count: actionItems.p0,
                               caption: Self.actionCaption(
                                   L("FileVault / SIP / Firewall gaps"),
                                   notReported: snapshot.actionCounts.p0NotReported),
                               tone: .danger)
                    actionTile(level: "P1", count: actionItems.p1,
                               caption: Self.actionCaption(
                                   L("Gatekeeper gaps"),
                                   notReported: snapshot.actionCounts.p1NotReported),
                               tone: .warn)
                }
                openDevicesRow
            }
        }
    }

    // MARK: - Actively exploited vulnerabilities

    /// Macs behind a fix for a vulnerability Apple says may have been actively exploited.
    @ViewBuilder
    private var exposureCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Actively Exploited Vulnerabilities"), trailing: "SOFA")
                if let exposure = snapshot.exposure {
                    Text(Self.exposureHeadline(exposure, total: Self.versionRowsTotal(snapshot)))
                        .font(.callout)
                        .foregroundStyle(Self.exposureReadsClean(exposure) ? Theme.Colors.ok : Theme.Colors.fg)
                        .fixedSize(horizontal: false, vertical: true)
                    if !exposure.exposed.isEmpty { exposureRows(exposure) }
                    Text(Self.exposureFootnote(exposure))
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(Self.exposureMissingText(unreadable: snapshot.exposureUnreadable))
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    /// The versions behind a fix, at most `exposureRowLimit`, with the vulnerabilities and the
    /// newest release of their major to update to.
    private func exposureRows(_ exposure: ExploitedExposure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(exposure.exposed.prefix(Self.exposureRowLimit), id: \.version) { row in
                Button { Self.exposureQuery(row).open() } label: { exposureRow(row) }
                    .buttonStyle(.plain)
                    .help(L("Open \(Tab.devices.label)"))
                    .accessibilityHint(L("Opens \(Tab.devices.label)"))
            }
            if exposure.exposed.count > Self.exposureRowLimit {
                let more = exposure.exposed.count - Self.exposureRowLimit
                Text(more == 1 ? L("and \(more) more version") : L("and \(more) more versions"))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private func exposureRow(_ row: ExploitedExposure.Version) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("macOS \(row.version)")
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 96, alignment: .leading)
            Text(row.macs == 1 ? L("\(row.macs) Mac") : L("\(row.macs) Macs"))
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .frame(minWidth: 64, alignment: .trailing)
            Text(Self.cveList(row.cves, isFloor: row.countIsFloor))
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Colors.danger)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let fixed = row.fixedIn {
                Text(Self.updateAdvice(fixed))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            // Every row opens Devices; the arrow says so, as on the other linked rows.
            Image(systemName: "chevron.right")
                    .font(.caption2).foregroundStyle(Theme.Text.tertiary(contrast))
                    .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    nonisolated static let exposureRowLimit = 6

    /// Always the newest release of the Mac's own major, never the release that fixed the
    /// vulnerability: an in-between release can carry exploited vulnerabilities of its own.
    nonisolated static func updateAdvice(_ newest: String) -> String {
        L("Update to macOS \(newest) or later")
    }

    /// "CVE-2026-1, CVE-2026-2, CVE-2026-3 and 2 more": the IDs are long, the count is what
    /// a reader compares.
    nonisolated static func cveList(
        _ cves: [String], shown: Int = 3, isFloor: Bool = false
    ) -> String {
        let head = cves.prefix(shown).joined(separator: ", ")
        let more = cves.count - shown
        guard more > 0 else { return isFloor ? L("at least \(head)") : head }
        return isFloor ? L("\(head) and at least \(more) more") : L("\(head) and \(more) more")
    }

    /// Whether the empty state also draws Action Items (see the service's rule, which the note's
    /// names follow).
    static func showsActionItemsWithNoKeptMac(_ snapshot: SecurityPostureService.Snapshot) -> Bool {
        SecurityPostureService.keepsActionItemsWithNoKeptMac(snapshot)
    }

    /// The Macs the `os_version` rows cover: their own sum, which the chart's shares divide by.
    /// It is an aggregate over every Mac whatever the scope says, and a managed-only report holds
    /// fewer Macs than the run's whole fleet, so neither the kept total nor `wholeFleetMacs` is
    /// the population. The exposure headline and the chart's export footnote count against it.
    static func versionRowsTotal(_ snapshot: SecurityPostureService.Snapshot) -> Int {
        snapshot.osVersions.reduce(0) { $0 + $1.count }
    }

    nonisolated static func exposureMissingText(unreadable: Bool) -> String {
        unreadable
            ? L("The cached SOFA feed could not be read, so exposure is not known.")
            : L("No SOFA feed is cached for this workspace yet. The next collect fetches it.")
    }

    /// Green only where every Mac was judged and none is behind.
    nonisolated static func exposureReadsClean(_ e: ExploitedExposure) -> Bool {
        e.exposedMacs == 0 && e.judgedMacs > 0 && e.unlistedMacs == 0
    }

    nonisolated static func exposureHeadline(_ e: ExploitedExposure, total: Int) -> String {
        guard e.exposedMacs > 0 else { return noneExposedHeadline(e) }
        let vulns = vulnerabilityCount(e)
        guard e.unlistedMacs > 0 else {
            return e.exposedMacs == 1
                ? L("\(e.exposedMacs) of \(total) Macs is on a macOS release with \(vulns) fixed in a later update.")
                : L("\(e.exposedMacs) of \(total) Macs are on a macOS release with \(vulns) fixed in a later update.")
        }
        // Macs not judged are outside the figure, so it names what it counts.
        let exposed: String
        if e.judgedMacs == 1 {
            exposed = L("The \(e.judgedMacs) Mac judged is on a macOS release with \(vulns) fixed in a later update.")
        } else if e.exposedMacs == 1 {
            exposed = L("\(e.exposedMacs) of the \(e.judgedMacs) Macs judged is on a macOS release with \(vulns) fixed in a later update.")
        } else {
            exposed = L("\(e.exposedMacs) of the \(e.judgedMacs) Macs judged are on a macOS release with \(vulns) fixed in a later update.")
        }
        return exposed + " " + notJudgedSentence(e)
    }

    private nonisolated static func vulnerabilityCount(_ exposure: ExploitedExposure) -> String {
        let count = exposure.distinctCVEs
        guard exposure.cveCountIsFloor else {
            return count == 1 ? L("\(count) actively exploited vulnerability")
                : L("\(count) actively exploited vulnerabilities")
        }
        return count == 1 ? L("at least \(count) actively exploited vulnerability")
            : L("at least \(count) actively exploited vulnerabilities")
    }

    private nonisolated static func notJudgedSentence(_ e: ExploitedExposure) -> String {
        e.unlistedMacs == 1
            ? L("\(e.unlistedMacs) Mac could not be judged.")
            : L("\(e.unlistedMacs) Macs could not be judged.")
    }

    private nonisolated static func noneExposedHeadline(_ e: ExploitedExposure) -> String {
        guard e.judgedMacs > 0 else {
            return e.feedListsNothing
                ? L("The cached SOFA feed gives no macOS release to judge by, so exposure is not known.")
                : L("No Mac could be judged against the SOFA feed, so exposure is not known.")
        }
        guard e.unlistedMacs > 0 else {
            return L("No Mac is behind a fix for an actively exploited vulnerability.")
        }
        let judged = e.judgedMacs == 1
            ? L("The \(e.judgedMacs) Mac judged is not behind a fix for an actively exploited vulnerability.")
            : L("None of the \(e.judgedMacs) Macs judged is behind a fix for an actively exploited vulnerability.")
        return judged + " " + notJudgedSentence(e)
    }

    nonisolated static func exposureFootnote(_ e: ExploitedExposure) -> String {
        let base = L("From the SOFA feed's list of vulnerabilities Apple says may have been actively exploited, matched to each Mac's macOS version. A Mac is counted when a later release of its own macOS version fixed one.")
        guard e.unlistedMacs > 0 else { return base }
        let unlisted = e.unlistedMacs == 1
            ? L("Not judged: \(e.unlistedMacs) Mac with no reported macOS version, or one whose fixes the SOFA feed does not list.")
            : L("Not judged: \(e.unlistedMacs) Macs with no reported macOS version, or one whose fixes the SOFA feed does not list.")
        return base + " " + unlisted
    }

    /// Takes the reader from the P0 and P1 counts to the Macs with a security gap.
    private var openDevicesRow: some View {
        HStack {
            Text("Open Devices to see which Macs have a security gap.")
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(contrast))
            Spacer()
            PNPButton(title: L("Open Devices"), icon: Tab.devices.sfSymbol, size: .sm) {
                Self.securityGapQuery.open()
            }
        }
    }

    /// A tile's Macs. The tiles count every Mac unless the scope recounted their shares over the
    /// kept ones (`wholeFleetCounts` set), so the list holds unmanaged Macs in the first case.
    nonisolated static func tileQuery(
        _ predicate: DevicePredicate? = nil, shown: ShownFigure? = nil, recounted: Bool
    ) -> DeviceQuery {
        DeviceQuery(platforms: [.macOS], predicates: predicate.map { [$0] } ?? [], shown: shown,
                    listsWholeFleet: !recounted)
    }

    /// Macs with any control or the bootstrap token reading off, as `securityGapCount` counts.
    /// It follows the P0 and P1 counts, which count every device whatever the switch says, so
    /// the list opens with unmanaged ones included.
    nonisolated static let securityGapQuery = DeviceQuery(
        platforms: [.macOS],
        predicates: [.anyOf((SecurityControl.allCases.map(\.fact) + [.bootstrapToken])
            .map { .reading($0, .off) })],
        listsWholeFleet: true)

    /// The Macs on one exposed version, carrying their count. The row's version is merged
    /// ("26.7.0" folded into "26.7"), so the list matches the release, not the raw spelling.
    nonisolated static func exposureQuery(_ row: ExploitedExposure.Version) -> DeviceQuery {
        DeviceQuery(platforms: [.macOS], predicates: [.field(.osRelease, row.version)],
                    shown: ShownFigure(count: row.macs, figure: .other), listsWholeFleet: true)
    }

    /// A tile with no count says so: an unreported figure is not a number to read out.
    nonisolated static func actionTileLabel(level: String, count: Int?, caption: String) -> String {
        guard let count else { return L("\(level) priority, count not reported, \(caption)") }
        return count == 1
            ? L("\(level) priority, 1 device, \(caption)")
            : L("\(level) priority, \(count) devices, \(caption)")
    }

    private func actionTile(level: String, count: Int?, caption: String,
                            tone: Pill.Tone) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Pill(text: level, tone: tone)
                Text(count.map { "\($0)" } ?? "—")
                    .font(Theme.Fonts.serif(actionTileSize, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .monospacedDigit()
                    .countHelp(.securityActionItems)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.actionTileLabel(level: level, count: count, caption: caption))
    }

    private var osDistributionCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader(title: L("macOS Version Distribution"))
                    if !snapshot.osVersions.isEmpty {
                        PNPButton(
                            title: L("Export PNG"),
                            icon: "square.and.arrow.down",
                            style: .neutral,
                            size: .sm,
                            action: exportOSChart
                        )
                        .accessibilityLabel("Export macOS version distribution chart as PNG")
                        .help("Save the macOS version distribution donut as a PNG image")
                    }
                }
                if snapshot.osVersions.isEmpty {
                    Text("No OS version data in this snapshot.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    osChart
                }
            }
        }
    }

    nonisolated static func osFootnote(hasTotal: Bool, total: Int, demo: Bool) -> String {
        let source = FigureSource.named("pro report security", demo: demo)
        guard hasTotal else { return "Source: \(source)" }
        let devices = ExportText.counted(total, "device", "devices")
        return "Source: \(source) · \(devices)"
    }

    private func exportOSChart() {
        // The export prints English, so its "Other (N versions)" row is built in English too.
        let (rows, otherLabel) = Localization.english { (osChartRows, osOtherLabel) }
        let total = Self.versionRowsTotal(snapshot)
        let result = DashboardChartExport.run(
            title: "macOS Version Distribution",
            subtitle: "Security Posture",
            footnote: Self.osFootnote(
                hasTotal: snapshot.hasTotal, total: total, demo: workspace.demoMode),
            suggestedFilename: DashboardChartExport.filename(for: "macos-version-distribution", profile: workspace.profile),
            percentFormat: percentFormat
        ) {
            SecurityPostureOSDonutExport(rows: rows, otherLabel: otherLabel, totalDevices: total)
        }
        if case .failure(let error) = result {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    /// The donut's versions, most Macs first; with Settings' grouping on (the default) the
    /// small ones roll into one "Other" slice (`OSVersionName.grouped`).
    private var osVersionGroups: (shown: [SecurityPostureService.Snapshot.OSVersion],
                                  rest: [SecurityPostureService.Snapshot.OSVersion]) {
        let sorted = snapshot.osVersions.sorted { $0.count > $1.count }
        guard groupsSmallOSVersions else { return (sorted, []) }
        return OSVersionName.grouped(sorted, version: \.osVersion, count: \.count)
    }

    private var osOtherLabel: String? {
        let rest = osVersionGroups.rest
        return rest.isEmpty ? nil : L("Other (\(rest.count) versions)")
    }

    private var osChartRows: [SecurityPostureService.Snapshot.OSVersion] {
        let (shown, rest) = osVersionGroups
        guard let label = osOtherLabel else { return shown }
        return shown + [.init(osVersion: label, count: rest.reduce(0) { $0 + $1.count },
                              pct: rest.reduce(0.0) { $0 + $1.pct })]
    }

    /// Version colours with the grouped slice grey, whatever the language calls it.
    static func versionColors(_ keys: [String], other: String?,
                              scheme: ChartPalette.Scheme = .dark) -> [Color] {
        var colours = Theme.ChartColors.colors(forVersions: keys.filter { $0 != other },
                                               scheme: scheme).makeIterator()
        return keys.map { key in
            key == other ? Color(hex: ChartPalette.neutralHex)
                : colours.next() ?? Color(hex: ChartPalette.neutralHex)
        }
    }

    private var osChart: some View {
        let orderedKeys = osChartRows.sorted { $0.count > $1.count }.map(\.osVersion)
        return Chart(osChartRows, id: \.osVersion) { row in
            SectorMark(
                angle: .value("Count", row.count),
                innerRadius: .ratio(0.62),
                angularInset: 1.2
            )
            .foregroundStyle(by: .value("Version", row.osVersion))
            .accessibilityLabel(row.osVersion)
            .accessibilityValue("\(row.count) devices, \(percentFormat.text(row.pct))")
        }
        .chartForegroundStyleScale(
            domain: orderedKeys, range: Self.versionColors(orderedKeys, other: osOtherLabel))
        // ViewThatFits picks the trailing legend when there's room, otherwise
        // falls back to a bottom legend so narrow cards don't truncate.
        .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
        .frame(minHeight: 220, idealHeight: 260)
        .accessibilityLabel("macOS version distribution across the fleet")
        .accessibilityChartDescriptor(
            SectorChartDescriptor(
                title: L("macOS Version Distribution"),
                unit: "",
                valueText: deviceCountText,
                slices: osChartRows.map { row in
                    SectorChartDescriptor.Slice(
                        label: row.osVersion,
                        value: Double(row.count)
                    )
                }
            )
        )
    }
}

// MARK: - Score ring

/// Lightweight circular gauge for the hero Security Score. Two stroked
/// `Circle` shapes: track + filled arc. The center renders the score and
/// letter grade in the same `Theme.Fonts.serif` used by `StatTile`.
private struct ScoreRing: View {
    @Environment(\.percentFormat) private var percentFormat
    let score: SecurityScore
    @Environment(\.colorSchemeContrast) private var contrast

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .largeTitle) private var scoreDisplaySize: CGFloat = 32

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.Colors.hairlineStrong, lineWidth: 14)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(
                    Color(hex: score.grade.colorHex),
                    style: StrokeStyle(lineWidth: 14, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .motionSafeAnimation(.easeOut(duration: 0.5), value: score.value)
            VStack(spacing: 2) {
                Text(displayValue)
                    .font(Theme.Fonts.serif(scoreDisplaySize, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .monospacedDigit()
                Text("of 100")
                    .font(Theme.Fonts.mono(10))
                    .tracking(1.0)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.parts.isEmpty
            ? L("Security score: \(SecurityPostureView.noScoreCaption)")
            : L("Security score \(displayValue) of 100, grade \(score.grade.rawValue)"))
    }

    private var clamped: Double {
        guard !score.parts.isEmpty, score.value.isFinite else { return 0 }
        return min(max(score.value / 100, 0), 1)
    }

    private var displayValue: String { SecurityPostureView.scoreText(score, format: percentFormat) }
}

// MARK: - Export-only chart

/// Light-mode export rendering of the macOS version distribution donut.
/// Stands alone so `ImageRenderer` can capture it without the dashboard's
/// dark `Theme` context bleeding through.
private struct SecurityPostureOSDonutExport: View {
    @Environment(\.percentFormat) private var percentFormat
    let rows: [SecurityPostureService.Snapshot.OSVersion]
    let otherLabel: String?
    let totalDevices: Int

    var body: some View {
        let colors = SecurityPostureView.versionColors(rows.map(\.osVersion), other: otherLabel,
                                                       scheme: .light)
        HStack(alignment: .center, spacing: 24) {
            Chart(Array(rows.enumerated()), id: \.offset) { offset, row in
                SectorMark(
                    angle: .value("Count", row.count),
                    innerRadius: .ratio(0.62),
                    angularInset: 1.5
                )
                .foregroundStyle(colors[offset])
            }
            .chartLegend(.hidden)
            .frame(width: 260, height: 260)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { offset, row in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(colors[offset])
                            .frame(width: 10, height: 10)
                        Text(row.osVersion)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0x111827))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(row.count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x111827))
                            .monospacedDigit()
                        Text(percentFormat.text(row.pct))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x475569))
                            .frame(width: 40, alignment: .trailing)
                            .monospacedDigit()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Under the score ring: each scored factor, its share of Macs and the points it adds.
struct ScoreBreakdownList: View {
    @Environment(\.percentFormat) private var percentFormat
    let score: SecurityScore
    let staleDays: Int?
    var staleBasis: [StaleBasis] = StaleBasis.default
    let configured: ConfiguredNames

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let targets = score.targetLabels(configured: configured)
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            ForEach(score.parts, id: \.factor.key) { part in
                let label = part.factor.label(
                    staleDays: staleDays, staleBasis: staleBasis, targetLabels: targets)
                GridRow {
                    Text(label)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(Self.percent(part.share, format: percentFormat))
                        .gridColumnAlignment(.trailing)
                    Text(Self.points(score.points(of: part)))
                        .gridColumnAlignment(.trailing)
                }
                if let note = part.unreportedNote(label: label, format: percentFormat) {
                    GridRow {
                        Text(note)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 12)
                            .padding(.bottom, 4)
                            .gridCellColumns(3)
                    }
                }
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(Theme.Text.tertiary(contrast))
        .accessibilityElement(children: .combine)
    }

    static func percent(_ share: Double, format: PercentFormat) -> String { format.text(share) }

    static func points(_ value: Double) -> String { String(format: "%.1f pts", value) }
}

#if DEBUG
/// The scope note under the header with every whole-fleet figure the page shows, at the
/// minimum page width.
#Preview("Scope note, whole-fleet figures") {
    ScopeFootnote(note: FleetScopeNote(
        macsLeftOut: 4, macsUnknown: 2,
        wholeFleetFigures: [
            L("Action Items"), L("Agent coverage"), L("macOS Version Distribution"),
            L("Patch compliance"), L("Compliance benchmark"),
            L("Actively Exploited Vulnerabilities"),
        ]))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The empty state with every Mac left out: the line that says so and the Action Items card
/// under it, P0 and P1 being counts over every Mac. The demo snapshot never reaches it. The
/// note names the one card the real load names in this state, so the whole-fleet sentence shows.
#Preview("Security Posture: every Mac left out") {
    let demo = DemoData.securityPostureSnapshot
    let snapshot = SecurityPostureService.Snapshot(
        totalDevices: 0, fileVaultEncrypted: nil, sipEnabled: nil, firewallEnabled: nil,
        gatekeeperEnabled: nil, osVersions: [], sourceFile: nil, snapshotDate: demo.snapshotDate,
        wholeFleetCounts: demo.fleetCounts,
        scopeNote: FleetScopeNote(
            macsLeftOut: demo.totalDevices,
            wholeFleetFigures: [L("Action Items")]))
    return SecurityPostureView(pinned: snapshot)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// A security folder the app cannot read: the error card, which says so and does not say that
/// nothing is collected.
#Preview("Security Posture: security folder not readable") {
    SecurityPostureView(pinned: .failed(.folderNotUsed))
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 600)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// A config.yaml that could not be read: the card names it, not the data folder.
#Preview("Security Posture: config.yaml not readable") {
    SecurityPostureView(pinned: .failed(.configUnreadable))
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 600)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// SIP read on 1 of 101 Macs: its row carries the note that the share is of the one that
/// reported; FileVault, read on 98, does not. macOS current judged on 20: a rule's verdict, so
/// the note says "could not be judged" for the other 81.
#Preview("Score breakdown: most Macs did not report one control") {
    let parts: [SecurityScore.Part] = [
        .init(factor: SecurityScoreFactor(.sip, weight: 10),
              measure: SecurityScoreMeasure(passing: 1, evaluated: 1, notReported: 100, macs: 101),
              share: 100),
        .init(factor: SecurityScoreFactor(.osCurrent, weight: 10),
              measure: SecurityScoreMeasure(passing: 20, evaluated: 20, notReported: 81, macs: 101),
              share: 100),
        .init(factor: SecurityScoreFactor(.fileVault, weight: 15),
              measure: SecurityScoreMeasure(passing: 95, evaluated: 98, notReported: 3, macs: 101),
              share: 96.9),
    ]
    return ScoreBreakdownList(
        score: SecurityScore(value: 98.7, grade: .aPlus, parts: parts, missing: []),
        staleDays: nil, configured: ConfiguredNames())
        .padding()
        .frame(width: 360)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The whole screen with SIP read on 1 of the fleet's Macs (the tile, the action counts and the
/// score's note agree): the note sits under the SIP row of the breakdown in the hero card.
#Preview("Security Posture: SIP reported by one Mac") {
    let demo = DemoData.securityPostureSnapshot
    let total = demo.totalDevices
    var controls = demo.fleetCounts.controls
    controls[.sip] = SecurityFleetCounts.Control(
        level: .fail, on: 1, fail: 0, warning: 0, notReported: total - 1)
    var measures = demo.scoreMeasures
    measures[SecurityScoreFactor(.sip, weight: 10).key] = SecurityScoreMeasure(
        passing: 1, evaluated: 1, notReported: total - 1, macs: total)
    let snapshot = SecurityPostureService.Snapshot(
        totalDevices: total, fileVaultEncrypted: demo.fileVaultEncrypted, sipEnabled: 1,
        firewallEnabled: demo.firewallEnabled, gatekeeperEnabled: demo.gatekeeperEnabled,
        osVersions: demo.osVersions, sourceFile: nil, snapshotDate: demo.snapshotDate,
        fleetCounts: SecurityFleetCounts(
            totalDevices: total, controls: controls,
            fileVaultOffHardwareEncrypted: demo.fleetCounts.fileVaultOffHardwareEncrypted),
        scoreFactors: demo.scoreFactors, scoreMeasures: measures, staleDays: demo.staleDays,
        exposure: demo.exposure)
    return SecurityPostureView(pinned: snapshot)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The exposure card where the feed could not judge: empty, unreadable and judged in part.
/// The card is low on the page, so the frame is tall.
@MainActor private func exposurePreview(_ exposure: ExploitedExposure?, unreadable: Bool = false) -> some View {
    var snapshot = DemoData.securityPostureSnapshot
    snapshot.exposure = exposure
    snapshot.exposureUnreadable = unreadable
    return SecurityPostureView(pinned: snapshot)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 3_200)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Security Posture: SOFA feed lists nothing") {
    exposurePreview(ExploitedExposure(
        exposed: [], judgedMacs: 0, unlistedMacs: 101, feedListsNothing: true))
}

#Preview("Security Posture: SOFA feed not readable") {
    exposurePreview(nil, unreadable: true)
}

#Preview("Security Posture: some Macs not judged") {
    exposurePreview(ExploitedExposure(exposed: [], judgedMacs: 97, unlistedMacs: 4))
}

#Preview("Security Posture: a list read only in part") {
    exposurePreview(ExploitedExposure(
        exposed: [
            .init(
                version: "26.7", macs: 31, cves: ["CVE-2026-0001"],
                fixedIn: "26.7.3", countIsFloor: true),
            .init(
                version: "15.7.3", macs: 12, cves: (2...5).map { "CVE-2026-000\($0)" },
                fixedIn: "15.7.5", countIsFloor: true)
        ],
        judgedMacs: 101, unlistedMacs: 0))
}

/// The demo feed does not list macOS 12, so the demo's own figures hold both.
#Preview("Security Posture: some Macs behind, some not judged") {
    exposurePreview(DemoData.securityPostureSnapshot.exposure)
}

/// Nothing collected yet: the empty state, which is not the refused-folder state.
#Preview("Security Posture: nothing collected yet") {
    SecurityPostureView(pinned: .empty)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 600)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
