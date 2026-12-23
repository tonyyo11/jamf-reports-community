import Foundation

/// Declares whether a snapshot of cached jamf-cli or summary data is fresh,
/// stale, or has never been refreshed from a live source.
///
/// The three states map onto the user-perceivable distinctions a banner needs
/// to surface:
///   - `.fresh` — the most recent snapshot is within the freshness window;
///     the consumer should render nothing (no banner).
///   - `.stale(at:)` — a successful live fetch happened at some point but the
///     most recent snapshot is older than the window. Surface as "Stale data —
///     last fetched X ago".
///   - `.neverFetchedLive` — no live snapshot exists on disk at all. Distinct
///     from `.stale` so a fresh install does not falsely accuse the user of
///     working from stale data. Closes the PR-7 BACKLOG CONSIDER item where
///     the device-lookup banner always fired on first launch.
///
enum CacheSource: Equatable, Sendable {
    case fresh
    case stale(at: Date)
    case neverFetchedLive

    /// `true` when a banner should render — i.e., the data is not fresh.
    var shouldDisplayBanner: Bool {
        switch self {
        case .fresh: return false
        case .stale, .neverFetchedLive: return true
        }
    }
}


extension CacheSource {
    /// Convenience constructor for callers that have a snapshot mtime (or nil
    /// if no snapshot exists) and want to derive the right state from a
    /// freshness window. Returns `.neverFetchedLive` when `snapshotDate` is
    /// nil, `.fresh` when the date is within `withinHours`, and `.stale(at:)`
    /// otherwise.
    static func from(snapshotDate: Date?, withinHours: Double = 36, now: Date = Date()) -> CacheSource {
        guard let snapshotDate else { return .neverFetchedLive }
        let ageSeconds = now.timeIntervalSince(snapshotDate)
        let windowSeconds = withinHours * 3600
        return ageSeconds <= windowSeconds ? .fresh : .stale(at: snapshotDate)
    }
}

extension CacheSource {
    /// Judged by the cadence of the tier that collects `kind`, so weekly scan data does not
    /// read as stale between weekly runs. A kind with no tier gets the refresh tier's window.
    static func from(snapshotDate: Date?, kind: String, now: Date = Date()) -> CacheSource {
        let tier = DataFreshnessHealth.tier(forKind: kind) ?? .refresh
        return from(snapshotDate: snapshotDate, withinHours: tier.staleAfter / 3600, now: now)
    }

    /// Files that are there and none read give no date, and "never fetched" would be untrue of
    /// them: the screen says what it could not read, so there is no banner.
    static func from(snapshotDate: Date?, kind: String, unread: Bool) -> CacheSource {
        snapshotDate == nil && unread ? .fresh : from(snapshotDate: snapshotDate, kind: kind)
    }

    /// A screen fed by several sources: fresh when any is, else stale at the newest date,
    /// else never fetched.
    static func freshest(_ sources: [CacheSource]) -> CacheSource {
        if sources.contains(.fresh) { return .fresh }
        let dates = sources.compactMap { source -> Date? in
            if case .stale(let date) = source { return date }
            return nil
        }
        return dates.max().map { .stale(at: $0) } ?? .neverFetchedLive
    }
}
