import SwiftUI
import Charts

extension TrendsView {
    // MARK: Comparison row (stacked bands + multi-line)

    /// `securityPostureCard` is a general comparison reference under every hero metric. The
    /// band metric's hero chart is the compliance band chart, so it has no second one here.
    var comparisonRow: some View {
        Group {
            if !workspaceStore.isSchoolWorkspace {
                securityPostureCard
            }
        }
    }

    private var securityPostureCard: some View {
        Card(padding: Theme.Metrics.cardPad) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        SectionHeader(title: L("Security Posture · Compared"))
                        Text(Self.namesList(drawnComparedLines.map(comparedName)))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    comparedLinesMenu
                }
                multilineComparisonChart
                if let gap = Self.noFiguresCaption(
                    comparedLines.filter { !drawnComparedLines.contains($0) }.map(comparedName)) {
                    Text(gap)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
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
                Text(Self.isOnNewestDay(last.date, of: newest)
                    ? Self.pointValueText(last, format: percentFormat, unit: metric.unit) : "—")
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
            .background(
                Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                    .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
            )
        }
        .menuStyle(.borderlessButton)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Figures in the comparison chart")
        .help(L("Choose up to \(ComparedChartSelection.limit) figures to compare"))
    }

    /// Names the chosen figures with no point in range, so the chart's three lines do not
    /// read as a missing fourth; nil when every chosen figure is drawn.
    nonisolated static func noFiguresCaption(_ names: [String]) -> String? {
        names.isEmpty ? nil : L("No figures in this range: \(namesList(names))")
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

    /// The tallest stack: the largest per-day sum across the band series.
    nonisolated static func stackTop(_ stackedSeries: [ChartSeries]) -> Double {
        var totals: [Date: Double] = [:]
        for series in stackedSeries {
            for point in series.points { totals[point.date, default: 0] += point.value }
        }
        return max(1, totals.values.max() ?? 0)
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
