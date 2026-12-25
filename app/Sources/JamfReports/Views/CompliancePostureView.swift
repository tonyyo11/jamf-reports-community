import SwiftUI
import Charts

/// Compliance posture screen. Buckets devices into the v3.5 STIG band shape
/// (Pass / Low / Med-Low / Medium / High / No Data) using control-gap counts
/// derived from `pro security report`. Designed to grow into the full mSCP
/// failure-count banding once an Extension Attribute is configured.
struct CompliancePostureView: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var snapshot: CompliancePostureService.Snapshot = .empty
    @State private var mscpResults: [MSCPComplianceService.BaselineResult] = []
    /// The newest ea-results file exists but could not be read, so the proxy below is a stand-in.
    @State private var mscpUnreadable = false
    /// config.yaml is there and did not load, so which baselines it names is not known.
    @State private var mscpConfigUnreadable = false
    /// The `dataSource` the snapshot and baselines were read for; the content waits for it to
    /// match, so the screen never says there is no data, or shows another profile's, while one
    /// loads.
    @State private var loadedSource: String?
    @State private var reloads = 0
    /// The bands count every device, so under the scope the screen says so; and when
    /// config.yaml could not be read, that the Macs could not be counted.
    @State private var scopeNote: FleetScopeNote?
    /// A snapshot to draw instead of reading one, for a state the demo data does not reach.
    private let pinned: CompliancePostureService.Snapshot?
    private let pinnedConfigUnreadable: Bool
    private let pinnedBaselines: [MSCPComplianceService.BaselineResult]
    private let pinnedEAResultsUnreadable: Bool

    init(
        pinned: CompliancePostureService.Snapshot? = nil, configUnreadable: Bool = false,
        baselines: [MSCPComplianceService.BaselineResult] = [],
        eaResultsUnreadable: Bool = false
    ) {
        self.pinned = pinned
        pinnedConfigUnreadable = configUnreadable
        pinnedBaselines = baselines
        pinnedEAResultsUnreadable = eaResultsUnreadable
    }

    /// What the body draws under the banners. A failed `security` read stops the claims that
    /// need it (the control-gap bands, coverage and per-OS cards), not the mSCP baseline
    /// results, which come from `ea-results` and the config's baselines.
    enum Shown: Equatable {
        /// The read failed and no baseline was evaluated: the error card alone.
        case failure
        /// The read failed and the baselines were evaluated: a banner over their donuts.
        case baselinesOnly
        case empty
        case figures
    }

    static func shown(
        snapshot: CompliancePostureService.Snapshot,
        baselines: [MSCPComplianceService.BaselineResult]
    ) -> Shown {
        if snapshot.loadError != nil { return baselines.isEmpty ? .failure : .baselinesOnly }
        return snapshot.totalDevices == 0 && baselines.isEmpty ? .empty : .figures
    }

    /// A failed read has no dates, so "never collected" would sit beside the card that says the
    /// read failed.
    static func showsCollectNowBanner(_ snapshot: CompliancePostureService.Snapshot) -> Bool {
        snapshot.loadError == nil
    }

    /// The proxy note explains the bands below it, which a failed read does not draw. It tells a
    /// reader to configure a Compliance EA, so it stays away from baselines config.yaml names
    /// but the app could not read: they exist, and the banner above says why they are not shown.
    static func showsProxyNote(
        snapshot: CompliancePostureService.Snapshot, baselinesEmpty: Bool, baselinesUnread: Bool
    ) -> Bool {
        baselinesEmpty && !baselinesUnread && snapshot.loadError == nil
    }

    /// Both mSCP notes say the baselines are not shown, so they stand over the figures and over
    /// the empty state (a config that cannot be read also stops the collect that state offers).
    /// A failed read draws its error card alone, which names its own cause.
    static func showsMSCPBanners(
        snapshot: CompliancePostureService.Snapshot,
        baselines: [MSCPComplianceService.BaselineResult]
    ) -> Bool {
        switch shown(snapshot: snapshot, baselines: baselines) {
        case .figures, .empty: return true
        case .failure, .baselinesOnly: return false
        }
    }

    var body: some View {
        PageScaffold {
            PageHeader(
                kicker: L("Posture"),
                title: L("Compliance Posture"),
                subtitle: subtitle,
                // The demo dataset is fixed; an age measured from today would grow
                // for as long as the demo stays open.
                lastModified: workspace.demoMode ? nil : snapshot.snapshotDate
            )
            ScopeFootnote(note: scopeNote)

            if loadedSource != dataSource {
                ScreenLoadingCard(what: L("compliance posture"))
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

    @ViewBuilder
    private var content: some View {
        // Shared StaleDataBanner surfaces snapshot freshness above the main content.
        // Suppressed in demo mode (the demo dataset is intentionally static and
        // not user-perceivably "stale"). Renders nothing when source is .fresh.
        if !workspace.demoMode && Self.showsCollectNowBanner(snapshot) {
            CollectNowBanner(source: snapshot.cacheSource, tiers: [.inventory])
        }

        let showsMSCP = Self.showsMSCPBanners(snapshot: snapshot, baselines: mscpResults)
        let resultsNote: String? = mscpUnreadable && showsMSCP
            ? L("The newest ea-results file could not be read, so the mSCP baselines are not shown. The file is named in Settings › Logging.")
            : nil
        let configNote: String? = mscpConfigUnreadable && showsMSCP
            ? L("config.yaml could not be read, so the mSCP baselines it names are not shown. Config Doctor says why.")
            : nil
        // One announcement for both: two at once cut each other off.
        let spoken = [resultsNote, configNote].compactMap { $0 }.joined(separator: " ")

        if let note = resultsNote {
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                action: InlineBannerAction(
                    label: L("Open Settings"), icon: "gearshape",
                    help: L("Settings › Logging names the file.")
                ) {
                    NotificationCenter.default.post(
                        name: .navigateToTab, object: nil,
                        userInfo: ["tab": Tab.settings.rawValue])
                },
                announcement: spoken
            ) {
                Text(note)
            }
        }

        if let note = configNote {
            InlineBanner(
                icon: "exclamationmark.triangle.fill", tone: .warn,
                announcement: resultsNote == nil ? spoken : nil
            ) {
                Text(note)
            }
        }

        // Show proxy note only when using proxy compliance (no mSCP baselines)
        if Self.showsProxyNote(
            snapshot: snapshot, baselinesEmpty: mscpResults.isEmpty,
            baselinesUnread: mscpUnreadable || mscpConfigUnreadable) {
            proxyNoteCard
        }

        switch (Self.shown(snapshot: snapshot, baselines: mscpResults), snapshot.loadError) {
        case (.failure, let failure?):
            ReadFailureCard(
                title: L("Couldn't read compliance data"),
                text: CompliancePostureService.text(for: failure), remedy: failure.remedyTab,
                retry: { reloads += 1 })
        case (.baselinesOnly, let failure?):
            PartialReadBanner(
                text: CompliancePostureService.text(for: failure), retry: { reloads += 1 })
            mscpBaselineDonuts
        case (.empty, _):
            emptyState
        default:
            // Show mSCP baseline donuts when available, otherwise proxy bands
            if !mscpResults.isEmpty {
                mscpBaselineDonuts
            } else {
                bandsHeroCard
            }
            aiInsightCard
            controlCoverageCard
            perOSBreakdownCard
        }
    }

    private var subtitle: String? {
        if !mscpResults.isEmpty {
            return MSCPComplianceService.evaluatedSummary(mscpResults)
        } else if snapshot.totalDevices > 0 {
            return (snapshot.totalDevices == 1 ? L("\(snapshot.totalDevices) device evaluated by control-gap proxy.") : L("\(snapshot.totalDevices) devices evaluated by control-gap proxy."))
        } else {
            return nil
        }
    }

    // MARK: - Data loading

    /// Changes when the profile does, and when demo mode flips under the same profile name.
    private var dataSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Decodes off the main thread; the task is cancelled when `dataSource` or `reloads` changes.
    private func load() async {
        let source = dataSource
        if let pinned {
            snapshot = pinned
            mscpResults = pinnedBaselines
            mscpUnreadable = pinnedEAResultsUnreadable
            mscpConfigUnreadable = pinnedConfigUnreadable
            loadedSource = source
            return
        }
        if loadedSource != source {
            loadedSource = nil
            snapshot = .empty
            mscpResults = []
            mscpUnreadable = false
            mscpConfigUnreadable = false
            scopeNote = nil
        }
        // A read that outlived its profile is dropped: another workspace's scope is not this
        // screen's note.
        guard let scope = await ScreenLoad.scope(
            of: workspace, stillCurrent: { source == dataSource }) else { return }
        scopeNote = FleetScopeNote.wholeFleetScreen(scope: scope)
        guard !workspace.demoMode else {
            snapshot = DemoData.compliancePostureSnapshot
            mscpResults = DemoData.complianceBaselineResults
            mscpUnreadable = false
            mscpConfigUnreadable = false
            loadedSource = source
            return
        }
        let profile = workspace.profile
        // The security snapshot, the computers snapshot the hardware rule reads and
        // ea-results are parsed whole; on a large fleet that stalled the screen.
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { source == dataSource },
            read: {
                (CompliancePostureService.load(profile: profile),
                 Self.loadBaselineOutcome(profile: profile))
            }
        ) else { return }
        snapshot = loaded.0
        mscpResults = loaded.1.results
        mscpUnreadable = loaded.1.unreadable
        mscpConfigUnreadable = loaded.1.configUnreadable
        loadedSource = source
    }

    /// The configured mSCP baselines' results; none when config.yaml names none. A config.yaml
    /// that is there and does not load is `configUnreadable`, not "names none".
    nonisolated static func loadBaselineOutcome(
        profile: String
    ) -> (results: [MSCPComplianceService.BaselineResult], unreadable: Bool,
          configUnreadable: Bool) {
        let read = ConfigLoader.read(profile: profile)
        if read.unreadable { return ([], false, true) }
        guard let baselines = read.config?.compliance?.resolvedBaselines, !baselines.isEmpty
        else { return ([], false, false) }
        let checked = MSCPComplianceService.loadChecked(profile: profile, baselines: baselines)
        return (checked.results, checked.unreadable, false)
    }

    // MARK: - Sections

    private var proxyNoteCard: some View {
        Card(padding: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "info.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fgMuted)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Banded by control-gap count")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Text("Each device is bucketed by how many of FileVault, SIP, Firewall, and Gatekeeper are failing. For full mSCP failure-count banding, configure a Compliance EA in your Jamf Pro tenant.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                title: L("No compliance snapshot yet"),
                message: L("Collect data for this screen with the Collect now banner when it shows, or run this command."),
                commands: [EmptyStateView.collectCommand(
                    profile: workspace.profile, kinds: ["security"])],
                primaryAction: workspace.collectEmptyAction(tiers: [.refresh])
            )
        }
    }

    private var bandsHeroCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Compliance Bands"), trailing: L("Fleet-wide"))
                    PNPButton(
                        title: L("Export PNG"),
                        icon: "square.and.arrow.down",
                        style: .neutral,
                        size: .sm,
                        action: exportBandsDonut
                    )
                    .disabled(snapshot.bands.allSatisfy { $0.count == 0 })
                    .accessibilityLabel("Export compliance bands donut as PNG")
                    .help("Save the fleet-wide compliance bands donut as a PNG image")
                }
                HStack(alignment: .top, spacing: 28) {
                    bandsDonut
                        .frame(width: 220, height: 220)
                    bandsLegend
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// The bands image's footer: the report it came from, or demo data in the demo workspace,
    /// and how many devices the bands count.
    nonisolated static func bandsFootnote(total: Int, demo: Bool) -> String {
        let source = FigureSource.named("pro report security", demo: demo)
        let devices = ExportText.counted(total, "device", "devices")
        return "Source: \(source) · \(devices) banded by control-gap count"
    }

    nonisolated static func mscpFootnote(
        devicesWithData: Int, totalDevices: Int, demo: Bool
    ) -> String {
        let evaluated = ExportText.counted(totalDevices, "device evaluated", "devices evaluated")
        return "Source: \(FigureSource.named("mSCP Extension Attribute", demo: demo))"
            + " · \(ExportText.count(devicesWithData)) of \(evaluated)"
    }

    private func exportBandsDonut() {
        let bands = snapshot.bands
        let total = snapshot.totalDevices
        let result = DashboardChartExport.run(
            title: "Compliance Bands",
            subtitle: "Compliance Posture",
            footnote: Self.bandsFootnote(total: total, demo: workspace.demoMode),
            suggestedFilename: DashboardChartExport.filename(for: "compliance-bands", profile: workspace.profile),
            percentFormat: percentFormat
        ) {
            CompliancePostureBandsDonutExport(bands: bands)
        }
        if case .failure(let error) = result {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    private var mscpBaselineDonuts: some View {
        ForEach(Array(mscpResults.enumerated()), id: \.offset) { index, result in
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        SectionHeader(
                            title: result.displayName,
                            trailing: L("mSCP Compliance")
                        )
                        PNPButton(
                            title: L("Export PNG"),
                            icon: "square.and.arrow.down",
                            style: .neutral,
                            size: .sm,
                            action: { exportMSCPDonut(result: result) }
                        )
                        .disabled(result.totalDevices == 0)
                        .accessibilityLabel("Export \(result.displayName) compliance donut as PNG")
                        .help("Save the \(result.displayName) compliance donut as a PNG image")
                    }
                    HStack(alignment: .top, spacing: 28) {
                        mscpDonutChart(for: result)
                            .frame(width: 220, height: 220)
                        mscpLegend(for: result)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // Compliance percentage and rule count if available
                    HStack {
                        if let pct = result.compliancePct {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Compliance Rate")
                                    .font(.caption)
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                                Text(percentFormat.text(pct))
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(Theme.Colors.fg)
                                Text(result.complianceRateBasisText)
                                    .font(.caption)
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Devices Evaluated")
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                            Text("\(result.devicesWithData)")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(Theme.Colors.fg)
                            Text(result.evaluatedBasisText)
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                    // Diagnostic: shown only when every device is No Data, which
                    // means the configured EA column name matched no rows — likely
                    // a config typo.
                    if result.devicesWithData == 0 && result.totalDevices > 0 {
                        noMatchDiagnostic(result: result)
                    }
                }
            }
        }
    }

    /// Caption displayed when matched device count is zero — signals a likely
    /// `failures_count_column` config typo without cluttering the normal view.
    @ViewBuilder
    private func noMatchDiagnostic(result: MSCPComplianceService.BaselineResult) -> some View {
        let msg = (result.totalDevices == 1 ? L("0 of \(result.totalDevices) device matched EA column \"\(result.failuresCountColumn)\" — verify the column name matches your Jamf EA.") : L("0 of \(result.totalDevices) devices matched EA column \"\(result.failuresCountColumn)\" — verify the column name matches your Jamf EA."))
        Text(msg)
            .font(.caption)
            .foregroundStyle(Theme.Colors.warn)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(msg)
    }

    @ViewBuilder
    private func mscpDonutChart(for result: MSCPComplianceService.BaselineResult) -> some View {
        let slices = MSCPChartDataBuilder.toDonutSlices(result: result)
        Chart(slices.filter { $0.count > 0 }) { slice in
            SectorMark(
                angle: .value("Count", slice.count),
                innerRadius: .ratio(0.62),
                angularInset: 1.6
            )
            .foregroundStyle(Color(cgColor: slice.color))
            .accessibilityLabel(ComplianceBandingService.shown(slice.label))
            .accessibilityValue(slice.count == 1 ? L("1 device, \(percentFormat.text(slice.pct))")
                : L("\(slice.count) devices, \(percentFormat.text(slice.pct))"))
        }
        .chartLegend(.hidden)
        .accessibilityLabel("\(result.displayName) compliance bands")
        .accessibilityChartDescriptor(
            SectorChartDescriptor(
                title: L("\(result.displayName) Compliance Bands"),
                unit: "",
                valueText: deviceCountText,
                slices: slices.filter { $0.count > 0 }.map { slice in
                    SectorChartDescriptor.Slice(
                        label: ComplianceBandingService.shown(slice.label),
                        value: Double(slice.count)
                    )
                }
            )
        )
    }

    @ViewBuilder
    private func mscpLegend(for result: MSCPComplianceService.BaselineResult) -> some View {
        let slices = MSCPChartDataBuilder.toDonutSlices(result: result)
        VStack(alignment: .leading, spacing: 8) {
            Text(result.shareBasisText)
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
            ForEach(slices, id: \.label) { slice in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(cgColor: slice.color))
                        .frame(width: 12, height: 12)
                    Text(ComplianceBandingService.shown(slice.label))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                    Spacer()
                    Text("\(slice.count)")
                        .font(Theme.Fonts.mono(12, weight: .semibold))
                        .foregroundStyle(Theme.Colors.fg2)
                        .monospacedDigit()
                    Text(percentFormat.text(slice.pct))
                        .font(Theme.Fonts.mono(11))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .frame(minWidth: 56, alignment: .trailing)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(slice.count == 1
                    ? L("\(ComplianceBandingService.shown(slice.label)), 1 device, \(percentFormat.numberText(slice.pct)) percent")
                    : L("\(ComplianceBandingService.shown(slice.label)), \(slice.count) devices, \(percentFormat.numberText(slice.pct)) percent"))
            }
        }
    }

    private func exportMSCPDonut(result: MSCPComplianceService.BaselineResult) {
        let slices = MSCPChartDataBuilder.toDonutSlices(result: result)
        let filename = DashboardChartExport.filename(for: "\(result.name.lowercased().replacingOccurrences(of: " ", with: "-"))-compliance-bands", profile: workspace.profile)
        let exportResult = DashboardChartExport.run(
            title: "\(result.displayName) Compliance Bands",
            subtitle: "Compliance Posture",
            footnote: Self.mscpFootnote(
                devicesWithData: result.devicesWithData, totalDevices: result.totalDevices,
                demo: workspace.demoMode),
            suggestedFilename: filename,
            percentFormat: percentFormat
        ) {
            MSCPComplianceBandsDonutExport(
                result: result,
                slices: slices
            )
        }
        if case .failure(let error) = exportResult {
            workspace.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    private var bandsDonut: some View {
        Chart(snapshot.bands.filter { $0.count > 0 }) { band in
            SectorMark(
                angle: .value("Count", band.count),
                innerRadius: .ratio(0.62),
                angularInset: 1.6
            )
            .foregroundStyle(Color(hex: band.colorHex))
            .accessibilityLabel(ComplianceBandingService.shown(band.label))
            .accessibilityValue(band.count == 1 ? L("1 device, \(percentFormat.text(band.pct))")
                : L("\(band.count) devices, \(percentFormat.text(band.pct))"))
        }
        .chartLegend(.hidden)
        .accessibilityLabel("Fleet compliance bands")
        .accessibilityChartDescriptor(
            SectorChartDescriptor(
                title: L("Fleet Compliance Bands"),
                unit: "",
                valueText: deviceCountText,
                slices: snapshot.bands.filter { $0.count > 0 }.map { band in
                    SectorChartDescriptor.Slice(
                        label: ComplianceBandingService.shown(band.label),
                        value: Double(band.count)
                    )
                }
            )
        )
    }

    private var bandsLegend: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(snapshot.bands) { band in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(hex: band.colorHex))
                        .frame(width: 12, height: 12)
                    Text(ComplianceBandingService.shown(band.label))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                    Text("(\(band.range))")
                        .font(Theme.Fonts.mono(10.5))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                    Spacer()
                    Text("\(band.count)")
                        .font(Theme.Fonts.mono(12, weight: .semibold))
                        .foregroundStyle(Theme.Colors.fg2)
                        .monospacedDigit()
                        .countHelp(.complianceBand)
                    Text(percentFormat.text(band.pct))
                        .font(Theme.Fonts.mono(11))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .frame(minWidth: 56, alignment: .trailing)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(band.count == 1
                    ? L("\(ComplianceBandingService.shown(band.label)), 1 device, \(percentFormat.numberText(band.pct)) percent")
                    : L("\(ComplianceBandingService.shown(band.label)), \(band.count) devices, \(percentFormat.numberText(band.pct)) percent"))
            }
        }
    }

    /// macOS 27, opt-in: which control and macOS version to work first, from the control-gap
    /// counts. The card hides itself while `ai.enabled` is off, and with no security snapshot.
    @ViewBuilder
    private var aiInsightCard: some View {
        if AIInsightCard.isOffered(demoMode: workspace.demoMode),
           let input = Localization.english { FleetInsightInput.posture(
               .compliance(snapshot, showsBands: mscpResults.isEmpty)) } {
            AIInsightCard(
                title: L("AI Posture Insight"),
                idleText: L("Suggest which control and macOS version to work first using on-device intelligence."),
                provenanceText: L("AI-generated from the control-gap counts on this screen — verify against the bars below."),
                input: input
            )
        }
    }

    private var controlCoverageCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: L("Control Coverage Gaps"))
                ForEach(snapshot.controlGaps) { gap in
                    ControlGapRow(gap: gap, percentFormat: percentFormat)
                }
            }
        }
    }

    static func controlBarCountText(_ gap: CompliancePostureService.Snapshot.ControlGap) -> String {
        guard gap.reportedDevices > 0 else { return L("Not reported") }
        var parts = [L("\(gap.failingDevices) failing")]
        if gap.warningDevices > 0 { parts.append(warningCount(gap.warningDevices)) }
        if gap.notReportedDevices > 0 { parts.append(notReportedText(gap)) }
        return parts.joined(separator: " · ")
    }

    /// The bar ignores its children for VoiceOver, so the warnings must be in the label.
    static func controlBarAccessibilityLabel(
        _ gap: CompliancePostureService.Snapshot.ControlGap, format: PercentFormat
    ) -> String {
        guard let pct = gap.pct else { return L("\(gap.control) control coverage, not reported") }
        var label = L("\(gap.control) control coverage, \(format.numberText(pct)) percent failing, \(gap.failingDevices) of \(gap.reportedDevices) devices")
        if gap.warningDevices > 0 { label += ", " + warningCount(gap.warningDevices) }
        if gap.notReportedDevices > 0 { label += ", " + notReportedText(gap) }
        return label
    }

    /// With most Macs not reporting the control, the share alone reads as a pass, so the count
    /// carries its total.
    private static func notReportedText(
        _ gap: CompliancePostureService.Snapshot.ControlGap
    ) -> String {
        gap.mostlyUnreported
            ? L("not reported: \(gap.notReportedDevices) of \(gap.totalDevices)")
            : L("not reported: \(gap.notReportedDevices)")
    }

    private static func warningCount(_ count: Int) -> String {
        count == 1 ? L("1 warning") : L("\(count) warnings")
    }

    nonisolated static func barColor(
        for gap: CompliancePostureService.Snapshot.ControlGap, contrast: ColorSchemeContrast
    ) -> Color {
        guard let pct = gap.pct else { return Theme.Text.tertiary(contrast) }
        switch pct {
        case ..<1:  return gap.mostlyUnreported ? Theme.Text.tertiary(contrast) : Theme.Colors.ok
        case ..<5:  return Theme.Colors.goldBright
        case ..<15: return Theme.Colors.warn
        default:    return Theme.Colors.danger
        }
    }

    nonisolated static func controlIcon(
        for gap: CompliancePostureService.Snapshot.ControlGap
    ) -> String {
        guard let pct = gap.pct else { return "minus.circle" }
        switch pct {
        case ..<1:  return gap.mostlyUnreported ? "minus.circle" : "checkmark.circle.fill"
        case ..<5:  return Theme.Severity.medium.systemImage
        case ..<15: return Theme.Severity.high.systemImage
        default:    return Theme.Severity.critical.systemImage
        }
    }

    private var perOSBreakdownCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                // Always banded by control gaps. Under mSCP donuts, say so rather than
                // let these bars read as the baselines' failed-rule bands.
                SectionHeader(
                    title: L("Per-OS Breakdown"),
                    trailing: mscpResults.isEmpty ? nil : L("Control-gap proxy")
                )
                .help(Self.perOSProxyHelp)
                if snapshot.perOSMajor.isEmpty {
                    Text("Not enough OS version data in this snapshot.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    perOSGrid
                }
            }
        }
    }

    private static var perOSProxyHelp: String {
        L("Each Mac is banded by how many of FileVault, SIP, Firewall and Gatekeeper it fails, not by failed mSCP rules.")
    }

    private var perOSGrid: some View {
        let largestRow = snapshot.perOSMajor.map { $0.bands.reduce(0) { $0 + $1.count } }.max() ?? 0
        return VStack(spacing: 8) {
            ForEach(snapshot.perOSMajor, id: \.osMajor) { row in
                HStack(alignment: .center, spacing: 12) {
                    Text(ComplianceBandingService.osLabel(row.osMajor))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                        .frame(width: 150, alignment: .leading)
                    perOSStack(row.bands, largestRow: largestRow)
                        .frame(height: 14)
                    Text("\(row.bands.reduce(0) { $0 + $1.count })")
                        .font(Theme.Fonts.mono(11))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .frame(minWidth: 50, alignment: .trailing)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(perOSAccessibilityLabel(for: row))
            }
        }
    }

    /// One scale for every row: the largest row fills the width.
    private func perOSStack(_ bands: [ComplianceBand], largestRow: Int) -> some View {
        let parts = ComplianceBandingService.perOSWidthFractions(bands, largestRowTotal: largestRow)
        return GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(parts, id: \.band.id) { part in
                    Rectangle()
                        .fill(Color(hex: part.band.colorHex))
                        .frame(width: geo.size.width * part.fraction)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
    }

    private func perOSAccessibilityLabel(for row: (osMajor: Int, bands: [ComplianceBand])) -> String {
        let osName = ComplianceBandingService.osLabel(row.osMajor)
        let totalDevices = row.bands.reduce(0) { $0 + $1.count }
        let majorBand = row.bands.max(by: { $0.count < $1.count })
            .map { ComplianceBandingService.shown($0.label) } ?? L("Unknown")
        return totalDevices == 1 ? L("\(osName), 1 device, majority in \(majorBand) band")
            : L("\(osName), \(totalDevices) devices, majority in \(majorBand) band")
    }
}

// MARK: - Export-only chart

/// Light-mode export rendering of the compliance bands donut. Uses the
/// `band.colorHex` values directly — they're already chosen for category
/// distinguishability on light backgrounds.
private struct CompliancePostureBandsDonutExport: View {
    @Environment(\.percentFormat) private var percentFormat
    let bands: [ComplianceBand]

    private var visibleBands: [ComplianceBand] { bands.filter { $0.count > 0 } }
    private var total: Int { bands.reduce(0) { $0 + $1.count } }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            Chart(visibleBands) { band in
                SectorMark(
                    angle: .value("Count", band.count),
                    innerRadius: .ratio(0.62),
                    angularInset: 1.6
                )
                .foregroundStyle(Color(hex: band.colorHex))
            }
            .chartLegend(.hidden)
            .frame(width: 260, height: 260)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(bands) { band in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(hex: band.colorHex))
                            .frame(width: 10, height: 10)
                        Text(band.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0x111827))
                        Text("(\(band.range))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x64748B))
                        Spacer(minLength: 6)
                        Text("\(band.count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x111827))
                            .monospacedDigit()
                        Text(percentFormat.text(band.pct))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x475569))
                            .frame(width: 50, alignment: .trailing)
                            .monospacedDigit()
                    }
                }
                if total > 0 {
                    Text("Total: " + ExportText.counted(total, "device", "devices"))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0x475569))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - mSCP Export Chart

/// Light-mode export rendering of an mSCP compliance bands donut.
private struct MSCPComplianceBandsDonutExport: View {
    @Environment(\.percentFormat) private var percentFormat
    let result: MSCPComplianceService.BaselineResult
    let slices: [ChartRenderer.DonutSlice]

    private var visibleSlices: [ChartRenderer.DonutSlice] { slices.filter { $0.count > 0 } }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            Chart(visibleSlices, id: \.label) { slice in
                SectorMark(
                    angle: .value("Count", slice.count),
                    innerRadius: .ratio(0.62),
                    angularInset: 1.6
                )
                .foregroundStyle(Color(cgColor: slice.color))
            }
            .chartLegend(.hidden)
            .frame(width: 260, height: 260)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(slices, id: \.label) { slice in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(cgColor: slice.color))
                            .frame(width: 10, height: 10)
                        Text(slice.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0x111827))
                        Spacer(minLength: 6)
                        Text("\(slice.count)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x111827))
                            .monospacedDigit()
                        Text(percentFormat.text(slice.pct))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x475569))
                            .frame(width: 50, alignment: .trailing)
                            .monospacedDigit()
                    }
                }
                if result.totalDevices > 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total: " + ExportText.counted(
                            result.totalDevices, "device", "devices"))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0x475569))
                        if let pct = result.compliancePct {
                            Text("Compliance: \(percentFormat.text(pct))")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color(hex: 0x475569))
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One control's bar. Its own view, so a preview can show a gap the demo data does not hold.
struct ControlGapRow: View {
    let gap: CompliancePostureService.Snapshot.ControlGap
    let percentFormat: PercentFormat
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HStack(spacing: 4) {
                    let icon = CompliancePostureView.controlIcon(for: gap)
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(tone)
                    Text(gap.control)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Theme.Colors.fg)
                }
                Spacer()
                Text(CompliancePostureView.controlBarCountText(gap))
                    .font(Theme.Fonts.mono(11))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                Text(gap.pct.map { percentFormat.text($0) } ?? "—")
                    .font(Theme.Fonts.mono(11, weight: .semibold))
                    .foregroundStyle(tone)
                    .frame(minWidth: 56, alignment: .trailing)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.06))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(tone)
                        .frame(width: max(
                            0, min(geo.size.width, geo.size.width * (gap.pct ?? 0) / 100)))
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            CompliancePostureView.controlBarAccessibilityLabel(gap, format: percentFormat))
    }

    private var tone: Color { CompliancePostureView.barColor(for: gap, contrast: contrast) }
}

#if DEBUG
#Preview("Compliance Posture: control bars, most Macs did not report") {
    func gap(_ control: String, failing: Int, notReported: Int)
        -> CompliancePostureService.Snapshot.ControlGap {
        .init(control: control, failingDevices: failing, totalDevices: 40,
              notReportedDevices: notReported)
    }
    return VStack(alignment: .leading, spacing: 6) {
        // The names a live row carries: the row says why itself.
        ControlGapRow(gap: gap("FileVault", failing: 0, notReported: 3), percentFormat: .standard)
        ControlGapRow(gap: gap("Firewall", failing: 0, notReported: 30), percentFormat: .standard)
        ControlGapRow(gap: gap("Gatekeeper", failing: 2, notReported: 30),
                      percentFormat: .standard)
        ControlGapRow(gap: gap("SIP", failing: 0, notReported: 40), percentFormat: .standard)
    }
    .padding(16)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#Preview("Compliance Posture") { pagePreview(CompliancePostureView()) }
/// config.yaml is there and does not load: the warning above the data that stands in.
#Preview("Compliance Posture: config.yaml not readable") {
    pagePreview(CompliancePostureView(
        pinned: DemoData.compliancePostureSnapshot, configUnreadable: true))
}
/// A folder the app cannot read: the error card alone, with no proxy note above it.
#Preview("Compliance Posture: folder not readable") {
    pagePreview(CompliancePostureView(
        pinned: .failed(.folderNotUsed)))
}
/// A config.yaml that could not be read, so the data folder is not known: the card names it.
#Preview("Compliance Posture: failed read names config.yaml") {
    pagePreview(CompliancePostureView(pinned: .failed(.configUnreadable)))
}
/// The security read failed and the baselines evaluated: the warning over their donuts, with
/// the proxy-dependent cards left out.
#Preview("Compliance Posture: security read failed, baselines evaluated") {
    pagePreview(CompliancePostureView(
        pinned: .failed(.damaged("security_2026-12-20.json")),
        baselines: DemoData.complianceBaselineResults))
}
/// A fleet with no devices and an unreadable config.yaml, on a store that is not the demo's (a
/// demo store hides the collect banner too): the empty state, with the note that the baselines
/// are not shown because the file cannot be read. An empty profile name is one the writers refuse.
#Preview("Compliance Posture: empty fleet, config.yaml not readable") {
    let workspace = WorkspaceStore(demoMode: false)
    workspace.profile = ""
    return pagePreview(
        CompliancePostureView(pinned: .empty, configUnreadable: true), workspace: workspace)
}
/// An empty fleet whose newest ea-results file cannot be read, alone and with the config.yaml
/// note under it: both notes over the empty state's card and its collect command.
#Preview("Compliance Posture: empty fleet, ea-results not readable") {
    let workspace = WorkspaceStore(demoMode: false)
    workspace.profile = "acme"
    return pagePreview(
        CompliancePostureView(pinned: .empty, eaResultsUnreadable: true), workspace: workspace)
}

#Preview("Compliance Posture: empty fleet, ea-results and config.yaml not readable") {
    let workspace = WorkspaceStore(demoMode: false)
    workspace.profile = "acme"
    return pagePreview(
        CompliancePostureView(pinned: .empty, configUnreadable: true, eaResultsUnreadable: true),
        workspace: workspace)
}

/// Both at once, as for a linked config.yaml: the error card alone, with no note about a view
/// that stands in.
#Preview("Compliance Posture: failed read with config.yaml unreadable") {
    pagePreview(CompliancePostureView(
        pinned: .failed(.folderNotUsed), configUnreadable: true))
}
#Preview("Compliance Posture: unmanaged left out") {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.configState.excludeUnmanaged = true
    return pagePreview(CompliancePostureView(), workspace: workspace)
}
#endif
