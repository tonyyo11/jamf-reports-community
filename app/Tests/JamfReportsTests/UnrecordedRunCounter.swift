import Foundation
@testable import JamfReports

/// A run of loaded summaries, after a figure's first recorded day, that lack the figure.
/// `to` is nil when the run reaches the newest summary.
struct UnrecordedRun: Equatable {
    enum Kind: Equatable {
        /// The summary exists and the figure is not in it.
        case notRecorded
        /// A platform line on a day whose `mobile.platforms` has no entry for the platform.
        case noDevices
    }
    let kind: Kind
    let from: Date
    let to: Date?
}

/// Spec 1.6's run counter, kept in the test target until a caller needs it (P1-7b moves it into
/// `TrendStore` and the hero). `gapLimit` and `gapSpans` mirror `TrendsView.lineGaps`, whose
/// median rule is private; `testSpansAtTheViewsOwnLimitMatchLineGaps` keeps the mirror honest.
enum UnrecordedRunCounter {
    /// The limit `TrendsView.lineGaps` derives from `dates`, nil with fewer than two dates.
    static func gapLimit(_ dates: [Date]) -> TimeInterval? {
        guard dates.count > 1 else { return nil }
        let sorted = zip(dates.dropFirst(), dates).map { $0.timeIntervalSince($1) }.sorted()
        return max(sorted[(sorted.count - 1) / 2] * TrendsView.lineGapFactor,
                   TrendsView.minimumLineGap)
    }

    static func gapSpans(_ dates: [Date], limit: TimeInterval) -> [(from: Date, to: Date)] {
        zip(dates, dates.dropFirst()).filter { $1.timeIntervalSince($0) > limit }
    }

    /// The spans with no summary at all, over the distinct summary dates: two summaries on one
    /// day would otherwise put a zero interval into the median.
    static func gaps(in summaries: [DailySummary]) -> [(from: Date, to: Date)] {
        let dates = Set(summaries.map(\.parsedDate)).sorted()
        return gapLimit(dates).map { gapSpans(dates, limit: $0) } ?? []
    }

    /// Each run of dates after the first recorded one that lack `metric`. A date is recorded when
    /// any summary of that date carries the figure. A run is cut at every span in `gaps` between
    /// two of its dates, and where the kind changes. Dates before the first recorded one are a
    /// late start, not a run; a figure never recorded has none.
    static func unrecordedRuns(
        of metric: TrendSeries.Metric, in summaries: [DailySummary],
        gaps: [(from: Date, to: Date)]
    ) -> [UnrecordedRun] {
        let days = Dictionary(grouping: summaries, by: \.date).values
            .map { (date: $0[0].parsedDate, same: $0) }.sorted { $0.date < $1.date }
        let recorded = days.map { day in
            day.same.contains { TrendStore.trendValue(metric, in: $0) != nil }
        }
        guard let first = recorded.firstIndex(of: true) else { return [] }
        var runs: [UnrecordedRun] = []
        var open: (kind: UnrecordedRun.Kind, from: Date, last: Date)?
        func close(to end: Date?) {
            if let run = open {
                runs.append(UnrecordedRun(kind: run.kind, from: run.from, to: end))
            }
            open = nil
        }
        for index in days.indices.dropFirst(first) {
            let day = days[index]
            guard !recorded[index] else { close(to: open?.last); continue }
            let kind = kind(of: metric, on: day.same)
            if let run = open,
               run.kind == kind,
               !gaps.contains(where: { $0.from == run.last && $0.to == day.date }) {
                open = (kind, run.from, day.date)
            } else {
                close(to: open?.last)
                open = (kind, day.date, day.date)
            }
        }
        // A run still open at the end reaches the newest summary.
        if let run = open { runs.append(UnrecordedRun(kind: run.kind, from: run.from, to: nil)) }
        return runs
    }

    /// `noDevices` only for a platform line, and only when every summary of the date has a
    /// `platforms` block with no entry for the platform. The all-mobile lines cannot tell a day
    /// with no devices from a list that was not collected, so they are always `notRecorded`.
    private static func kind(
        of metric: TrendSeries.Metric, on same: [DailySummary]
    ) -> UnrecordedRun.Kind {
        guard case .mobilePlatform(let word, _) = metric else { return .notRecorded }
        let none = same.allSatisfy {
            guard let platforms = $0.mobile?.platforms else { return false }
            return platforms[word] == nil
        }
        return none ? .noDevices : .notRecorded
    }
}
