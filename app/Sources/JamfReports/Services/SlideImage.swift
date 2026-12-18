import Foundation

/// A chart Present draws as an image, in English, dated by the data it was drawn from (spec §7).
enum SlideChart {
    case trend(TrendSlide)
    case adoption(AdoptionSlide)
}

/// Step 3's chart: the session's metric over its range, as the workbook's renderer draws it.
struct TrendSlide {
    let metric: TrendSeries.Metric
    let title: String
    /// The workbook palette's colours: the image is drawn on the workbook's light canvas.
    let series: [ChartSeries]
    let yAxis: ChartYAxis
    let definitionChangeDays: [Date]
    let definitionChangeReason: String?
    let takeaway: String?
    /// The newest point the chart draws.
    let asOf: Date
}

/// The workbook's macOS adoption chart.
struct AdoptionSlide {
    let data: BarChartData
    let footnote: String
    let asOf: Date
}

enum SlideImage {
    static func chart(from figures: AdoptionFigures) -> SlideChart {
        Localization.english {
            .adoption(AdoptionSlide(
                data: OSAdoptionChart.chartData(figures.bars),
                footnote: OSAdoptionChart.footnote(figures.bars, hasFeed: figures.hasFeed),
                asOf: figures.asOf))
        }
    }

    /// The session's metric and range, from its private store (or the demo series); nil before
    /// the snapshot is ready or when the chart has no point. The hero model is rebuilt here so
    /// its title, takeaway and the change reason are English.
    @MainActor
    static func chart(from session: PresentSession) -> SlideChart? {
        Localization.english {
            guard let model = session.heroModel, let store = session.snapshot?.store
            else { return nil }
            let metric = model.metric
            let reason = model.definitionChanges.isEmpty
                ? nil : store.definitionChangeReason(metric: metric)
            let series = metric == .mscpBandTrend ? model.bandSeries : [ChartSeries(
                label: model.label, color: ChartPalette.cgColor(forMetric: metric),
                points: model.points.map { ($0.date, $0.value) },
                definitionChanges: model.definitionChanges, gapBreaks: model.gapBreaks,
                definitionChangeReason: reason)]
            guard let asOf = ChartRenderer.newestPointDate(series) else { return nil }
            return .trend(TrendSlide(
                metric: metric, title: model.label, series: series,
                yAxis: metric.unit == "%" ? .percent : .count,
                definitionChangeDays: model.definitionChanges, definitionChangeReason: reason,
                takeaway: model.takeawayText, asOf: asOf))
        }
    }

    /// Nil when there is nothing to draw.
    static func render(_ chart: SlideChart) -> Data? {
        Localization.english {
            switch chart {
            case .trend(let slide) where slide.metric == .mscpBandTrend:
                ChartRenderer.stackedAreaChart(
                    series: slide.series, title: slide.title, footnote: slide.takeaway,
                    asOf: slide.asOf)
            case .trend(let slide):
                ChartRenderer.lineChart(
                    series: slide.series, yAxis: slide.yAxis, title: slide.title,
                    footnote: slide.takeaway, asOf: slide.asOf)
            case .adoption(let slide):
                ChartRenderer.barChart(
                    data: slide.data, yAxis: .percent, title: OSAdoptionChart.title,
                    yLabel: OSAdoptionChart.yLabel, footnote: slide.footnote, asOf: slide.asOf)
            }
        }
    }

    /// The note line `render` draws under the chart, through the renderer's own note builders:
    /// one entry, its parts joined as the image shows them, the as-of line first.
    static func notes(for chart: SlideChart) -> [String] {
        let note: String? = Localization.english {
            switch chart {
            case .trend(let slide):
                let calendar = ChartRenderer.chartCalendar()
                let days = slide.series.flatMap(\.points).map { calendar.startOfDay(for: $0.date) }
                guard let first = days.min(), let last = days.max() else { return nil }
                return slide.metric == .mscpBandTrend
                    ? ChartRenderer.stackedNotes(
                        footnote: slide.takeaway, first: first, last: last, asOf: slide.asOf,
                        calendar: calendar)
                    : ChartRenderer.lineNotes(
                        series: slide.series, footnote: slide.takeaway, asOf: slide.asOf,
                        calendar: calendar, first: first, last: last)
            case .adoption(let slide):
                return ChartRenderer.barNotes(footnote: slide.footnote, asOf: slide.asOf)
            }
        }
        return note.map { [$0] } ?? []
    }

    /// Copy description (D8): the title, the takeaway when the story level shows one, and the
    /// as-of line, one per line. Existing English text only.
    static func describe(_ chart: SlideChart) -> String {
        [title(chart), takeaway(chart), ChartRenderer.asOfLine(asOf(chart))]
            .compactMap { $0 }
            .joined(separator: "\n")
    }

    /// The chart title and as-of date: never a workspace name or a path (D7).
    static func fileName(_ chart: SlideChart) -> String {
        let day = SummaryJSONParser.dateFormatter.string(from: asOf(chart))
        return ExportNaming.sanitize("\(title(chart)) \(day)") + ".png"
    }

    private static func title(_ chart: SlideChart) -> String {
        switch chart {
        case .trend(let slide): slide.title
        case .adoption: OSAdoptionChart.title
        }
    }

    private static func takeaway(_ chart: SlideChart) -> String? {
        if case .trend(let slide) = chart { slide.takeaway } else { nil }
    }

    private static func asOf(_ chart: SlideChart) -> Date {
        switch chart {
        case .trend(let slide): slide.asOf
        case .adoption(let slide): slide.asOf
        }
    }
}
