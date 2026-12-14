import Foundation

/// The lines the Trends "Security Posture · Compared" chart draws: up to four percentage
/// metrics, chosen per user (a display preference, so reports never follow it).
enum ComparedChartSelection {
    static let storageKey = "trendsComparedMetrics"
    static let limit = 4
    static let defaults: [TrendSeries.Metric] = [.fileVault, .firewall, .osCurrent, .patch]

    /// Colour slot by line position, so any four lines differ, in both colour sets, for
    /// colour-blind readers too (`ChartColourVisionTests`). The first line keeps FileVault's
    /// colour; the rest are chosen for the four to stay apart, since the metrics' own colours
    /// (orchid, coral, blue, pink) cannot all be told apart from one another for red-green colour
    /// blindness once no slot is green. The colour-blind-safe set keeps its own picks.
    static var slots: [Int] {
        ChartPalette.colourSet == .colourBlindSafe ? [6, 11, 2, 3] : [6, 10, 5, 1]
    }

    /// The stored choice as written: unknown raw values are skipped, never removed from it.
    static func parse(_ stored: String) -> [TrendSeries.Metric] {
        var seen = Set<TrendSeries.Metric>()
        return stored.split(separator: ",")
            .compactMap { TrendSeries.Metric(rawValue: String($0)) }
            .filter { seen.insert($0).inserted }
    }

    static func serialize(_ metrics: [TrendSeries.Metric]) -> String {
        metrics.map(\.rawValue).joined(separator: ",")
    }

    /// The lines to draw: the stored choice that `offered` holds, at most `limit`; the offered
    /// defaults when nothing is stored or none of the stored choice is offered here.
    static func lines(stored: String, offered: [TrendSeries.Metric]) -> [TrendSeries.Metric] {
        let chosen = parse(stored).filter(offered.contains)
        let lines = chosen.isEmpty ? defaults.filter(offered.contains) : chosen
        return Array(lines.prefix(limit))
    }

    /// `lines` with `metric` added (while under `limit`) or removed; the last line stays.
    static func toggling(
        _ metric: TrendSeries.Metric, in lines: [TrendSeries.Metric]
    ) -> [TrendSeries.Metric] {
        if lines.contains(metric) {
            return lines.count > 1 ? lines.filter { $0 != metric } : lines
        }
        return lines.count < limit ? lines + [metric] : lines
    }
}
