import Foundation

/// One Fleet "last seen" tile from the daily summary's `lastSeenBuckets` (mobile spec
/// M6); the other maps are drawn per platform (`PlatformOverview`). A half the summary lacks
/// draws no tile, and a bucket nobody is in draws no row (absent, never 0).
struct FleetDeviceMapTile: Equatable, Sendable {
    /// A band's row and the Devices list it opens: the same band over the store's devices, on
    /// the tile's platforms, carrying the summary's count as a Fleet figure.
    struct Row: Equatable, Sendable {
        let label: String
        let count: Int
        let query: DeviceQuery
    }

    let title: String
    let rows: [Row]

    static func tiles(_ summary: DailySummary?, isSchool: Bool = false) -> [FleetDeviceMapTile] {
        guard let summary else { return [] }
        return [
            tile(L("Macs last seen"),
                 summary.lastSeenBuckets?.computers.map { lastSeen($0, platforms: [.macOS]) }),
            tile(L("Mobile devices last seen"),
                 summary.lastSeenBuckets?.mobile.map {
                     lastSeen($0, platforms: DevicePlatform.mobile(school: isSchool))
                 }),
        ].compactMap { $0 }
    }

    private static func tile(_ title: String, _ rows: [Row]?) -> FleetDeviceMapTile? {
        guard let rows, !rows.isEmpty else { return nil }
        return FleetDeviceMapTile(title: title, rows: rows)
    }

    /// The summary's buckets as `SummaryDeviceMaps` counts them: under one whole day (with the
    /// negative days a future date gives), 1-6, 7 or more, never.
    private static func lastSeen(
        _ counts: LastSeenBuckets.Counts, platforms: Set<DevicePlatform>
    ) -> [Row] {
        let bands: [(String, Int?, DevicePredicate)] = [
            (L("Under a day"), counts.underOneDay, .ageBand(overDays: Int.min, upToDays: 0)),
            (L("1 to 6 days"), counts.underSevenDays, .ageBand(overDays: 0, upToDays: 6)),
            (L("7 days or more"), counts.sevenDaysOrMore,
             .ageBand(overDays: 6, upToDays: nil, excludesNever: true)),
            (L("Never"), counts.never, .neverSeen),
        ]
        return bands.compactMap { label, count, band in
            count.map {
                Row(label: label, count: $0, query: DeviceQuery(
                    platforms: platforms, predicates: [band],
                    shown: ShownFigure(count: $0, figure: .fleet)))
            }
        }
    }
}
