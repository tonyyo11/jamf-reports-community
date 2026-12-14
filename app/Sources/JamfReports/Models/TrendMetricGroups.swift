import Foundation

/// The one home of the Trends heading order: the picker, and later the opening figure, read it.
enum TrendMetricGroups {
    typealias Metric = TrendSeries.Metric

    /// Macs, each mobile platform in `platforms` order, All mobile devices, then Jamf Protect,
    /// Jamf Security Cloud, Server and Deployment. A heading with no offered figure is absent, a
    /// line of a platform the list does not hold has no heading, and within a heading the order
    /// of `offered` is kept.
    static func grouped(
        _ offered: [Metric], platforms: [TrendPlatform]
    ) -> [(group: Metric.Group, metrics: [Metric])] {
        let mobile = platforms.filter { $0.key != TrendPlatforms.macKey }
            .map { Metric.Group.platform($0.key) }
        let order: [Metric.Group] =
            [.macs] + mobile + [.allMobile, .protect, .securityCloud, .server, .deployment]
        let byGroup = Dictionary(grouping: offered, by: \.group)
        return order.compactMap { group in byGroup[group].map { (group, $0) } }
    }

    /// Every figure of each mobile platform in `platforms` (macOS has none), for the offer filter
    /// to keep the ones a day carries. Figures keep `MobileFigure` order.
    static func platformLines(for platforms: [TrendPlatform]) -> [Metric] {
        platforms.filter { $0.key != TrendPlatforms.macKey }.flatMap { platform in
            TrendSeries.MobileFigure.allCases.map { Metric.mobilePlatform(platform.key, $0) }
        }
    }
}
