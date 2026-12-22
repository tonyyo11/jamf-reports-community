import SwiftUI
import Charts

/// Extension Attributes dashboard. Surfaces EA coverage and value distributions
/// from `pro report ea-results --all` and `computer-extension-attributes list`
/// snapshots. Shows which EAs are actually populating data across the fleet
/// and what values are appearing.
struct ExtensionAttributesView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: ExtensionAttributeService.Snapshot = .empty
    /// The `dataSource` `snapshot` was read for; the content waits for it to match.
    @State private var loadedSource: String?
    /// The caption: these figures count every device whatever the unmanaged switch says.
    @State private var wholeFleetNote: FleetScopeNote?
    @State private var reloads = 0
    @State private var selectedEA: String?
    @State private var sortOrder: SortOrder = .devices
    @State private var coverageDrift: [EAParseHealthService.CoverageDrift] = []
    @State private var showingAdopt = false
    /// What demo mode shows instead of the built-in demo data; a preview passes one to draw a
    /// state demo data lacks.
    private let demoOverride: ExtensionAttributeService.Snapshot?

    init(demoSnapshot: ExtensionAttributeService.Snapshot? = nil) {
        demoOverride = demoSnapshot
    }

    /// Only EAs whose fleet coverage dropped sharply since the previous collect.
    private static let driftAlertThresholdPP: Double = -15

    /// Cap the drift callout's row list; the rest collapse into "+N more".
    private static let driftDisplayCap = 5

    private static func otherValuesNote(values: Int, buckets: Int) -> String {
        let valuePhrase = values == 1 ? L("+\(values) value") : L("+\(values) values")
        let bucketPhrase = buckets == 1 ? L("\(buckets) other bucket") : L("\(buckets) other buckets")
        return L("\(valuePhrase) in \(bucketPhrase)")
    }

    private enum SortOrder: String, CaseIterable {
        case devices = "Devices"
        case name = "Name"
    }

    /// Threshold above which the view surfaces a "Top values shown per EA;
    /// generated reports include all values." footnote. ~25k rows is the
    /// point at which the topValueLimit cap starts hiding meaningful tails.
    private static let largeFleetRowThreshold = 25_000

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Inventory"),
                title: L("Extension Attributes"),
                subtitle: subtitle,
                // The demo dataset is fixed; an age measured from today would grow
                // for as long as the demo stays open.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            ) {
                PNPButton(
                    title: L("Adopt EAs…"), icon: "plus.circle", style: .ghost, size: .sm
                ) { showingAdopt = true }
                // Demo mode never writes a workspace.
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? DemoData.liveOnlyHelp
                      : L("Pick collected Extension Attributes to track in config.yaml."))
            }
            ScopeFootnote(note: wholeFleetNote)
            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("extension attributes"))
            } else if let failure = snapshot.loadError,
                      snapshot.definedEAs == 0 && snapshot.reportingEAs == 0 {
                ReadFailureCard(
                    title: L("Couldn't read extension attribute data"),
                    text: ExtensionAttributeService.text(for: failure),
                    remedy: failure.remedyTab) { reloads += 1 }
            } else {
                if !workspace.demoMode {
                    CollectNowBanner(source: snapshot.cacheSource, tiers: [.inventory])
                    // Per-kind file dates are the honest per-screen signal here;
                    // digest-level collectionSources belongs on summary screens only.
                    FreshnessChipRow(
                        sourceDates: snapshot.sourceDates,
                        expectedKinds: Self.expectedFreshnessKinds(snapshot)
                    )
                }
                if let failure = snapshot.loadError {
                    PartialReadBanner(
                        text: ExtensionAttributeService.text(for: failure),
                        retry: { reloads += 1 })
                }
                if snapshot.definedEAs == 0 && snapshot.reportingEAs == 0 {
                    emptyState
                } else {
                    kpiGrid
                    driftCard
                    // A half that could not be read is left out: "No EA definitions loaded."
                    // would be false.
                    let unread = snapshot.unreadableKinds
                    if !(snapshot.coverage.isEmpty && unread.contains("ea-results")) {
                        coverageCard
                    }
                    if let selectedEA, !selectedEA.isEmpty {
                        valueDistributionCard(for: selectedEA)
                    }
                    if !(snapshot.definitions.isEmpty
                        && unread.contains("computer-extension-attributes")) {
                        definitionsCard
                    }
                }
            }
        }
        .tint(Theme.Colors.goldBright)
        .sheet(isPresented: $showingAdopt) {
            CSVEAWalkthroughSheet(profile: workspace.profile)
        }
        .task(id: "\(dataSource)|\(reloads)") { await load() }
        .wholeFleetCaption(note: $wholeFleetNote)
        .onChange(of: dataSource) { _, _ in
            // The picked attribute belongs to the old source; the load picks the new default.
            selectedEA = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .refreshActiveTab)) { _ in
            reloads += 1
        }
    }

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    private var subtitle: String? {
        Self.subtitle(for: snapshot)
    }

    /// A kind that is there and did not read has no date, so a "never" chip would sit beside the
    /// banner that says it could not be read.
    static func expectedFreshnessKinds(_ snapshot: ExtensionAttributeService.Snapshot) -> [String] {
        ["ea-results", "computer-extension-attributes"]
            .filter { !snapshot.unreadableKinds.contains($0) }
    }

    /// What the header counts, by the same two figures as the tiles.
    static func subtitle(for snapshot: ExtensionAttributeService.Snapshot) -> String? {
        let defined = snapshot.definedEAs
        let reporting = snapshot.reportingEAs
        guard defined > 0 || reporting > 0 else { return nil }
        // "No results yet" would be false for a results file that could not be read.
        guard snapshot.loadError == nil else { return nil }
        let devices = (snapshot.totalDevices == 1 ? L("\(snapshot.totalDevices) device") : L("\(snapshot.totalDevices) devices"))
        let noun = { (count: Int) in (count == 1 ? L("Extension Attribute") : L("Extension Attributes")) }
        if defined == 0 { return L("\(reporting) \(noun(reporting)) across \(devices).") }
        if reporting == 0 { return L("\(defined) \(noun(defined)) defined; no results yet.") }
        return L("\(defined) \(noun(defined)) defined, \(reporting) with results across \(devices).")
    }

    // MARK: - Data loading

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if loadedSource != source { loadedSource = nil; snapshot = .empty; coverageDrift = [] }
        guard !workspace.demoMode else {
            snapshot = demoOverride ?? Self.demoSnapshot
            coverageDrift = []
            selectDefaultEA()
            loadedSource = source
            return
        }
        let profile = workspace.profile
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { ExtensionAttributeService.load(profile: profile) }
        ) else { return }
        snapshot = loaded
        selectDefaultEA()
        loadedSource = source
        // Coverage drift scans every dated `ea-results` snapshot, so the tables paint first.
        guard let drift = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: { () -> [EAParseHealthService.CoverageDrift] in
                guard let dir = try? WorkspacePaths.dataDir(for: profile) else { return [] }
                return EAParseHealthService.coverageDrift(dataDir: dir)
            }
        ) else { return }
        coverageDrift = drift
    }

    /// The most-covered EA, until the user picks one.
    private func selectDefaultEA() {
        guard selectedEA == nil else { return }
        selectedEA = snapshot.coverage
            .max(by: { $0.populatedDevices < $1.populatedDevices })?.eaName
    }

    /// The demo's attributes over the 524-Mac fleet: FileVault splits as
    /// `DemoData.securityControls`, the EDR agent reports on the Macs
    /// `DemoData.securityAgents` counts it on, and the rest scale the original
    /// 655-device demo to the fleet.
    static var demoSnapshot: ExtensionAttributeService.Snapshot {
        let fleet = DemoData.totalDevices
        let controls = DemoData.securityControls
        let edr = DemoData.securityAgents.first?.installed ?? 0
        let definitions = demoDefinitions
        let coverage: [(name: String, id: String, devices: Int)] = [
            ("Legacy Test EA", "6", 0), ("VPN Connection", "8", 367), ("Last Patched", "3", 367),
            ("Office Version", "7", 472), ("Disk Usage", "4", 498), ("mSCP Version", "2", 498),
            ("CrowdStrike Status", "5", edr), ("FileVault Status", "1", fleet),
        ]
        return ExtensionAttributeService.Snapshot(
            definitions: definitions,
            coverage: coverage.map { entry in
                ExtensionAttributeService.Snapshot.Coverage(
                    eaName: entry.name, definitionId: entry.id,
                    populatedDevices: entry.devices, totalDevices: fleet)
            },
            totalDevices: fleet,
            // One row per Mac for each attribute, as `pro report ea-results --all` writes.
            totalRowCount: fleet * definitions.count,
            valueDistributions: [
                .init(
                    eaName: L("FileVault Status"),
                    top: [
                        .init(value: "encrypted", count: controls.fileVault),
                        .init(value: L("not encrypted"), count: controls.total - controls.fileVault),
                    ],
                    otherCount: 0,
                    distinctValueCount: 2
                ),
                .init(
                    eaName: L("mSCP Version"),
                    top: [
                        .init(value: "v1.0.3", count: 304),
                        .init(value: "v1.0.2", count: 144),
                        .init(value: "v1.0.1", count: 50),
                    ],
                    otherCount: 0,
                    distinctValueCount: 3
                ),
            ],
            sourceFile: nil,
            snapshotDate: DemoData.referenceDate
        )
    }

    private static var demoDefinitions: [ExtensionAttribute] {
        [
            ExtensionAttribute(
                id: "1", name: L("FileVault Status"), dataType: L("STRING"),
                description: L("Reports FileVault encryption status"),
                inputType: L("SCRIPT"), enabled: true
            ),
            ExtensionAttribute(
                id: "2", name: L("mSCP Version"), dataType: L("STRING"),
                description: L("Installed mSCP compliance baseline version"),
                inputType: L("SCRIPT"), enabled: true
            ),
            ExtensionAttribute(
                id: "3", name: L("Last Patched"), dataType: "DATE",
                description: L("Date of last software update"),
                inputType: L("SCRIPT"), enabled: true
            ),
            ExtensionAttribute(
                id: "4", name: L("Disk Usage"), dataType: "INTEGER",
                description: L("Disk usage percentage"),
                inputType: L("SCRIPT"), enabled: true
            ),
            ExtensionAttribute(
                id: "5", name: L("CrowdStrike Status"), dataType: L("STRING"),
                description: L("CrowdStrike Falcon sensor status"),
                inputType: L("SCRIPT"), enabled: true
            ),
            ExtensionAttribute(
                id: "6", name: L("Legacy Test EA"), dataType: L("BOOLEAN"),
                description: L("Deprecated test attribute"),
                inputType: L("TEXT"), enabled: false
            ),
            ExtensionAttribute(
                id: "7", name: L("Office Version"), dataType: L("STRING"),
                description: L("Microsoft Office version"),
                inputType: L("SCRIPT"), enabled: true
            ),
            ExtensionAttribute(
                id: "8", name: L("VPN Connection"), dataType: L("BOOLEAN"),
                description: L("VPN connectivity status"),
                inputType: L("SCRIPT"), enabled: true
            ),
        ]
    }

    // MARK: - Computed values

    private var sortedCoverage: [ExtensionAttributeService.Snapshot.Coverage] {
        switch sortOrder {
        case .devices:
            return snapshot.coverage.sorted { $0.populatedDevices > $1.populatedDevices }
        case .name:
            return snapshot.coverage.sorted { $0.eaName < $1.eaName }
        }
    }

    // MARK: - Sections

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "slider.horizontal.below.rectangle",
                title: L("No Extension Attribute data yet"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or run this command."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: ["ea-results", "computer-extension-attributes"])],
                primaryAction: workspace.collectEmptyAction(tiers: [.inventory])
            )
        }
    }

    private var kpiGrid: some View {
        // Rows are filled evenly, so a tile is never left alone on a row of its own.
        return EqualHeightTileGrid(minTileWidth: 220) {
            // A count of 0 for a half that could not be read is not a count of none.
            let unread = snapshot.unreadableKinds
            let unreadDefinitions = unread.contains("computer-extension-attributes")
            let unreadResults = unread.contains("ea-results")
            StatTile(
                label: L("Defined EAs"),
                value: snapshot.definedEAs > 0 ? "\(snapshot.definedEAs)" : "—",
                sub: snapshot.definedEAs > 0
                    ? L("In Jamf Pro")
                    : (unreadDefinitions ? L("Could not be read") : L("Definitions not collected")),
                fillsHeight: true
            )
            StatTile(
                label: L("EAs With Results"),
                value: unreadResults ? "—" : "\(snapshot.reportingEAs)",
                sub: unreadResults ? L("Could not be read") : L("In the latest results"),
                fillsHeight: true
            )
            StatTile(
                label: L("Total Computers"),
                value: unreadResults ? "—" : "\(snapshot.totalDevices)",
                sub: unreadResults ? L("Could not be read") : L("With EA result data"),
                fillsHeight: true
            )
        }
    }

    private var significantDrops: [EAParseHealthService.CoverageDrift] {
        coverageDrift.filter { $0.deltaPP <= Self.driftAlertThresholdPP }
    }

    /// Sharp coverage drops since the previous collect — renders nothing when
    /// there's nothing worth flagging (no empty-state card).
    @ViewBuilder
    private var driftCard: some View {
        let drops = significantDrops
        if !drops.isEmpty {
            let shown = Array(drops.prefix(Self.driftDisplayCap))
            let remaining = drops.count - shown.count

            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.right.circle.fill")
                            .foregroundStyle(Theme.Colors.warn)
                            .accessibilityHidden(true)
                        SectionHeader(title: L("Coverage Drift"))
                        Spacer()
                    }
                    Text("Fleet coverage dropped sharply for these Extension Attributes since the previous collect. Check the source (script, EA config, or agent rollout) if this is unexpected.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(shown, id: \.eaName) { drift in
                            driftRow(drift)
                        }
                        if remaining > 0 {
                            Text("+\(remaining) more")
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Theme.Colors.warn.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.Colors.warn.opacity(0.35), lineWidth: 0.5)
                        )
                )
            }
        }
    }

    private func driftRow(_ drift: EAParseHealthService.CoverageDrift) -> some View {
        let name = snapshot.shownName(of: drift.eaName) ?? drift.displayName
        return HStack(spacing: 6) {
            Text(name)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg)
            Text("—")
                .foregroundStyle(Theme.Text.tertiary(contrast))
            Text(verbatim: "\(percentFormat.text(drift.previousPct)) → \(percentFormat.text(drift.currentPct))")
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Text.tertiary(contrast))
            Text("(\(Int(drift.deltaPP.rounded()))pp)")
                .font(Theme.Fonts.mono(11, weight: .semibold))
                .foregroundStyle(Theme.Colors.warn)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(name) coverage dropped from \(percentFormat.numberText(drift.previousPct)) percent to \(percentFormat.numberText(drift.currentPct)) percent"
        )
    }

    // EAs carry custom, often legitimately sparse data — a serial-number EA
    // populating 11 devices means 11 Macs run that app, not a broken EA. So
    // this list shows neutral devices-reporting counts, never a coverage %.
    private var coverageCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader(title: L("Extension Attributes"))
                    Spacer()
                    SegmentedControl(
                        selection: $sortOrder,
                        options: SortOrder.allCases.map { ($0, LShown($0.rawValue), nil) }
                    )
                }

                VStack(spacing: 8) {
                    ForEach(Array(sortedCoverage.prefix(30)), id: \.id) { coverage in
                        Button { selectedEA = coverage.eaName } label: {
                            coverageRow(for: coverage)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            coverage.populatedDevices == 1
                                ? L("\(coverage.displayName) extension attribute, 1 device reporting a value")
                                : L("\(coverage.displayName) extension attribute, \(coverage.populatedDevices) devices reporting a value"))
                        .accessibilityHint("Shows its value distribution")
                        .accessibilityAddTraits(selectedEA == coverage.eaName ? .isSelected : [])
                    }

                    if snapshot.coverage.count > 30 {
                        Text("+\(snapshot.coverage.count - 30) more")
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 8)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func coverageRow(for coverage: ExtensionAttributeService.Snapshot.Coverage) -> some View {
        let isSelected = selectedEA == coverage.eaName
        HStack {
            Text(coverage.displayName)
                .font(.callout.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Theme.Colors.fg : Theme.Colors.fg2)
            Spacer()
            Text(coverage.populatedDevices == 1 ? L("\(coverage.populatedDevices) device") : L("\(coverage.populatedDevices) devices"))
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .monospacedDigit()
                .countHelp(.extensionAttributeValue)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .background(
            isSelected ? Theme.Colors.hairline : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func valueDistributionCard(for eaName: String) -> some View {
        if let distribution = snapshot.valueDistributions.first(where: { $0.eaName == eaName }) {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        SectionHeader(title: L("Value Distribution"), trailingValue: distribution.displayName)
                        PNPButton(
                            title: L("Export PNG"),
                            icon: "square.and.arrow.down",
                            style: .neutral,
                            size: .sm
                        ) {
                            exportDistributionPNG(distribution)
                        }
                        .accessibilityLabel("Export \(distribution.displayName) value distribution chart as PNG")
                        .help("Save the \(distribution.displayName) value distribution as a PNG image")
                    }

                    Chart(distribution.top.indices, id: \.self) { index in
                        let item = distribution.top[index]
                        BarMark(
                            x: .value("Count", item.count),
                            y: .value("Value", item.value)
                        )
                        .foregroundStyle(Theme.Colors.gold)
                        .cornerRadius(3)
                        .accessibilityLabel(item.value)
                        .accessibilityValue(item.count == 1 ? L("1 device") : L("\(item.count) devices"))
                    }
                    .frame(height: min(220, max(120, CGFloat(distribution.top.count * 24))))
                    .accessibilityLabel("Value distribution for \(distribution.displayName) extension attribute")
                    .countHelp(.extensionAttributeValue)
                    .accessibilityChartDescriptor(
                        BarDistributionChartDescriptor(
                            title: L("Value distribution for \(distribution.displayName) extension attribute"),
                            unit: "",
                            valueText: deviceCountText,
                            bars: distribution.top.map { item in
                                BarDistributionChartDescriptor.Bar(
                                    label: item.value,
                                    value: Double(item.count)
                                )
                            }
                        )
                    )
                    .chartXScale(domain: distribution.chartDomain)
                    .chartXAxis {
                        AxisMarks(position: .bottom,
                                  values: TrendsView.countTicks(
                                    for: distribution.chartDomain)) { _ in
                            AxisValueLabel()
                                .font(.caption2)
                        }
                    }
                    .chartYAxis {
                        // The default draws each value inside the plot, above its bar, so with
                        // ten or more values a bar kept a pixel or two of its row (macOS 15
                        // and 27); aligned puts the values in a gutter and the bar gets the row.
                        AxisMarks(preset: .aligned, position: .leading) { _ in
                            AxisValueLabel()
                                .font(.caption2)
                        }
                    }

                    distributionFootnote(for: distribution)
                }
            }
        }
    }

    @ViewBuilder
    private func distributionFootnote(
        for distribution: ExtensionAttributeService.Snapshot.ValueDistribution
    ) -> some View {
        if distribution.otherCount > 0 || snapshot.totalRowCount > Self.largeFleetRowThreshold {
            VStack(alignment: .leading, spacing: 2) {
                if distribution.otherCount > 0 {
                    Text(Self.otherValuesNote(
                        values: distribution.otherCount,
                        buckets: distribution.distinctValueCount - distribution.top.count))
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                if snapshot.totalRowCount > Self.largeFleetRowThreshold {
                    Text("Top values shown per EA; generated reports include all values.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private var definitionsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("EA Definitions"))

                if snapshot.definitions.isEmpty {
                    Text("No EA definitions loaded.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    Table(snapshot.definitions) {
                        TableColumn("Name") { definition in
                            Text(definition.name ?? L("Unknown"))
                                .font(.callout.weight(.medium))
                                .foregroundStyle(Theme.Colors.fg)
                                .accessibilityLabel("\(definition.name ?? L("Unknown")), extension attribute name")
                        }
                        .width(min: 150, ideal: 200)

                        TableColumn("Data Type") { definition in
                            Pill(
                                text: definition.dataTypeLabel,
                                tone: pillTone(for: definition.dataType)
                            )
                            .truncatingWithHelp()
                        }
                        .width(min: 80, ideal: 100)

                        TableColumn("Input") { definition in
                            Text(definition.inputType.map(ManagementDetail.displayValue) ?? L("Unknown"))
                                .font(.footnote)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                        .width(min: 80, ideal: 100)

                        TableColumn("Enabled") { definition in
                            Text(definition.enabled == true ? "✓" : "✗")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(definition.enabled == true ? Theme.Colors.ok : Theme.Colors.fgMuted)
                                .accessibilityLabel(definition.enabled == true ? L("Enabled") : L("Disabled"))
                        }
                        .width(min: 60, ideal: 80)
                    }
                    .pageTableHeight(rows: snapshot.definitions.count, columns: [200, 100, 100, 80])
                }
            }
        }
    }

    private func pillTone(for dataType: String?) -> Pill.Tone {
        switch (dataType ?? "").uppercased() {
        case "INTEGER": return .teal
        case "DATE":    return .gold
        default:        return .muted
        }
    }

    // MARK: - PNG export

    /// Routes the value-distribution chart through `DashboardChartExport.render`,
    /// which handles save panel, off-screen rendering, write, and error
    /// surfacing. `BarChartExportView` already supplies its own title/date
    /// frame, so we use `render(...)` (raw canvas) rather than `run(...)`
    /// (which adds a second title/footer layer).
    private func exportDistributionPNG(
        _ distribution: ExtensionAttributeService.Snapshot.ValueDistribution
    ) {
        let totalDevices = snapshot.totalDevices
        let totalRowCount = snapshot.totalRowCount
        let snapshotDate = snapshot.snapshotDate
        let source = FigureSource.named("ea-results", demo: workspace.demoMode)
        let result = DashboardChartExport.render(
            suggestedFilename: DashboardChartExport.filename(for: "ea-values-\(distribution.eaName)", profile: workspace.profile),
            percentFormat: percentFormat
        ) {
            BarChartExportView(
                distribution: distribution,
                totalDevices: totalDevices,
                totalRowCount: totalRowCount,
                snapshotDate: snapshotDate,
                source: source
            )
        }
        if case .failure(let error) = result {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }
}

// MARK: - Chart export snapshot view

extension ExtensionAttributeService.Snapshot.ValueDistribution {
    /// The value charts' count axis, on screen and in the PNG, padded past the longest bar: an
    /// axis ending on the longest bar left out that bar's tick label, and the PNG's count labels
    /// need the room. Every value zero would make a zero-width domain.
    var chartDomain: ClosedRange<Double> {
        0...max(1, Double(top.map(\.count).max() ?? 0) * 1.18)
    }
}

/// Fixed-size view rendered to PNG by `ImageRenderer`. Stands alone — no
/// environment dependencies — so it renders correctly off-screen. Visual
/// contract matches `TrendsView`'s ChartExportView: 848×448, light slate
/// background, serif title, monospaced stats footer.
struct BarChartExportView: View {
    let distribution: ExtensionAttributeService.Snapshot.ValueDistribution
    let totalDevices: Int
    let totalRowCount: Int
    let snapshotDate: Date?
    /// What the footer names as the figures' source: ea-results, or demo data in demo mode.
    let source: String

    /// The footer's right end: where the figures came from and how many rows they read. The
    /// count groups its digits as an en_US `Text` literal did before this was a plain string (a
    /// `verbatim:` interpolation prints "1234").
    nonisolated static func footerText(source: String, rows: Int) -> String {
        "Source: \(source) · Rows: \(ExportText.count(rows))"
    }

    private struct ExportBar: Identifiable {
        let index: Int
        let value: String
        let count: Int
        var id: Int { index }
    }

    private var bars: [ExportBar] {
        distribution.top.enumerated().map { idx, item in
            ExportBar(index: idx, value: item.value, count: item.count)
        }
    }

    private var totalPopulated: Int { distribution.top.reduce(0) { $0 + $1.count } + distribution.otherCount }

    private var dateText: String {
        guard let snapshotDate else { return L("No snapshot date") }
        return L("Snapshot \(Self.dayFormatter.string(from: snapshotDate))")
    }

    // Built once, never mutated after creation.
    nonisolated private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        // A formatter built per call read the zone at that moment; this one follows changes.
        formatter.timeZone = .autoupdatingCurrent
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            DashboardExportHeader(
                title: distribution.displayName,
                subtitle: dateText
            ) {
                VStack(alignment: .trailing, spacing: 5) {
                    Text("\(distribution.top.count)")
                        .font(.system(size: 28, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.Colors.gold)
                    Text("distinct values shown")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.Chart.textTertiary)
                }
            }

            Chart(bars) { bar in
                BarMark(
                    x: .value("Count", bar.count),
                    y: .value("Value", bar.value)
                )
                .foregroundStyle(Theme.Colors.gold)
                .cornerRadius(3)
                .annotation(position: .trailing, alignment: .leading, spacing: 6) {
                    Text("\(bar.count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.Chart.textPrimary)
                }
            }
            .chartXScale(domain: distribution.chartDomain)
            .chartXAxis {
                AxisMarks(
                    position: .bottom, values: TrendsView.countTicks(for: distribution.chartDomain)
                ) { value in
                    AxisGridLine().foregroundStyle(Theme.Chart.borders)
                    AxisTick().foregroundStyle(Theme.Chart.gridLines)
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.Chart.textSecondary)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(preset: .aligned, position: .leading) { _ in
                    AxisValueLabel()
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Chart.textPrimary)
                }
            }
            .chartPlotStyle { plotArea in
                plotArea
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Theme.Chart.borders, lineWidth: 1)
                    )
            }
            .frame(height: 278)
            .accessibilityHidden(true)

            HStack(spacing: 14) {
                exportStat(L("Distinct values"), distribution.distinctValueCount)
                exportStat(L("Top shown"), distribution.top.count)
                exportStat(L("Other bucket"), distribution.otherCount)
                exportStat(L("Populated"), totalPopulated)
                exportStat(L("Devices"), totalDevices)
                Spacer()
                Text(verbatim: Self.footerText(source: source, rows: totalRowCount))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.Chart.textTertiary)
            }
        }
        .padding(24)
        .frame(width: 848, height: 448)
        .background(Theme.Chart.backgroundLight)
    }

    private func exportStat(_ label: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.Chart.textTertiary)
            Text(verbatim: ExportText.count(count))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.Chart.textPrimary)
        }
    }
}

#if DEBUG
/// The value export's own canvas (848 × 448, drawn on paper white), live and in demo mode, with
/// enough rows that the footer's row count has a thousands digit.
private func exportCanvasPreview(isDemo: Bool) -> some View {
    BarChartExportView(
        distribution: .init(
            eaName: "FileVault Status",
            top: [.init(value: "Enabled", count: 1_102), .init(value: "Disabled", count: 98)],
            otherCount: 34, distinctValueCount: 3),
        totalDevices: 1_234, totalRowCount: 1_234,
        snapshotDate: Date(timeIntervalSince1970: 1_796_000_000),
        source: FigureSource.named("ea-results", demo: isDemo))
        .preferredColorScheme(.dark)
}
#Preview("EA value export: live") { exportCanvasPreview(isDemo: false) }
#Preview("EA value export: demo") { exportCanvasPreview(isDemo: true) }
#Preview("Extension Attributes") { pagePreview(ExtensionAttributesView()) }
/// The definitions file is damaged and the results read: a note above says so, the Defined EAs
/// tile says it could not be read, and the definitions card is left out.
#Preview("Extension Attributes: definitions file unreadable") {
    let demo = ExtensionAttributesView.demoSnapshot
    var partial = ExtensionAttributeService.Snapshot(
        definitions: [], coverage: demo.coverage, totalDevices: demo.totalDevices,
        totalRowCount: demo.totalRowCount, valueDistributions: demo.valueDistributions,
        sourceFile: demo.sourceFile, snapshotDate: demo.snapshotDate)
    partial.loadError = .damaged("computer-extension-attributes_2026-12-20.json")
    partial.unreadableKinds = ["computer-extension-attributes"]
    return pagePreview(ExtensionAttributesView(demoSnapshot: partial))
}

/// Nothing read: the error card.
#Preview("Extension Attributes: nothing read") {
    pagePreview(ExtensionAttributesView(demoSnapshot: .failed(.folderNotUsed)))
}
#Preview("Extension Attributes: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(ExtensionAttributesView(), workspace: workspace)
}
#endif
