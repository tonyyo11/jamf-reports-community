import Foundation

/// The figure Trends opens on: the first one under the heading of the largest platform.
enum TrendOpeningFigure {
    typealias Metric = TrendSeries.Metric

    /// The first figure of the first platform's heading, `platforms` being in `TrendPlatforms`
    /// order. A platform with no offered figure falls to the first All mobile devices figure,
    /// then to the first offered figure; with no platform it is the first offered figure.
    static func openingMetric(
        groups: [(group: Metric.Group, metrics: [Metric])], platforms: [TrendPlatform]
    ) -> Metric? {
        func first(_ group: Metric.Group) -> Metric? {
            groups.first { $0.group == group }?.metrics.first
        }
        if let platform = platforms.first {
            let group: Metric.Group =
                platform.key == TrendPlatforms.macKey ? .macs : .platform(platform.key)
            if let figure = first(group) ?? first(.allMobile) { return figure }
        }
        return groups.first?.metrics.first
    }
}

/// When Trends runs the opening rule. A keyed task and `@State` cannot be driven by a test, so
/// the view only asks this value and acts on the answer. `done` is set once the rule has run
/// for the newest counts, or the user has picked a figure.
struct OpeningFigureState: Equatable, Sendable {
    /// What a load is for: not `TrendsLoadKey`, which also changes on every reload.
    struct Entry: Hashable, Sendable {
        let profile: String
        let demoMode: Bool
    }

    /// The entry the rule last ran for.
    private(set) var entry: Entry?
    private(set) var done: Bool

    /// `done: true` is `trendsPreview`'s, which keeps the figure it asked for.
    init(done: Bool = false) { self.done = done }

    /// The first statement of the keyed task. Only a call that replaces a different entry
    /// resets `done`, so a first call keeps a preview's `done` and a reload moves nothing.
    mutating func begin(entry: Entry) {
        if let current = self.entry, current != entry { done = false }
        self.entry = entry
    }

    /// A pill pick, so a pick made while the history loads is never overwritten.
    mutating func userPicked() { done = true }

    /// Right after `apply`: true when the view should run the rule now. A newest summary with
    /// no `mobile` block can still change its counts in the backfill, so `done` stays false
    /// for one more run. A stale entry (a cancelled task finishing late) changes nothing.
    mutating func afterApply(entry: Entry, newestHasMobile: Bool) -> Bool {
        guard entry == self.entry, !done else { return false }
        done = newestHasMobile
        return true
    }

    /// After the backfill: true only while `done` is still false, and it then sets `done`.
    mutating func afterBackfill(entry: Entry) -> Bool {
        guard entry == self.entry, !done else { return false }
        done = true
        return true
    }
}
