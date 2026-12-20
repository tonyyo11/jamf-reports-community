import SwiftUI

/// One score card as the Overview draws it: its title, value, change, caption and sparkline.
struct ScoreCardFigure: Equatable {
    let metric: TrendSeries.Metric
    let title: String
    let valueText: String
    let subText: String?
    /// Nil with fewer than two values.
    let deltaText: String?
    let trend: StatTile.Trend
    /// Moved the wrong way by at least 1pp for a share or score; the red chrome.
    let isDanger: Bool
    /// The figure is over the admin's level in the issues block; the amber chrome, which wins.
    let isCrossed: Bool
    let sparkline: [Double]
    let sparkDomain: ClosedRange<Double>?
    let labelLineLimit: Int?
}

enum ScoreCardFigures {
    /// `points` from `TrendStore.currentPoints(metric:)` (empty in demo mode), `demoValues` from
    /// `DemoData.trends(for:)` (nil live), `comparable` from
    /// `TrendStore.latestValuesComparable(metric:)` (true in demo mode). `crossed` is the issues
    /// block's row for this figure (`crossedRow(for:in:)`); its level and age replace the
    /// comparison caption, so the card and the block never disagree. Present passes none: it
    /// reads no `OverviewHealth`. `unaged` is the newest day's Macs counted neither active nor
    /// stale (`DailySummary.unagedMacs`); the Active card names them when there are any. It has no
    /// default, so a new caller has to say where it reads it: nil is for demo data and tests.
    @MainActor
    static func make(
        metric: TrendSeries.Metric, points: [TrendPoint], demoValues: [Double]?,
        comparable: Bool, labels: MetricLabelInputs, format: PercentFormat, staleRule: StaleRule,
        crossed: IssueRow? = nil, unaged: Int?
    ) -> ScoreCardFigure {
        // points(), not values(): the delta compares the two most recent
        // samples, and the tile has to name WHICH day the older one is. That
        // date is per-metric, not global — points() compactMaps away days where
        // this metric was unmeasured, so Active Devices can be comparing
        // against a different day than FileVault in the same render.
        // The printed value, so a card and the Trends hero never read two numbers for one point.
        let values = demoValues ?? points.map(\.printedValue)
        // The Stale card's count is the newest day's, so it names the days that day counted under.
        var named = labels
        named.staleDays = staleRule.days
        let comparisonDate: Date? = points.count >= 2 ? points[points.count - 2].date : nil
        let lastValue = values.last
        let current = lastValue ?? 0
        let prev = values.count > 1 ? values[values.count - 2] : current
        let valueText: String = {
            guard let val = lastValue else { return "--" }
            return metric.unit == "%" ? format.text(val) : "\(Int(val))"
        }()
        return ScoreCardFigure(
            metric: metric,
            title: metric.displayLabel(named),
            valueText: valueText,
            subText: crossed.flatMap { IssuesBlockText.cardCaption($0, format: format) }
                ?? subText(metric: metric, values: values, comparisonDate: comparisonDate,
                           staleRule: staleRule, unaged: unaged),
            deltaText: values.count >= 2
                ? deltaText(metric: metric, current: current, previous: prev,
                            comparable: comparable, format: format)
                : nil,
            trend: trend(metric: metric, previous: prev, current: current,
                         comparable: comparable && lastValue != nil, format: format),
            isDanger: isDanger(metric: metric, values: values, comparable: comparable,
                               format: format),
            isCrossed: crossed != nil,
            sparkline: values,
            // A share or score plots on 0-100, so a small move stays small.
            sparkDomain: metric.unit == "%" ? 0...100 : nil,
            labelLineLimit: OverviewView.scoreCardLabelLineLimit(for: metric))
    }

    /// The change from the previous value; the caller passes at least two values.
    private static func deltaText(
        metric: TrendSeries.Metric, current: Double, previous prev: Double, comparable: Bool,
        format: PercentFormat
    ) -> String {
        guard comparable else { return L("Not comparable") }
        let diff = current - prev
        let absDiff = abs(diff)
        // A change that rounds to nothing reads "±0", as the Trends pills do.
        if metric.unit == "%" {
            let shown = format.roundedChange(format.rounded(current) - format.rounded(prev))
            guard shown != 0 else { return "±0" }
            return "\(shown > 0 ? "+" : "−")\(format.changeNumberText(abs(shown)))pp"
        } else {
            guard absDiff.rounded() != 0 else { return "±0" }
            return "\(diff > 0 ? "+" : "−")\(Int(absDiff.rounded()))"
        }
    }

    // Three captions share this line: the Active Devices clarification (the Macs in contact
    // within the stale days, so it is not the same count as Managed Devices), the Macs it does
    // not count, and the delta's comparison date.
    //
    // The date is spelled out rather than described as "week over week" because the
    // comparison is against the previous COLLECT, not a fixed period: a missed run makes the
    // gap days or weeks, and the Trends range the operator picked does not change which day
    // it lands on. Naming the day is both shorter and true.
    //
    // A card with no value says so rather than showing a bare "--".
    @MainActor
    private static func subText(
        metric: TrendSeries.Metric, values: [Double], comparisonDate: Date?, staleRule: StaleRule,
        unaged: Int?
    ) -> String? {
        guard values.last != nil else { return L("Not reported by this profile") }
        var parts: [String] = []
        if metric == .activeDevices {
            parts.append(staleRule.checkedInLabel(shortUnit: true))
            if let unaged, unaged > 0 {
                parts.append(unaged == 1
                    ? L("\(unaged) Mac not counted: no usable date or no Jamf binary")
                    : L("\(unaged) Macs not counted: no usable date or no Jamf binary"))
            }
        }
        if values.count >= 2, let comparisonDate {
            let day = IssuesBlockText.day(comparisonDate)
            parts.append(L("vs \(day)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The tile's good/bad verdict, from the same rule as the Trends hero (`TrendChange`,
    /// `Metric.polarity`): a metric with no good direction, or no comparison, is flat.
    static func trend(
        metric: TrendSeries.Metric, previous: Double, current: Double, comparable: Bool,
        format: PercentFormat
    ) -> StatTile.Trend {
        guard comparable else { return .flat }
        switch TrendChange(metric: metric, first: previous, last: current, format: format).verdict {
        case .better: return .up
        case .worse: return .down
        case .neutral: return .flat
        }
    }

    /// The issues block's crossed row for a card's figure, through the alert metric's trend map.
    static func crossedRow(for metric: TrendSeries.Metric, in health: OverviewHealth?) -> IssueRow? {
        health?.crossed.first { $0.figure.metric.trendMetric == metric }
    }

    /// The red chrome around a card follows the tile's verdict (`trend`), so the border never
    /// marks a move the delta calls better. A share or score must fall by at least 1pp as
    /// shown, so a wobble does not read as a failure; a count needs any rise. Not limited to
    /// Stale: a rising Stale count is as much "worse" as a rising mobile stale count.
    static func isDanger(
        metric: TrendSeries.Metric, values: [Double], comparable: Bool, format: PercentFormat
    ) -> Bool {
        guard let current = values.last else { return false }
        let previous = values.count > 1 ? values[values.count - 2] : current
        if metric.unit == "%",
           abs(format.roundedChange(format.rounded(current) - format.rounded(previous))) < 1 {
            return false
        }
        return trend(metric: metric, previous: previous, current: current,
                     comparable: comparable, format: format) == .down
    }

    /// The Devices tile's caption: the computer count with the optional mobile count beside it.
    static func devicesCaption(computers: Int, mobile: Int?) -> String {
        let computerLabel = computers == 1
            ? L("\(computers) computer") : L("\(computers) computers")
        // No Macs: the caption names the mobile devices alone, not "0 computers".
        return computers == 0 && mobile != nil
            ? L("\(mobile ?? 0) mobile")
            : mobile.map { L("\(computerLabel) · \($0) mobile") } ?? computerLabel
    }
}

/// The one switch for the small trend lines on Overview cards and Trends buttons
/// (Settings › Data & Charts), also a managed preference.
enum CardTrendLines {
    static let key = "cardTrendLines"
    static let defaultValue = true
}

extension StatTile {
    /// The one drawing path for a score-card figure; `caption` takes the place of its sub text.
    /// The figure keeps its series either way, since "has data" reads it.
    init(figure: ScoreCardFigure, caption: String? = nil, showsTrendLine: Bool) {
        self.init(
            label: figure.title,
            value: figure.valueText,
            sub: caption ?? figure.subText,
            delta: figure.deltaText,
            deltaTrend: figure.trend,
            sparkValues: showsTrendLine ? figure.sparkline : nil,
            sparkColor: Color(hex: figure.metric.colorHex),
            fillsHeight: true,
            labelLineLimit: figure.labelLineLimit,
            sparkDomain: figure.sparkDomain)
    }
}
