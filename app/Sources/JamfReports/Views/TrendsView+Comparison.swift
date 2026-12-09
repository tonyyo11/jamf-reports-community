import SwiftUI
import Charts

extension TrendsView {
    // MARK: Comparison row (stacked bands + multi-line)

    /// `complianceBandCard` (and its "Pass (0) · Low (1–10) · …" band legend)
    /// only makes sense while the mSCP band metric is the hero selection —
    /// showing it under Stability Index or Active Devices reads as a leftover
    /// legend for an unrelated chart. `securityPostureCard` is a general
    /// comparison reference and stays visible regardless of hero selection.
    var comparisonRow: some View {
        Group {
            if metric == .mscpBandTrend {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Theme.Metrics.sectionColumnGap) {
                        complianceBandCard
                        securityPostureCard
                    }
                    VStack(spacing: 16) {
                        complianceBandCard
                        securityPostureCard
                    }
                }
            } else if !workspaceStore.isSchoolWorkspace {
                securityPostureCard
            }
        }
    }

    private var complianceBandCard: some View {
        Card(padding: Theme.Metrics.cardPad) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Compliance Distribution Over Time"))
                        Text(complianceBandCardSubtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    if !workspaceStore.demoMode, trendStore.mscpBaselineNames.count > 1 {
                        mscpBaselinePicker
                    }
                }
                if workspaceStore.demoMode {
                    stackedBandsChart
                    complianceBandLegend
                } else if trendStore.hasMSCPBandHistory {
                    liveBandsChart
                    liveBandsLegend
                    if !trendStore.salvagedBandDates.isEmpty {
                        salvagedDataCaption
                    }
                } else {
                    complianceBandUnavailable
                }
            }
        }
    }

    /// Subtitle tracks the selected baseline once more than one exists. The
    /// demo has one; a tenant's baseline names the store still holds must not
    /// reach a demo screen.
    private var complianceBandCardSubtitle: String {
        guard !workspaceStore.demoMode,
              let name = trendStore.primaryMSCPBaseline,
              trendStore.mscpBaselineNames.count > 1 else {
            return L("Devices grouped by failed-rule count, weekly")
        }
        return L("\(name) · devices grouped by failed-rule count, weekly")
    }

    /// Compact baseline switcher — visible only when multiple mSCP/STIG
    /// baselines are present. Styled to match the sm/ghost buttons in this file.
    var mscpBaselinePicker: some View {
        Menu {
            ForEach(trendStore.mscpBaselineNames, id: \.self) { name in
                Button {
                    trendStore.selectMSCPBaseline(name)
                } label: {
                    if name == trendStore.primaryMSCPBaseline {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.indent").font(.system(size: 10, weight: .semibold))
                Text(trendStore.primaryMSCPBaseline ?? L("Baseline"))
                    .font(.callout.weight(.medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .foregroundStyle(Theme.Colors.fg2)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("mSCP baseline")
        .accessibilityValue(trendStore.primaryMSCPBaseline ?? L("None selected"))
        .help("Switch which compliance baseline this chart shows")
    }

    private var securityPostureCard: some View {
        Card(padding: Theme.Metrics.cardPad) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Security Posture · Compared"))
                        Text(Self.namesList(comparedLines.map(comparedName)))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    comparedLinesMenu
                }
                multilineComparisonChart
                FlowLayout(spacing: 14) {
                    ForEach(Array(drawnComparedLines.enumerated()), id: \.element) { index, metric in
                        comparedLegendItem(metric, position: index)
                    }
                }
            }
        }
    }

    // MARK: Compared chart lines

    /// The percentage metrics this workspace's Trends offers, for the Compared chart's menu.
    private var comparedChoices: [TrendSeries.Metric] {
        availableMetrics.filter { $0.unit == "%" }
    }

    private var comparedLines: [TrendSeries.Metric] {
        ComparedChartSelection.lines(stored: comparedStored, offered: comparedChoices)
    }

    /// The chosen lines that have a point in range; one with none is left out, never drawn at 0.
    var drawnComparedLines: [TrendSeries.Metric] {
        comparedLines.filter { !points(for: $0).isEmpty }
    }

    func comparedName(_ metric: TrendSeries.Metric) -> String {
        metric == .compliance ? complianceSeriesName : metricLabel(metric)
    }

    /// Each line's colour and point shape go by its place in the chosen list, so any four
    /// lines differ by both.
    func comparedColor(position: Int) -> Color {
        let slot = ComparedChartSelection.slots[position % ComparedChartSelection.slots.count]
        return Color(hex: ChartPalette.hex(slot: slot, scheme: .dark))
    }

    /// Whether `date` falls on the same day as the newest of `dates`.
    nonisolated static func isOnNewestDay(_ date: Date, of dates: [Date]) -> Bool {
        guard let newest = dates.max() else { return true }
        return Calendar.current.isDate(date, inSameDayAs: newest)
    }

    static let comparedSymbols: [BasicChartSymbolShape] = [.circle, .square, .triangle, .diamond]
    private static let comparedSymbolNames = ["circle.fill", "square.fill", "triangle.fill", "diamond.fill"]

    private func comparedLegendItem(_ metric: TrendSeries.Metric, position: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: Self.comparedSymbolNames[position % Self.comparedSymbolNames.count])
                .font(.system(size: 8))
                .foregroundStyle(comparedColor(position: position))
                .accessibilityHidden(true)
            Text(comparedName(metric)).font(.caption).foregroundStyle(Theme.Colors.fg2)
            // The latest figure, so lines drawn on top of each other still read apart; a line
            // that stopped before the chart's newest day has none, never its old figure.
            if let last = points(for: metric).last {
                let newest = comparedLines.compactMap { points(for: $0).last?.date }
                Text(Self.isOnNewestDay(last.date, of: newest) ? percentFormat.text(last.value) : "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private var comparedLinesMenu: some View {
        let lines = comparedLines
        return Menu {
            ForEach(comparedChoices) { metric in
                let chosen = lines.contains(metric)
                Button {
                    comparedStored = ComparedChartSelection.serialize(
                        ComparedChartSelection.toggling(metric, in: lines))
                } label: {
                    if chosen { Label(comparedName(metric), systemImage: "checkmark") }
                    else { Text(comparedName(metric)) }
                }
                .disabled(chosen ? lines.count == 1 : lines.count >= ComparedChartSelection.limit)
            }
            Divider()
            Button(L("Use the default figures")) { comparedStored = "" }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line").font(.system(size: 10, weight: .semibold))
                Text("Figures").font(.callout.weight(.medium))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .foregroundStyle(Theme.Colors.fg2)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Figures in the comparison chart")
        .help(L("Choose up to \(ComparedChartSelection.limit) figures to compare"))
    }

    /// A list of names as the reader's language joins them ("A, B and C").
    nonisolated static func namesList(_ names: [String]) -> String {
        ListFormatter.localizedString(byJoining: names)
    }

    /// `points` split where `changes` start a new definition, so no line joins two of them.
    nonisolated static func segments(_ points: [TrendPoint], at changes: [Date]) -> [[TrendPoint]] {
        var segments: [[TrendPoint]] = [[]]
        var pending = changes.sorted()
        for point in points.sorted(by: { $0.date < $1.date }) {
            if let next = pending.first, point.date >= next, !(segments.last?.isEmpty ?? true) {
                segments.append([])
            }
            pending.removeAll { point.date >= $0 }
            segments[segments.count - 1].append(point)
        }
        return segments.filter { !$0.isEmpty }
    }

    private var complianceBandLegend: some View {
        HStack(spacing: 14) {
            ForEach(DemoData.complianceBands) { band in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(hex: band.colorHex))
                        .frame(width: 10, height: 10)
                    Text(band.label).font(.caption).foregroundStyle(Theme.Colors.fg2)
                    Text(band.range).font(Theme.Fonts.mono(10.5)).foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
        }
    }

    private var complianceBandUnavailable: some View {
        Card(padding: Theme.Metrics.placeholderCardPad) {
            EmptyStateView(
                systemImage: "chart.bar.doc.horizontal",
                title: L("Compliance band history unavailable"),
                message: L("No ea-results snapshots or summary band data found. Run a collect to populate.")
            )
        }
    }

    /// Salvaged-day markers for `liveBandsChart` — a small triangle above the
    /// stack at each date recovered from a truncated ea-results file, so a
    /// partial-fleet day is never mistaken for real fleet change. Y-position is
    /// the summed stack height (banded total) at that date, from `stackedSeries`
    /// so it never falls out of sync with what's actually plotted.
    private func salvageMarkers(stackedSeries: [ChartSeries]) -> [(date: Date, stackTop: Double)] {
        let salvaged = trendStore.salvagedBandDates
        guard !salvaged.isEmpty else { return [] }
        var totals: [Date: Double] = [:]
        for series in stackedSeries {
            for point in series.points where salvaged.contains(point.date) {
                totals[point.date, default: 0] += point.value
            }
        }
        return totals.map { (date: $0.key, stackTop: $0.value) }
    }

    /// Live stacked-area chart built from `trendStore.mscpStackedSeries()`.
    /// Mirrors the hero chart's mSCP band rendering (AreaMark, stacking: .standard).
    var liveBandsChart: some View {
        Group {
            if let domain = trendStore.bandChartDomain {
                let stackedSeries = trendStore.mscpStackedSeries()
                Chart {
                    ForEach(stackedSeries, id: \.label) { series in
                        ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
                            AreaMark(
                                x: .value("Date", point.date),
                                y: .value("Count", point.value),
                                stacking: .standard
                            )
                            .foregroundStyle(by: .value("Band", series.label))
                            .interpolationMethod(.linear)
                            .accessibilityLabel("\(series.label): \(Int(point.value)) devices")
                        }
                    }
                    ForEach(salvageMarkers(stackedSeries: stackedSeries), id: \.date) { marker in
                        PointMark(
                            x: .value("Date", marker.date),
                            y: .value("Count", marker.stackTop)
                        )
                        .symbolSize(0)
                        .annotation(position: .top, spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.Colors.warn)
                                .accessibilityLabel("Partial data (salvaged snapshot)")
                        }
                    }
                }
                .chartXScale(domain: domain)
                .chartXAxis { trendXAxisMarks(for: range) }
                .chartYAxis {
                    AxisMarks(position: .leading) {
                        AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                        AxisValueLabel().font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
                .chartForegroundStyleScale(
                    domain: mscpBandChartScale.labels,
                    range: mscpBandChartScale.colors
                )
                // liveBandsLegend below renders the manual legend for this chart.
                .chartLegend(.hidden)
                .frame(height: 200)
                .accessibilityLabel(Self.complianceTrendChartLabel)
            } else {
                complianceBandUnavailable
            }
        }
    }

    /// Label/color arrays for `.chartForegroundStyleScale`, derived once from
    /// the selected baseline's series so both band charts share one mapping.
    /// Falls back to a single neutral entry when no series exist yet (Charts
    /// requires a non-empty domain/range even before data loads).
    var mscpBandChartScale: (labels: [String], colors: [Color]) {
        let series = mscpStackedSeries
        guard !series.isEmpty else { return ([L("Band")], [Theme.Colors.fg2]) }
        return (series.map(\.label), series.map { Color(cgColor: $0.color) })
    }

    /// The markers that carry a label: markers within a fifth of the shown range of the last
    /// labelled one share its label, about the label's width at the narrowest page.
    nonisolated static func labelledDefinitionChanges(
        _ changes: [Date], domain: ClosedRange<Date>?
    ) -> Set<Int> {
        guard let domain, domain.upperBound > domain.lowerBound else {
            return changes.isEmpty ? [] : [0]
        }
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        return ChartRenderer.labelledMarkers(
            changes.map { CGFloat($0.timeIntervalSince(domain.lowerBound) / span) },
            labelWidth: 0.2)
    }
}

// The compliance band card and the Compared lines draw only with the band metric as the hero.
#if DEBUG
#Preview("Trends: Compliance bands") { trendsPreview(.mscpBandTrend) }
#endif
