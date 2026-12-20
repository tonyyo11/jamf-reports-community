import SwiftUI

extension TrendsView {
    // MARK: Snapshot archive (timeline of weekly bars)

    var snapshotArchive: some View {
        let points = heroPoints
        let trendDates = points.map(\.date)
        return Card(padding: Theme.Metrics.cardPad) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Snapshot Archive"))
                        HStack(spacing: 4) {
                            Text("snapshots/summaries/")
                                .font(Theme.Fonts.mono(11.5))
                            Text("· \(Self.summariesInRange(trendDates.count)) · one per day, written by collect")
                        }
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        PNPButton(title: L("Show in Finder"), icon: "folder", size: .sm) {
                            openSummariesFolder()
                        }
                        .disabled(workspaceStore.demoMode)
                        .help(workspaceStore.demoMode
                              ? Self.demoSummariesFolderHelp
                              : "Open the archived summaries folder so you can inspect or copy snapshot JSON.")
                        PNPButton(
                            title: isArchiving ? L("Archiving…") : L("Archive now"),
                            icon: isArchiving ? "hourglass" : "icloud.and.arrow.up",
                            style: .gold,
                            size: .sm
                        ) {
                            Task { await archiveNow() }
                        }
                        .disabled(isArchiving || workspaceStore.demoMode)
                    }
                }

                if let labels = Self.archiveDateLabels(trendDates) {
                    let currentMetricValues = points.map(\.value)
                    let lastIdx = currentMetricValues.indices.last
                    let rangeMax = max(currentMetricValues.max() ?? 1.0, 1.0)
                    HStack(spacing: 4) {
                        ForEach(Array(trendDates.enumerated()), id: \.offset) { idx, date in
                            let isLatest = idx == lastIdx
                            let v = currentMetricValues[safe: idx] ?? 0
                            let h = 4 + (v / rangeMax) * 36
                            TrendsArchiveBar(
                                date: date, point: points[idx], height: h, isLatest: isLatest,
                                unit: metric.unit)
                        }
                    }
                    .frame(height: 56)
                    .padding(.vertical, 8)
                    .motionSafeAnimation(
                        .spring(response: 0.4, dampingFraction: 0.8), value: metric)

                    Divider().background(Theme.Colors.hairline)
                    let lastDay = IssuesBlockText.day(labels.last, yearUnlessCurrent: true)
                    HStack {
                        Text(IssuesBlockText.day(labels.first, yearUnlessCurrent: true))
                        Spacer()
                        Text(IssuesBlockText.day(labels.middle, yearUnlessCurrent: true))
                        Spacer()
                        Text("\(lastDay) · latest")
                            .foregroundStyle(Theme.Colors.goldBright)
                    }
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    Text("No snapshot in this range records \(metricLabel(metric)).")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    /// The three dates printed under the archive bars: the range's own first, middle and last
    /// snapshot. nil with no snapshot, so the card says so and prints no date, never today's.
    struct ArchiveDateLabels: Equatable, Sendable {
        let first: Date
        let middle: Date
        let last: Date
    }

    nonisolated static func archiveDateLabels(_ dates: [Date]) -> ArchiveDateLabels? {
        guard let first = dates.first, let last = dates.last else { return nil }
        return ArchiveDateLabels(first: first, middle: dates[dates.count / 2], last: last)
    }

    // MARK: Archive

    static var demoSummariesFolderHelp: String {
        L("Demo summaries are not on disk. Opening their folder needs a live profile.")
    }

    /// Opens the archived summaries folder. Never in demo mode: the demo's
    /// summaries are not on disk, and its profile's name could match a real
    /// workspace's folder.
    func openSummariesFolder() {
        guard !workspaceStore.demoMode else { return }
        if let dir = try? WorkspacePaths.summariesDir(for: workspaceStore.profile) {
            SystemActions.openFolder(dir)
        }
    }

    private func archiveNow() async {
        // Collecting runs jamf-cli against the selected profile, a fictional
        // one in demo mode; the button is disabled there too.
        guard !workspaceStore.demoMode else { return }
        let profile = workspaceStore.profile
        guard workspaceStore.beginReportRun(for: profile) else { return }
        defer { workspaceStore.clearRunInProgress(for: profile) }
        isArchiving = true
        workspaceStore.globalStatus = "collect + generate · \(profile)"
        // Status-bar race guard — see AuditView.runAudit comment.
        do {
            let exit = try await bridge.collectThenGenerate(profile: profile) { [weak workspaceStore] line in
                Task { @MainActor in
                    guard let workspaceStore, self.isArchiving else { return }
                    workspaceStore.globalStatus = line.text
                }
            }
            isArchiving = false
            workspaceStore.globalStatus = nil
            if exit == 0 {
                workspaceStore.toast = Toast(message: L("Archive generated successfully"), style: .success)
                // Archive just wrote new files on the same profile — force a
                // re-scan, off-main like every other load (a sync reload here
                // was the last surviving main-thread scan).
                reloadCount += 1
            } else {
                workspaceStore.toast = Toast(message: L("Archive failed · exit \(exit)"), style: .danger)
            }
        } catch {
            isArchiving = false
            workspaceStore.globalStatus = nil
            // The bridge logs a refusal itself, as a notice.
            if !CLIBridgeError.isCollectRefusal(error) {
                AppLogger.cli.error("collectThenGenerate failed: \(error, privacy: .private)")
            }
            workspaceStore.toast = Self.archiveFailureToast(error)
        }
    }

    /// A scheduled run holding the tick lock, or another collect running, is a refusal, shown
    /// as information.
    nonisolated static func archiveFailureToast(_ error: Error) -> Toast {
        WorkspaceStore.collectFailureToast(error, operation: L("Archive"))
    }

    // MARK: Export PNG

    @MainActor
    func exportChartPNG() async {
        isExporting = true
        defer { isExporting = false }

        // Built inside the English scope, so the takeaway is English like the rest of the image.
        let hero = Localization.english { heroModel }
        let pts = hero.points
        let m = metric

        let (label, subtitle) = Self.exportTitles(
            points: pts, label: { metricLabel(m) }, takeaway: { hero.takeawayText })
        let exportResult = DashboardChartExport.run(
            title: label,
            subtitle: subtitle,
            source: hero.figureSource(in: trendStore, demo: workspaceStore.demoMode),
            suggestedFilename: DashboardChartExport.filename(
                for: Localization.english { metricLabel(m) }, profile: workspaceStore.profile),
            percentFormat: percentFormat
        ) {
            Self.exportView(hero, axisLabel: label)
        }

        if case .failure(let error) = exportResult {
            workspaceStore.toast = Toast(message: error.userMessage, style: .danger)
        }
    }

    /// The chart the export draws: the hero's own points and story-level choices.
    static func exportView(_ hero: TrendsHeroModel, axisLabel: String) -> ChartExportView {
        ChartExportView(
            trendPoints: hero.points, metric: hero.metric, domain: hero.domain,
            axisLabel: axisLabel, definitionChanges: hero.definitionChanges,
            gapBreaks: hero.gapBreaks, alertLevels: hero.alertLevels,
            shadesAlerts: hero.shadesAlerts, labelsLineEnd: hero.labelsLineEnd)
    }

    /// The exported image's title and subtitle. The image is output, so both are English, as
    /// `DashboardChartExport.png` renders it; `label` and `takeaway` run inside that scope.
    static func exportTitles(
        points pts: [TrendPoint], label: () -> String, takeaway: () -> String?
    ) -> (title: String, subtitle: String?) {
        Localization.english {
            var subtitle: String?
            if let first = pts.first, let last = pts.last {
                subtitle = DashboardChartExport.snapshotRange(
                    first: first.date, last: last.date, count: pts.count)
            }

            // The image leads with the same takeaway the hero shows.
            if let takeaway = takeaway(), let range = subtitle {
                subtitle = "\(takeaway) \(range)"
            }
            return (label(), subtitle)
        }
    }

    // MARK: - Chart accessibility labels (WCAG 1.1.1 / 4.1.2)

    /// VoiceOver container label for the hero metric trend chart. `nonisolated`
    /// so unit tests can call it without inheriting View `@MainActor` isolation.
    nonisolated static func metricTrendChartLabel(_ displayLabel: String) -> String {
        L("\(displayLabel) trend over time")
    }

    /// VoiceOver container label for the comparison chart, naming the lines it draws.
    nonisolated static func comparisonChartLabel(_ names: [String]) -> String {
        L("Comparison of \(namesList(names))")
    }
}

#if DEBUG
// The exported chart is light by design; DashboardChartExport renders it on a light canvas.
#Preview("Trends: Exported chart") {
    let metric = TrendSeries.Metric.stability
    ChartExportView(
        trendPoints: TrendDemoSeries.points(for: metric, range: .w26, scope: .whole),
        metric: metric,
        domain: TrendDemoSeries.chartDomain(for: metric, range: .w26, scope: .whole),
        axisLabel: metric.displayLabel(
            benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30),
        definitionChanges: [], alertLevels: [], shadesAlerts: true, labelsLineEnd: true)
        .frame(width: 800, height: 340)
        .background(.white)
        .environment(\.colorScheme, .light)
}

// The longest name a workspace can give a figure (a configured benchmark, an EDR agent), cut
// at the label's cap instead of squeezing the line.
#Preview("Trends: Exported chart, long name") {
    let metric = TrendSeries.Metric.stability
    ChartExportView(
        trendPoints: TrendDemoSeries.points(for: metric, range: .w26, scope: .whole),
        metric: metric,
        domain: TrendDemoSeries.chartDomain(for: metric, range: .w26, scope: .whole),
        axisLabel: "Devices passing the Example Level 1 Workstation Benchmark, Rev. 4",
        definitionChanges: [], alertLevels: [], shadesAlerts: true, labelsLineEnd: true)
        .frame(width: 800, height: 340)
        .background(.white)
        .environment(\.colorScheme, .light)
}

/// A percent line whose newest value is `last`, in the export's own canvas: 0 and 100 sit on the
/// plot's edges, where the end label (a text as tall as its centre point is high) must not be
/// cut off.
@MainActor private func endLabelEdgePreview(last: Double) -> some View {
    let metric = TrendSeries.Metric.stability
    let dates = Array(TrendDemoSeries.dates.suffix(8))
    let values = Array(([62, 58, 71, 66, 80, 74, 69] as [Double]).prefix(dates.count - 1)) + [last]
    let points = TrendDemoSeries.points(dates: dates, values: values, range: .w26)
    let label = metric.displayLabel(
        benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30)
    return DashboardExportCanvas(
        title: label, subtitle: "Newest value \(Int(last))", footnote: nil, source: "demo data"
    ) {
        ChartExportView(
            trendPoints: points, metric: metric,
            domain: (dates.first ?? Date())...(dates.last ?? Date()), axisLabel: label,
            definitionChanges: [], alertLevels: [], shadesAlerts: true, labelsLineEnd: true)
    }
}

#Preview("Trends: Exported chart, newest value 100") { endLabelEdgePreview(last: 100) }
#Preview("Trends: Exported chart, newest value 50") { endLabelEdgePreview(last: 50) }
#Preview("Trends: Exported chart, newest value 0") { endLabelEdgePreview(last: 0) }

#Preview("Trends: Archive bars") {
    let metric = TrendSeries.Metric.stability
    let values = TrendDemoSeries.values(for: metric, scope: .whole)
    let top = max(values.max() ?? 1, 1)
    HStack(spacing: 4) {
        ForEach(Array(zip(TrendDemoSeries.dates, values).enumerated()), id: \.offset) { idx, pair in
            TrendsArchiveBar(date: pair.0, point: TrendPoint(date: pair.0, value: pair.1),
                             height: 4 + (pair.1 / top) * 36,
                             isLatest: idx == values.count - 1, unit: metric.unit)
        }
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 56)
    .padding()
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
