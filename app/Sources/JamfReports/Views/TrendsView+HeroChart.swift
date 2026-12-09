import SwiftUI
import Charts

extension TrendsView {
    // MARK: Hero chart

    /// The delta, plus the range pill when asked.
    @ViewBuilder
    private func heroIdleDetail(showsRange: Bool) -> some View {
        // With no points there is no change to report; the range pill says "No snapshots".
        if !values.isEmpty, currentValue == nil {
            Text("Not in the newest summary")
                .font(Theme.Fonts.mono(14, weight: .semibold))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .lineLimit(1)
        } else if !values.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: heroChange?.symbol ?? "minus")
                    .font(.system(size: 11, weight: .bold))
                Text(heroChangeText)
                    .lineLimit(1)
            }
            .font(Theme.Fonts.mono(14, weight: .semibold))
            .foregroundStyle(verdictColor(heroChange?.verdict ?? .neutral))
            .fixedSize(horizontal: true, vertical: false)
        }
        if showsRange {
            Pill(text: rangeBadgeText, tone: .muted)
        }
    }

    /// Number plus the delta (idle) or hovered date; the range pill joins only when asked.
    private func heroValueRow(showsRange: Bool, selected: TrendPoint?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Self.metricValueText(displayVal(selected), unit: metric.unit))
                .font(Theme.Fonts.serif(heroMetricSize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: delta < 0))
                .motionSafeAnimation(.snappy(duration: 0.35), value: displayVal(selected))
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
                    Text("at \(displayDate(selected))")
                        .font(Theme.Fonts.mono(14, weight: .semibold))
                        .foregroundStyle(Theme.Colors.goldBright)
                        .lineLimit(1)
                }
            }
        }
    }

    func heroChart(selection: Binding<Date?>) -> some View {
        let selectedPoint = nearestPoint(to: selection.wrappedValue)
        // Once, not per point: the chart below builds its marks for every day in range.
        let label = metricLabel(metric)
        return Card(padding: 22) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Kicker(text: label)
                        // The range pill drops under the number only when the one-line row
                        // does not fit, so the wide layout is unchanged.
                        ViewThatFits(in: .horizontal) {
                            heroValueRow(showsRange: true, selected: selectedPoint)
                            VStack(alignment: .leading, spacing: 6) {
                                heroValueRow(showsRange: false, selected: selectedPoint)
                                // Hidden, not removed, on hover so the chart below stays put.
                                Pill(text: rangeBadgeText, tone: .muted)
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
                    if storyHighlights == nil {
                    VStack(alignment: .trailing, spacing: 6) {
                        Kicker(text: L("Min · Max · Avg"))
                        // Over the days measured as the newest day was, as the takeaway reads.
                        let run = statsRun
                        let stats = Self.valueStats(run.map(\.value))
                        HStack(spacing: 14) {
                            Text(Self.metricValueText(stats?.min, unit: metric.unit))
                            Text(Self.metricValueText(stats?.max, unit: metric.unit))
                            Text(Self.metricValueText(stats?.avg, unit: metric.unit))
                        }
                        .font(Theme.Fonts.mono(12))
                        .foregroundStyle(Theme.Colors.fg2)
                        if run.count < trendPoints.count, let first = run.first {
                            Text("since \(first.date.formatted(.dateTime.month(.abbreviated).day()))")
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                    .fixedSize()
                    }
                }

                if metric == .mscpBandTrend, !workspaceStore.demoMode, trendStore.mscpBaselineNames.count > 1 {
                    HStack {
                        Spacer()
                        mscpBaselinePicker
                    }
                }

                if let takeawayText {
                    Text(takeawayText)
                        .font(.callout)
                        .foregroundStyle(Theme.Colors.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let facts = storyFacts
                if !facts.isEmpty {
                    TrendStoryFactsRow(facts: facts)
                }

                scoreDefinitionCaption

                // Swift Charts line + area mark OR stacked area for mSCP bands
                if let domain = chartDomain {
                    Chart {
                        if metric == .mscpBandTrend {
                            // Stacked area chart for mSCP compliance bands.
                            // Series identity (`by:`) is what makes Charts stack correctly —
                            // a constant foregroundStyle collapses every band into one mass.
                            let stackedSeries = mscpStackedSeries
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
                        } else {
                            // Standard line + area chart for other metrics
                            // The area starts at the axis floor, not 0: Charts does not clip marks
                            // to the plot, so a floor above 0 let the fill run down over the card.
                            let areaFloor = chartYDomain.lowerBound
                            // Each segment is its own series, so a gap in the history breaks the
                            // line instead of a curve being drawn through weeks with no data.
                            let changes = definitionChanges
                            let segments = Self.lineSegmentIndices(trendPoints.map(\.date),
                                                                   breaks: changes)
                            TrendStoryMarks(
                                points: trendPoints, segments: segments, changes: changes,
                                labelled: Self.labelledDefinitionChanges(
                                    changes, domain: chartDomain),
                                alertLevels: alertLevels, unit: metric.unit,
                                shadesAlerts: workspaceStore.chartStory.tellsTakeaway, label: label,
                                ruleColour: Theme.Colors.fg2,
                                textColour: Theme.Text.tertiary(contrast))
                            highlightMarks(label: label)
                            ForEach(Array(trendPoints.enumerated()), id: \.offset) { idx, point in
                                let segment = segments[safe: idx] ?? 0
                                // A fill down to a fitted floor would read as a share of the
                                // whole, so only an axis from zero is filled.
                                if areaFloor == 0 {
                                AreaMark(x: .value("Date", point.date),
                                         yStart: .value(label, areaFloor),
                                         yEnd: .value(label, point.value),
                                         series: .value("Segment", segment))
                                    .foregroundStyle(LinearGradient(
                                        colors: [Color(hex: metric.colorHex).opacity(0.14),
                                                 Color(hex: metric.colorHex).opacity(0.0)],
                                        startPoint: .top, endPoint: .bottom
                                    ))
                                    .interpolationMethod(.linear)
                                }
                                LineMark(x: .value("Date", point.date),
                                         y: .value(label, point.value),
                                         series: .value("Segment", segment))
                                    .foregroundStyle(Color(hex: metric.colorHex))
                                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                    .interpolationMethod(.linear)
                                    // Always-visible dots; a one-day segment has no line
                                    // but keeps its dot.
                                    .filledSymbol(.circle, color: Color(hex: metric.colorHex),
                                                  area: 36)
                            }
                        }

                        // Selection indicator (single-series metrics only —
                        // .mscpBandTrend renders multiple series and has no one
                        // "the" value to highlight)
                        if metric != .mscpBandTrend {
                            if let selectedPoint {
                                RuleMark(x: .value("Selected", selectedPoint.date))
                                    .foregroundStyle(Theme.Colors.hairlineStrong)
                                    .offset(y: -10)
                                    .zIndex(-1)

                                PointMark(x: .value("Selected", selectedPoint.date),
                                          y: .value(label, selectedPoint.value))
                                    .foregroundStyle(Color(hex: metric.colorHex))
                                    .symbolSize(100)
                                    .annotation(position: .top, spacing: 8) {
                                        Text(Self.metricValueText(selectedPoint.value, unit: metric.unit))
                                            .font(Theme.Fonts.mono(12, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Theme.Colors.winBG2)
                                            .clipShape(.rect(cornerRadius: 4))
                                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(hex: metric.colorHex), lineWidth: 1))
                                    }
                            } else if let lastPoint = trendPoints.last {
                                PointMark(x: .value("Date", lastPoint.date),
                                          y: .value(label, lastPoint.value))
                                    .foregroundStyle(Color(hex: metric.colorHex))
                                    .symbolSize(60)
                            }
                        }
                    }
                    // Inset so the first and last point markers clear the y-axis labels and the
                    // plot edge; the band chart has no markers and fills the full width.
                    .chartXScale(
                        domain: domain,
                        range: .plotDimension(padding: metric == .mscpBandTrend ? 0 : 10)
                    )
                    .chartYScale(domain: chartYDomain)
                    .chartXSelection(value: selection)
                    .chartXAxis {
                        trendXAxisMarks(for: range)
                    }
                    .chartYAxis {
                        if metric.unit == "%" {
                            AxisMarks(position: .leading, values: percentTicks) {
                                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                                AxisValueLabel().font(.caption.monospaced())
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        } else {
                            AxisMarks(position: .leading) {
                                AxisGridLine().foregroundStyle(Theme.Colors.hairline)
                                AxisValueLabel().font(.caption.monospaced())
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        }
                    }
                    .chartForegroundStyleScale(
                        domain: mscpBandChartScale.labels,
                        range: mscpBandChartScale.colors
                    )
                    .chartLegend(heroLegendVisibility)
                    .overlay {
                        if trendPoints.isEmpty, metric != .mscpBandTrend {
                            Text("No snapshot in this range records \(label).")
                                .font(.callout)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }
                    .frame(height: 260)
                    .motionSafeAnimation(.snappy(duration: 0.35), value: metric)
                    .accessibilityLabel(Self.metricTrendChartLabel(label))
                    .accessibilityChartDescriptor(TrendLineChartDescriptor(
                        title: L("\(label) Trend"),
                        seriesName: label,
                        dates: trendPoints.map(\.date),
                        values: trendPoints.map(\.value),
                        unit: metric.unit,
                        percentFormat: percentFormat
                    ))
                } else {
                    ProgressView().frame(height: 260)
                        .accessibilityLabel("Loading trend chart")
                }

                Divider().background(Theme.Colors.hairline)

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Rectangle().fill(Color(hex: metric.colorHex)).frame(width: 14, height: 2)
                        Text(Self.snapshotCadenceLabel(trendDates)).font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.system(size: 11))
                        Text("\(Self.archivedSummaries(trendDates.count))").font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    PNPButton(title: L("Open in Finder"), icon: "folder", style: .ghost, size: .sm) {
                        openSummariesFolder()
                    }
                    .disabled(workspaceStore.demoMode)
                    .help(workspaceStore.demoMode
                          ? Self.demoSummariesFolderHelp
                          : "Open the summaries directory where archived summary.json snapshots live.")
                }
            }
        }
    }

    // MARK: AI insight

    /// macOS 27, opt-in: how the offered metrics moved over the selected range. The card
    /// hides itself while `ai.enabled` is off; the input is built only where it can show.
    @ViewBuilder
    var aiInsightCard: some View {
        if AIInsightCard.isOffered(demoMode: workspaceStore.demoMode) {
            TrendsAIInsightCard(
                trendStore: trendStore,
                benchmarkLabel: workspaceStore.complianceBenchmarkLabel,
                edrAgentName: workspaceStore.edrAgentName,
                staleDays: workspaceStore.configState.staleRule.days,
                metrics: workspaceStore.availableMetrics)
        }
    }
}

#if DEBUG
#Preview("Trends: Active devices hero") { trendsPreview(.activeDevices) }
#endif
