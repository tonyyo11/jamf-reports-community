import Foundation

/// A run of loaded summaries, after a figure's first recorded day, that lack the figure.
/// `to` is nil when the run reaches the newest summary.
struct UnrecordedRun: Sendable, Equatable {
    let from: Date
    let to: Date?
}

/// Where a figure is missing from summaries that exist (Trends spec 1.6). Pure over the
/// summaries so the store, the count tool and the tests share one reading.
enum UnrecordedRunCounter {
    /// The spans with no summary at all, over the distinct summary dates (`TrendsView.lineGaps`,
    /// the rule the hero breaks the line by): two summaries on one day would otherwise put a
    /// zero interval into the median.
    static func gaps(in summaries: [DailySummary]) -> [(from: Date, to: Date)] {
        TrendsView.lineGaps(Set(summaries.map(\.parsedDate)).sorted())
    }

    /// Each run of dates after the first recorded one that lack `metric`. A date is recorded when
    /// any summary of that date carries the figure. A run is cut at every span in `gaps` between
    /// two of its dates. Dates before the first recorded one are a late start, not a run; a
    /// figure never recorded has none.
    static func unrecordedRuns(
        of metric: TrendSeries.Metric, in summaries: [DailySummary],
        gaps: [(from: Date, to: Date)]
    ) -> [UnrecordedRun] {
        let days = recordedDays(of: metric, in: summaries)
        guard let first = days.firstIndex(where: \.recorded) else { return [] }
        var runs: [UnrecordedRun] = []
        var open: (from: Date, last: Date)?
        for day in days.dropFirst(first) {
            guard !day.recorded else {
                if let run = open { runs.append(UnrecordedRun(from: run.from, to: run.last)) }
                open = nil
                continue
            }
            if let run = open,
               !gaps.contains(where: { $0.from == run.last && $0.to == day.date }) {
                open = (run.from, day.date)
            } else {
                if let run = open { runs.append(UnrecordedRun(from: run.from, to: run.last)) }
                open = (day.date, day.date)
            }
        }
        // A run still open at the end reaches the newest summary.
        if let run = open { runs.append(UnrecordedRun(from: run.from, to: nil)) }
        return runs
    }

    /// The first date any summary carries `metric`; nil when none does.
    static func firstRecordedDate(
        of metric: TrendSeries.Metric, in summaries: [DailySummary]
    ) -> Date? {
        recordedDays(of: metric, in: summaries).first(where: \.recorded)?.date
    }

    private static func recordedDays(
        of metric: TrendSeries.Metric, in summaries: [DailySummary]
    ) -> [(date: Date, recorded: Bool)] {
        Dictionary(grouping: summaries, by: \.date).values
            .map { same in
                (date: same[0].parsedDate,
                 recorded: same.contains { TrendStore.trendValue(metric, in: $0) != nil })
            }
            .sorted { $0.date < $1.date }
    }
}
