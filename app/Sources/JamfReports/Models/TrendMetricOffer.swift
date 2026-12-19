/// The metrics the Trends tab offers a workspace, from the candidates its daily summaries can
/// carry: a metric is offered where a day of its history (or the demo series) carries it.
enum TrendMetricOffer {
    /// `.mscpBandTrend` only appears when mSCP band history exists.
    /// `.securityScore` only appears when security score data exists.
    /// The demo fleet has both series, and they show in demo mode even when
    /// the shared store holds no live history.
    @MainActor
    static func offered(
        candidates: [TrendSeries.Metric], demoMode: Bool, isSchool: Bool,
        storeOffers: (TrendSeries.Metric) -> Bool, hasMSCPBandHistory: Bool,
        hasPoints: (TrendSeries.Metric) -> Bool
    ) -> [TrendSeries.Metric] {
        candidates.filter { metric in
            // Offered where a day carries the metric: the demo workspace's series, or a live
            // history by device type.
            if metric.isMobile || metric.isPlatformLine || metric.isProtect
                || metric.isSecurityCloud || metric.isServerHealth || metric.isDeployment
                || metric.isManagement {
                return demoMode ? hasPoints(metric) : storeOffers(metric)
            }
            guard demoMode || storeOffers(metric) else { return false }
            switch metric {
            case .mscpBandTrend:
                return demoMode || hasMSCPBandHistory
            case .securityScore:
                return hasPoints(.securityScore)
            case .stale, .osCurrent:
                // School records these only for Macs, and OS currency only with a feed.
                return !isSchool || hasPoints(metric)
            default:
                return true
            }
        }
    }
}
