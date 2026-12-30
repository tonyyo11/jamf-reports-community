import Foundation
import Synchronization

/// The `mobile` figures for days summarized without them (mobile spec 4.3), rebuilt from the
/// newest `mobile-devices-list` snapshot stamped that same local day, the way
/// `resolvingAgentCoverage` rebuilds agent history: read-time only, the newest
/// `mobileBackfillMaxDays` such days, each file decoded once per session. Same day only: a
/// share from a snapshot days older would read as that day's figure. OS currency is never
/// backfilled (the cached feed is today's, and an old version list judged against it would read
/// as behind), and neither are update errors. A day with a fleet-scope marker is never filled:
/// the snapshot lists every device, and that day counted only the devices it kept, so it shows
/// no mobile figures.
extension TrendStore {
    nonisolated static let mobileBackfillMaxDays = 21

    /// `resolvingMobile(_:dataDir:staleDays:)` for `profile`, with its data folder and
    /// `thresholds.stale_device_days`. Off the main actor.
    nonisolated static func resolvingMobile(
        _ summaries: [DailySummary], profile: String
    ) -> [DailySummary] {
        // A data_dir the path rules refuse leaves the summaries as recorded.
        guard summaries.contains(where: \.takesBackfilledMobile),
              let workspace = ProfileService.workspaceURL(for: profile),
              let dataDir = WorkspacePaths.dataDirOrLog(for: profile, category: .report)
        else { return summaries }
        let config = ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"),
            defaultsEffect: "mobile devices are judged stale at the default 30 days")
        return resolvingMobile(
            summaries, dataDir: dataDir, staleDays: config?.thresholds?.resolvedStaleDays ?? 30)
    }

    /// `summaries` with `mobile` filled where it is missing and a same-day snapshot supplies it,
    /// each judged as of its own stamp. Order is unchanged.
    nonisolated static func resolvingMobile(
        _ summaries: [DailySummary], dataDir: URL, staleDays: Int
    ) -> [DailySummary] {
        let days = Set(summaries.filter(\.takesBackfilledMobile).map(\.date))
        guard !days.isEmpty else { return summaries }
        var newestByDay: [String: (url: URL, date: Date)] = [:]
        for snapshot in datedSnapshots(of: MobileFleetService.deviceKind, in: dataDir) {
            let day = SummaryJSONParser.dateFormatter.string(from: snapshot.date)
            if days.contains(day) { newestByDay[day] = snapshot }  // oldest first: newest wins
        }
        var figures: [String: MobileSummary] = [:]
        for day in newestByDay.keys.sorted(by: >).prefix(mobileBackfillMaxDays) {
            guard let snapshot = newestByDay[day] else { continue }
            let key = "\(snapshot.url.path)|\(staleDays)"
            figures[day] = MobileBackfillCache.shared.figures(for: key) {
                BoundedFile.readLogged(snapshot.url, inside: dataDir, record: false).flatMap {
                    MobileSummary.fromMobileDevicesList(
                        $0, latestByFeed: [:], staleDays: staleDays, now: snapshot.date)
                }
            }
        }
        guard !figures.isEmpty else { return summaries }
        return summaries.map { summary in
            guard summary.takesBackfilledMobile, let found = figures[summary.date] else {
                return summary
            }
            return summary.withBackfilledMobile(found)
        }
    }
}

private extension DailySummary {
    /// Summarized without mobile figures, over every device (no fleet-scope marker).
    var takesBackfilledMobile: Bool { mobile == nil && fleetScope == nil }
}

/// Per-session memory of each dated snapshot's figures; a nil entry records a file that could
/// not be used, which is not retried either.
private final class MobileBackfillCache: Sendable {
    static let shared = MobileBackfillCache()
    private let entries = Mutex<[String: MobileSummary?]>([:])

    func figures(for key: String, compute: () -> MobileSummary?) -> MobileSummary? {
        if let hit = entries.withLock({ $0[key] }) { return hit }
        let value = compute()
        entries.withLock { $0[key] = value }
        return value
    }
}
