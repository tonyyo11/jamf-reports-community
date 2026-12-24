import SwiftUI
import Charts

/// The two live controls the Trends tab adds to the hero chart; a read-only copy has none.
struct TrendsHeroActions {
    /// False in demo mode: the demo's summaries are not on disk.
    let opensSummariesFolder: Bool
    let openSummariesFolder: () -> Void
    /// The mSCP baselines to switch between; the picker shows with more than one.
    let baselineNames: [String]
    /// Every baseline, offered or not, which numbers the look-alike names.
    let configuredBaselineNames: [String]
    let selectedBaseline: String?
    let selectBaseline: (String) -> Void
}

/// The Trends hero: the figure, its change and story, and its chart, drawn from a model.
/// With `actions` nil there is no Open in Finder button and no baseline picker.
struct TrendsHeroChart: View {
    let model: TrendsHeroModel
    @Binding var selection: Date?
    let actions: TrendsHeroActions?
    @Environment(\.colorSchemeContrast) private var contrast
    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .largeTitle) private var heroMetricSize: CGFloat = 44

    private var metric: TrendSeries.Metric { model.metric }

    var body: some View {
        let selectedPoint = model.nearestPoint(to: selection)
        return Card(padding: 22) {
            VStack(alignment: .leading, spacing: 16) {
                // The count line is a sibling of the header, not inside it, so its width never
                // changes which arrangement the header's ViewThatFits picks.
                VStack(alignment: .leading, spacing: 4) {
                    header(selected: selectedPoint)
                    countLine(selected: selectedPoint)
                }

                if metric == .mscpBandTrend, let actions, actions.baselineNames.count > 1 {
                    HStack {
                        Spacer()
                        Self.mscpBaselinePicker(
                            names: actions.baselineNames,
                            numberedFrom: actions.configuredBaselineNames,
                            selected: actions.selectedBaseline,
                            select: actions.selectBaseline)
                    }
                }

                if let takeawayText = model.takeawayText {
                    Text(takeawayText)
                        .font(.callout)
                        .foregroundStyle(Theme.Colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let facts = model.facts
                if !facts.isEmpty {
                    TrendStoryFactsRow(facts: facts)
                }

                if let note = model.definitionCaption {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }

                chart(selected: selectedPoint)

                if !model.salvageMarkers.isEmpty {
                    Text("⚠ marked days recovered from truncated snapshots — counts may be low")
                        .font(.caption2)
                        .foregroundStyle(Theme.Colors.warn)
                }

                Divider().background(Theme.Colors.hairline)

                footer
            }
        }
    }

    // MARK: Header

    private func header(selected selectedPoint: TrendPoint?) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Kicker(text: model.label)
                // The range pill drops under the number only when the one-line row
                // does not fit, so the wide layout is unchanged.
                ViewThatFits(in: .horizontal) {
                    heroValueRow(showsRange: true, selected: selectedPoint)
                    VStack(alignment: .leading, spacing: 6) {
                        heroValueRow(showsRange: false, selected: selectedPoint)
                        // Hidden, not removed, on hover so the chart below stays put.
                        Pill(text: model.rangeBadgeText, tone: .muted)
                            .opacity(selectedPoint == nil ? 1 : 0)
                            .accessibilityHidden(selectedPoint != nil)
                    }
                }
            }
            // Without this the outer row offers the left block half its width, and the
            // number is the only child in it that can give ground.
            .layoutPriority(1)
            Spacer()
            // At annotated the facts row gives the high, low and average with dates.
            if model.highlights == nil {
                stats
            }
        }
    }

    private var stats: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Kicker(text: L("Min · Max · Avg"), isHeading: false)
            // Over the days measured as the newest day was, as the takeaway reads.
            let run = model.statsRun
            let stats = model.statsReadout
            HStack(spacing: 14) {
                Text(stats?.min ?? "—")
                Text(stats?.max ?? "—")
                Text(stats?.avg ?? "—")
            }
            .font(Theme.Fonts.mono(12))
            .foregroundStyle(Theme.Colors.fg2)
            if run.count < model.points.count, let first = run.first {
                Text("since \(first.date.formatted(.dateTime.month(.abbreviated).day()))")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
        .fixedSize()
    }

    /// The devices behind a share, under the value row, on the newest day and on a hovered
    /// point. A share figure always keeps the line's height (hidden text when the shown point
    /// has no counts) so hovering an older point cannot push the chart down.
    @ViewBuilder
    private func countLine(selected: TrendPoint?) -> some View {
        let readout = model.readout(for: selected)
        if readout.reservesCountLine {
            Text(readout.countLine ?? " ")
                .font(.caption)
                .foregroundStyle(Theme.Text.secondary)
                .lineLimit(1)
                .opacity(readout.countLine == nil ? 0 : 1)
                .accessibilityHidden(readout.countLine == nil)
        }
    }

    /// The delta, plus the range pill when asked.
    @ViewBuilder
    private func heroIdleDetail(showsRange: Bool) -> some View {
        // With no points there is no change to report; the range pill says "No snapshots".
        if !model.points.isEmpty, model.currentValue == nil {
            Text("Not in the newest summary")
                .font(Theme.Fonts.mono(14, weight: .semibold))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .lineLimit(1)
        } else if !model.points.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: model.change?.symbol ?? "minus")
                    .font(.system(size: 11, weight: .bold))
                Text(model.changeText)
                    .lineLimit(1)
            }
            .font(Theme.Fonts.mono(14, weight: .semibold))
            .foregroundStyle(
                Self.verdictColor(model.change?.verdict ?? .neutral, contrast: contrast))
            .fixedSize(horizontal: true, vertical: false)
        }
        if showsRange {
            Pill(text: model.rangeBadgeText, tone: .muted)
        }
    }

    /// Number plus the delta (idle) or hovered date; the range pill joins only when asked.
    private func heroValueRow(showsRange: Bool, selected: TrendPoint?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(model.readout(for: selected).number)
                .font(Theme.Fonts.serif(heroMetricSize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: model.delta < 0))
                .motionSafeAnimation(.snappy(duration: 0.35), value: model.displayValue(selected))
                .fixedSize()

            if selected == nil {
                heroIdleDetail(showsRange: showsRange)
            } else {
                // The hidden idle detail keeps the row as wide as it is idle, so hovering
                // cannot make ViewThatFits pick the other arrangement and move the chart.
                ZStack(alignment: .leadingFirstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        heroIdleDetail(showsRange: showsRange)
                    }
                    .hidden()
                    if let when = model.displayDate(selected) {
                        Text("at \(when)")
                            .font(Theme.Fonts.mono(14, weight: .semibold))
                            .foregroundStyle(Theme.Colors.goldBright)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: Chart

    /// Swift Charts line + area mark OR stacked area for mSCP bands
    @ViewBuilder
    private func chart(selected selectedPoint: TrendPoint?) -> some View {
        let label = model.label
        if let domain = model.domain {
            Chart {
                if metric == .mscpBandTrend {
                    bandMarks
                } else {
                    lineMarks(label: label)
                }
                // Selection indicator (single-series metrics only —
                // .mscpBandTrend renders multiple series and has no one
                // "the" value to highlight)
                if metric != .mscpBandTrend {
                    selectionMarks(selected: selectedPoint, label: label)
                }
            }
            // Inset so the first and last point markers clear the y-axis labels and the
            // plot edge; the band chart has no markers and fills the full width.
            .chartXScale(
                domain: domain,
                range: metric == .mscpBandTrend
                    ? .plotDimension(padding: 0)
                    : .plotDimension(startPadding: 10, endPadding: model.plotEndPadding)
            )
            .chartYScale(domain: model.plotDomain)
            .chartXSelection(value: $selection)
            .chartXAxis {
                Self.trendXAxisMarks(for: model.range, domain: domain, contrast: contrast)
            }
            .chartYAxis {
                if metric.unit == "%" {
                    AxisMarks(position: .leading, values: model.percentTicks) {
                        AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                        AxisValueLabel().font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                } else {
                    AxisMarks(position: .leading, values: model.countTicks) {
                        AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                        AxisValueLabel().font(.caption.monospaced())
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                }
            }
            .chartForegroundStyleScale(
                domain: model.bandScale.labels,
                range: model.bandScale.colors
            )
            .chartLegend(model.legendVisibility)
            .overlay {
                if metric == .mscpBandTrend {
                    if model.bandSeries.isEmpty {
                        EmptyStateView(
                            systemImage: "chart.bar.doc.horizontal",
                            title: L("Compliance band history unavailable"),
                            message: L("No ea-results snapshots or summary band data found. Run a collect to populate.")
                        )
                    }
                } else if model.points.isEmpty {
                    Text("No snapshot in this range records \(label).")
                        .font(.callout)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            .frame(height: 260)
            .motionSafeAnimation(.snappy(duration: 0.35), value: metric)
            .accessibilityLabel(TrendsView.metricTrendChartLabel(label))
            .accessibilityChartDescriptor(TrendsHeroDescriptor(model: model))
        } else {
            ProgressView().frame(height: 260)
                .accessibilityLabel("Loading trend chart")
        }
    }

    /// Stacked area chart for mSCP compliance bands.
    /// Series identity (`by:`) is what makes Charts stack correctly —
    /// a constant foregroundStyle collapses every band into one mass.
    @ChartContentBuilder
    private var bandMarks: some ChartContent {
        ForEach(model.bandSeries, id: \.label) { series in
            ForEach(Array(series.points.enumerated()), id: \.offset) { _, point in
                AreaMark(
                    x: .value("Date", point.date),
                    y: .value("Count", point.value),
                    stacking: .standard
                )
                .foregroundStyle(by: .value("Band", series.label))
                .interpolationMethod(.linear)
                .accessibilityLabel(Int(point.value) == 1 ? L("\(series.label): 1 device")
                    : L("\(series.label): \(Int(point.value)) devices"))
            }
        }
        ForEach(model.salvageMarkers, id: \.date) { marker in
            PointMark(x: .value("Date", marker.date), y: .value("Count", marker.stackTop))
                .symbolSize(0)
                .annotation(position: .top, spacing: 2) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.Colors.warn)
                }
                .accessibilityLabel("Partial data (salvaged snapshot)")
                .accessibilityValue(marker.date.formatted(date: .abbreviated, time: .omitted))
        }
    }

    /// Standard line + area chart for other metrics
    @ChartContentBuilder
    private func lineMarks(label: String) -> some ChartContent {
        // The area starts at the axis floor, not 0: Charts does not clip marks
        // to the plot, so a floor above 0 let the fill run down over the card.
        let areaFloor = model.yDomain.lowerBound
        // Each segment is its own series, so a gap in the history breaks the
        // line instead of a curve being drawn through weeks with no data.
        let segments = model.segments
        let colour = Color(hex: metric.colorHex)
        TrendStoryMarks(
            points: model.points, segments: segments, changes: model.definitionChanges,
            labelled: model.labelledChanges,
            alertLevels: model.alertLevels, unit: metric.unit,
            shadesAlerts: model.shadesAlerts, label: label,
            ruleColour: Theme.Colors.fg2,
            textColour: Theme.Text.tertiary(contrast))
        highlightMarks(label: label)
        ForEach(Array(model.points.enumerated()), id: \.offset) { idx, point in
            let segment = segments[safe: idx] ?? 0
            // A fill down to a fitted floor would read as a share of the
            // whole, so only an axis from zero is filled.
            if areaFloor == 0 {
            AreaMark(x: .value("Date", point.date),
                     yStart: .value(label, areaFloor),
                     yEnd: .value(label, point.value),
                     series: .value("Segment", segment))
                .foregroundStyle(LinearGradient(
                    colors: [colour.opacity(0.14), colour.opacity(0.0)],
                    startPoint: .top, endPoint: .bottom
                ))
                .interpolationMethod(.linear)
            }
            LineMark(x: .value("Date", point.date),
                     y: .value(label, point.value),
                     series: .value("Segment", segment))
                .foregroundStyle(colour)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.linear)
                // Always-visible dots; a one-day segment has no line
                // but keeps its dot.
                .filledSymbol(.circle, color: colour, area: 36)
        }
        if model.labelsLineEnd, let newest = model.points.last {
            TrendLineEndLabel(date: newest.date, value: newest.value, text: label,
                              colour: colour)
        }
    }

    @ChartContentBuilder
    private func selectionMarks(
        selected selectedPoint: TrendPoint?, label: String
    ) -> some ChartContent {
        let colour = Color(hex: metric.colorHex)
        if let selectedPoint {
            RuleMark(x: .value("Selected", selectedPoint.date))
                .foregroundStyle(Theme.Colors.hairlineStrong)
                .offset(y: -10)
                .zIndex(-1)

            PointMark(x: .value("Selected", selectedPoint.date),
                      y: .value(label, selectedPoint.value))
                .foregroundStyle(colour)
                .symbolSize(100)
                .annotation(position: .top, spacing: 8) {
                    Text(model.readout(for: selectedPoint).number)
                        .font(Theme.Fonts.mono(12, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.Colors.winBG2)
                        .clipShape(.rect(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(colour, lineWidth: 1))
                }
        } else if let lastPoint = model.points.last {
            PointMark(x: .value("Date", lastPoint.date),
                      y: .value(label, lastPoint.value))
                .foregroundStyle(colour)
                .symbolSize(60)
        }
    }

    /// Shapes only: the words are in the facts row above the chart (`model.facts`), where they
    /// cannot collide on a flat line. Each shape matches its fact's swatch.
    @ChartContentBuilder
    private func highlightMarks(label: String) -> some ChartContent {
        if let highlights = model.highlights {
            // The line's own colour would hide them on its dots.
            let colour = Theme.Colors.fg
            PointMark(
                x: .value("Date", highlights.high.date), y: .value(label, highlights.high.value))
                .symbol(.triangle).symbolSize(110).foregroundStyle(colour)
                .accessibilityLabel(L("High"))
            PointMark(
                x: .value("Date", highlights.low.date), y: .value(label, highlights.low.value))
                .symbol(.square).symbolSize(90).foregroundStyle(colour)
                .accessibilityLabel(L("Low"))
            // A move, so the stretch of line it ran along, not a point that could cover the high.
            if let change = highlights.largestChange {
                ForEach([change.from, change.to], id: \.date) { point in
                    LineMark(x: .value("Date", point.date), y: .value(label, point.value),
                             series: .value("Segment", 90_000))
                        .foregroundStyle(colour.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 7, lineCap: .round))
                        .accessibilityLabel(L("Largest change"))
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Rectangle().fill(Color(hex: metric.colorHex)).frame(width: 14, height: 2)
                Text(TrendsView.snapshotCadenceLabel(model.dates)).font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            HStack(spacing: 6) {
                Image(systemName: "info.circle").font(.system(size: 11))
                Text("\(TrendsView.summariesInRange(model.points.count))").font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            Spacer()
            if let actions {
                PNPButton(title: L("Open in Finder"), icon: "folder", style: .ghost, size: .sm) {
                    actions.openSummariesFolder()
                }
                .disabled(!actions.opensSummariesFolder)
                .help(!actions.opensSummariesFolder
                      ? TrendsView.demoSummariesFolderHelp
                      : L("Open the summaries directory where archived summary.json snapshots live."))
            }
        }
    }

    // MARK: Shared with the Trends tab

    static func verdictColor(
        _ verdict: TrendChange.Verdict, contrast: ColorSchemeContrast
    ) -> Color {
        switch verdict {
        case .better: Theme.Colors.ok
        case .worse: Theme.Colors.danger
        case .neutral: Theme.Text.tertiary(contrast)
        }
    }

    /// Shared X-axis marks for all three trend charts. `TrendAxis` picks the step and format and
    /// lists the dates: the domain's first and last date, each anchored to its own edge so
    /// neither is cut at the plot's side, and the interior steps between them.
    @AxisContentBuilder
    static func trendXAxisMarks(
        for range: TrendRange, domain: ClosedRange<Date>, contrast: ColorSchemeContrast
    ) -> some AxisContent {
        let style = TrendAxis.labelStyle(for: range, in: domain)
        AxisMarks(values: TrendAxis.labelledTicks(
            in: domain, step: style.step, format: style.format)) { value in
            let date = value.as(Date.self)
            let isFirst = date == domain.lowerBound && domain.lowerBound < domain.upperBound
            let isLast = date == domain.upperBound && domain.lowerBound < domain.upperBound
            // WCAG 1.4.4: .caption.monospaced() is a Dynamic Type style; scales with text size.
            AxisValueLabel(
                format: style.format,
                anchor: isFirst ? .topLeading : isLast ? .topTrailing : .top
            )
            .font(.caption.monospaced())
            .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    /// Compact baseline switcher — visible only when multiple mSCP/STIG
    /// baselines are present. Styled to match the sm/ghost buttons in the Trends tab.
    static func mscpBaselinePicker(
        names: [String], numberedFrom: [String], selected: String?,
        select: @escaping (String) -> Void
    ) -> some View {
        let labels = MetricLabelInputs.agentLabels(agentNames: numberedFrom)
        func label(_ name: String) -> String { labels[name] ?? ConfigSchema.displayText(name) }
        return Menu {
            ForEach(names, id: \.self) { name in
                Button {
                    select(name)
                } label: {
                    if name == selected {
                        Label(label(name), systemImage: "checkmark")
                    } else {
                        Text(label(name))
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.indent").font(.system(size: 10, weight: .semibold))
                Text(selected.map(label) ?? L("Baseline"))
                    .font(.callout.weight(.medium))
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
        .accessibilityLabel("mSCP baseline")
        .accessibilityValue(selected.map(label) ?? L("None selected"))
        .help("Switch which compliance baseline this chart shows")
    }
}

/// The hero's VoiceOver chart: one line for a single-value metric; for the band metric one
/// series per band, a salvaged day's date marked as partial data as the chart marks it.
struct TrendsHeroDescriptor: AXChartDescriptorRepresentable {
    let model: TrendsHeroModel

    func makeChartDescriptor() -> AXChartDescriptor {
        guard model.metric == .mscpBandTrend else {
            return TrendLineChartDescriptor(
                title: L("\(model.label) Trend"), seriesName: model.label,
                dates: model.dates, values: model.points.map(\.printedValue),
                unit: model.metric.unit,
                percentFormat: model.percentFormat
            ).makeChartDescriptor()
        }
        return Self.bands(
            title: L("\(model.label) Trend"), series: model.bandSeries,
            salvaged: Set(model.salvageMarkers.map(\.date))
        ).makeChartDescriptor()
    }

    static func bands(
        title: String, series: [ChartSeries], salvaged: Set<Date>
    ) -> StackedBarChartDescriptor {
        func dayLabel(_ date: Date) -> String {
            let day = SummaryJSONParser.dateFormatter.string(from: date)
            return salvaged.contains(date) ? L("\(day) (partial data)") : day
        }
        return StackedBarChartDescriptor(
            title: title,
            dateLabels: (series.first?.points ?? []).map { dayLabel($0.date) },
            bands: series.map { band in
                StackedBarChartDescriptor.Band(
                    name: band.label, dateLabels: band.points.map { dayLabel($0.date) },
                    values: band.points.map { Int($0.value.rounded()) })
            })
    }
}

#if DEBUG
/// The three Security Score step notes (the checked-in definition in each direction, and a
/// changed factor list) drawn as the hero card draws its caption, at the minimum page width. The
/// demo chart carries no note (`definitionCaption` leaves the score's out in demo mode), so this
/// builds them from two scored days each.
@MainActor
func trendsStepNotesPreview() -> some View {
    func day(_ date: String, _ basis: String) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli",
            securityScore: 85, securityScoreBasis: basis)
    }
    let before = "filevault=15,sip=10,checked_in=5"
    let after = "filevault=15,sip=10,checked_in@2=5"
    let more = "filevault=15,sip=10,gatekeeper=5,checked_in@2=5"
    let notes = [
        [day("2026-12-01", before), day("2026-12-02", after)],
        [day("2026-12-01", after), day("2026-12-02", before)],
        [day("2026-12-01", after), day("2026-12-02", more)],
    ].compactMap { TrendStore.securityScoreDefinitionNote(in: $0, edrAgentName: nil) }
    return VStack(alignment: .leading, spacing: 16) {
        ForEach(notes, id: \.self) { note in
            Text(note)
                .font(.footnote)
                .foregroundStyle(Theme.Text.tertiary(.standard))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    .padding(.horizontal, Theme.Metrics.pagePadH)
    .padding(.vertical, 16)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth, alignment: .leading)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Trends: Security Score step notes") { trendsStepNotesPreview() }
#endif
