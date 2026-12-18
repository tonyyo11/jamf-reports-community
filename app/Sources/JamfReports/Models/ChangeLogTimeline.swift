import Foundation

/// The Devices "Changed" filter's windows: counted back from the newest compared day of each
/// source, both ends inclusive, so a day 7 days before the newest is outside `days7`.
enum ChangeWindow: String, Codable, Sendable, CaseIterable {
    case days7, days30

    var days: Int { self == .days7 ? 7 : 30 }

    /// The first day of the window ending on `newest`; nil for text that is not a day.
    func start(endingOn newest: String) -> String? {
        ChangeLogDays.shift(newest, by: 1 - days)
    }
}

/// `yyyy-MM-dd` arithmetic, in the Gregorian calendar and UTC so a zone never moves a day.
enum ChangeLogDays {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, day.count == 10 else { return nil }
        return calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    static func shift(_ day: String, by days: Int) -> String? {
        guard let date = date(day), let moved = calendar.date(byAdding: .day, value: days, to: date)
        else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: moved)
        guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day
        else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
    }

    /// The days strictly between `first` and `last`, oldest first; empty when they are
    /// neighbours, equal, out of order or more than ten years apart.
    static func between(_ first: String, _ last: String) -> [String] {
        guard let from = date(first), let to = date(last), from < to else { return [] }
        let count = calendar.dateComponents([.day], from: from, to: to).day ?? 0
        guard count > 1, count <= 3_660 else { return [] }
        return (1..<count).compactMap { shift(first, by: $0) }
    }

    /// `yyyy-MM-dd` as a date in the local zone, for display.
    static func localDate(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, day.count == 10 else { return nil }
        return Calendar.current.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// One line of a device's Timeline, in the order a day lists them.
enum TimelineItem: Sendable, Equatable {
    /// `rollout` is how many devices of the source made this same change that day; `rule` is
    /// the stale rule key of the day, on a stale line.
    case change(fact: ChangeFact, a: String, b: String, rollout: Int?, rule: String?)
    case firstRecorded
    case notCompared(why: String)
    /// A run of days with no collect, from `from` through the entry's own day.
    case noCollect(from: String)
}

struct TimelineDay: Sendable, Equatable {
    var day: String
    /// Written by the history build from a kept snapshot, not at that day's collect.
    var rebuilt: Bool
    /// The newest compared day, which no later day has kept yet.
    var provisional: Bool
    var items: [TimelineItem]
}

/// How much of the history build is left, in days.
struct BuildProgress: Sendable, Equatable {
    var done: Int
    var total: Int
}

struct TimelineResult: Sendable, Equatable {
    /// Newest first.
    var days: [TimelineDay] = []
    /// The source's oldest `day` line; nil with no history.
    var historyFrom: String?
    /// The oldest day recorded at a collect, when earlier days were rebuilt from snapshots.
    var rebuiltBefore: String?
    var building: BuildProgress?
    /// Dates of the next-day reversals the Timeline hides, by fact.
    var reversals: [ChangeFact: [String]] = [:]
    /// Months that could not be read, `yyyy-MM`.
    var unreadMonths: [String] = []
    /// Changes and first-recorded lines the device has in the months read.
    var total = 0
    var shown = 0
    /// The newest `b` of each fact, to say when "Now" reads something else.
    var latest: [ChangeFact: String] = [:]
}

/// What the Changed filter matched, and what the log can say about its own reach.
struct ChangeLogMatch: Sendable, Equatable {
    var keys: Set<String> = []
    /// Rollouts in the window, oldest first.
    var groups: [ChangeLogGroup] = []
    var firstDay: [DeviceSource: String] = [:]
    var newestDay: [DeviceSource: String] = [:]
    /// A day in the window moved so many devices that its snapshot may be incomplete.
    var largeDay = false
    /// A month of the window could not be read.
    var unreadable = false
}

/// The two ends of the log, which decide whether the Changed menu is offered and which windows
/// it enables.
struct ChangeLogSummary: Sendable, Equatable {
    var firstDay: [DeviceSource: String] = [:]
    var newestDay: [DeviceSource: String] = [:]

    var hasHistory: Bool { !newestDay.isEmpty }

    /// A window is enabled when it starts on or after the first recorded day of at least one of
    /// `sources` (every source with history when none is named).
    func isEnabled(_ window: ChangeWindow, sources: Set<DeviceSource>) -> Bool {
        let listed = sources.isEmpty ? Set(newestDay.keys) : sources.intersection(newestDay.keys)
        return listed.contains { source in
            guard let newest = newestDay[source], let first = firstDay[source],
                  let start = window.start(endingOn: newest) else { return false }
            return start >= first
        }
    }

    /// The earliest first day among `sources`, for the sentence "history from ...".
    func firstDay(of sources: Set<DeviceSource>) -> String? {
        firstDay.filter { sources.isEmpty || sources.contains($0.key) }.values.min()
    }
}

/// The read-time views of a log: one device's Timeline and the Changed filter's match. Both take
/// lines already read, so the rules are tested without a disk.
enum ChangeLogTimeline {
    /// One device's Timeline from `lines` (the months read, any order). `complete` says every
    /// month was read, so a device with no `seen` line was present on the source's oldest day.
    static func timeline(
        lines: [ChangeLogLine], key: String, source: DeviceSource, limit: Int?,
        historyFrom: String?, keptDays: Set<String>?, complete: Bool
    ) -> TimelineResult {
        let view = ChangeLogView.visible(lines)
        var days: [String: DayLine] = [:]
        for case .day(let line) in lines where line.s == source { days[line.d] = line }
        let newestCompared = days.values.filter { $0.st == .compared }.map(\.d).max()
        var items: [String: [TimelineItem]] = [:]
        var result = TimelineResult(historyFrom: historyFrom)
        result.reversals = view.reversals[key] ?? [:]
        let members = rolloutSizes(view.groups, source: source)
        var changes: [ChangeLine] = []
        var seenDay: String?
        for line in view.lines {
            switch line {
            case .change(let change) where change.s == source && change.k == key:
                changes.append(change)
            case .seen(let seen) where seen.s == source && seen.k == key:
                seenDay = seen.d
            default: break
            }
        }
        for change in changes.sorted(by: { ($0.d, $0.f.rawValue) < ($1.d, $1.f.rawValue) }) {
            let size = members[Move(day: change.d, fact: change.f, a: change.a, b: change.b)]
            items[change.d, default: []].append(.change(
                fact: change.f, a: change.a, b: change.b, rollout: size,
                rule: change.f == .stale ? days[change.d]?.rule : nil))
            result.latest[change.f] = change.b
        }
        if let first = seenDay ?? (complete ? historyFrom : nil) {
            items[first, default: []].append(.firstRecorded)
        }
        for (day, line) in days where line.st == .notCompared {
            items[day, default: []].append(.notCompared(why: line.why ?? "read_error"))
        }
        for run in gaps(in: Array(days.keys), keptDays: keptDays) {
            items[run.last, default: []].append(.noCollect(from: run.first))
        }
        result.total = items.values.joined().filter(\.isChange).count
        result.rebuiltBefore = rebuiltBefore(days)
        result.days = capped(
            items, days: days, newestCompared: newestCompared, limit: limit, shown: &result.shown)
        return result
    }

    /// `limit` counts changes and first-recorded lines; a day's gap and not-compared lines ride
    /// with the days kept.
    private static func capped(
        _ items: [String: [TimelineItem]], days: [String: DayLine], newestCompared: String?,
        limit: Int?, shown: inout Int
    ) -> [TimelineDay] {
        var out: [TimelineDay] = []
        for day in items.keys.sorted(by: >) {
            var list = items[day] ?? []
            if let limit {
                if shown >= limit { break }
                var room = limit - shown
                list = list.filter { item in
                    guard item.isChange else { return true }
                    room -= 1
                    return room >= 0
                }
            }
            shown += list.filter(\.isChange).count
            let hasChange = list.contains(where: \.isChange)
            out.append(TimelineDay(
                day: day, rebuilt: days[day]?.by == .build,
                provisional: hasChange && day == newestCompared && days[day]?.by == .collect,
                items: list))
        }
        return out
    }

    private static func rebuiltBefore(_ days: [String: DayLine]) -> String? {
        guard days.values.contains(where: { $0.by == .build }) else { return nil }
        return days.values.filter { $0.by == .collect }.map(\.d).min()
    }

    private struct Move: Hashable {
        var day: String
        var fact: ChangeFact
        var a: String
        var b: String
    }

    private static func rolloutSizes(
        _ groups: [ChangeLogGroup], source: DeviceSource
    ) -> [Move: Int] {
        Dictionary(uniqueKeysWithValues: groups.filter { $0.source == source }.map {
            (Move(day: $0.day, fact: $0.fact, a: $0.a, b: $0.b), $0.keys.count)
        })
    }

    /// Runs of days with a day line on neither side and, when `keptDays` is known, no kept
    /// snapshot (a day with a snapshot and no line is the build's work still to do, not a gap).
    private static func gaps(
        in dayLines: [String], keptDays: Set<String>?
    ) -> [(first: String, last: String)] {
        let sorted = dayLines.sorted()
        var runs: [(first: String, last: String)] = []
        for (older, newer) in zip(sorted, sorted.dropFirst()) {
            let missing = ChangeLogDays.between(older, newer).filter { !(keptDays?.contains($0) ?? false) }
            var run: (first: String, last: String)?
            for day in missing {
                if let open = run, ChangeLogDays.shift(open.last, by: 1) == day {
                    run = (open.first, day)
                } else {
                    if let open = run { runs.append(open) }
                    run = (day, day)
                }
            }
            if let open = run { runs.append(open) }
        }
        return runs
    }

    /// The Changed filter's match over `lines` (the months the window needs, any order).
    static func match(
        lines: [ChangeLogLine], window: ChangeWindow, fact: ChangeFact?,
        firstDay: [DeviceSource: String]
    ) -> ChangeLogMatch {
        var match = ChangeLogMatch(firstDay: firstDay)
        for case .day(let day) in lines where day.st == .compared {
            if match.newestDay[day.s].map({ day.d > $0 }) ?? true { match.newestDay[day.s] = day.d }
        }
        let starts = match.newestDay.compactMapValues { window.start(endingOn: $0) }
        func inWindow(_ source: DeviceSource, _ day: String) -> Bool {
            guard let start = starts[source], let newest = match.newestDay[source] else { return false }
            return day >= start && day <= newest
        }
        for case .day(let day) in lines where day.large == true && inWindow(day.s, day.d) {
            match.largeDay = true
        }
        let view = ChangeLogView.visible(lines)
        for case .change(let change) in view.lines
        where inWindow(change.s, change.d) && (fact == nil || fact == change.f) {
            match.keys.insert(change.k)
        }
        if fact == nil || fact == .seen {
            for seen in ChangeLogView.filterEligible(view.lines) where inWindow(seen.s, seen.d) {
                match.keys.insert(seen.k)
            }
        }
        match.groups = view.groups.filter {
            inWindow($0.source, $0.day) && (fact == nil || fact == $0.fact)
        }
        return match
    }
}

private extension TimelineItem {
    var isChange: Bool {
        switch self {
        case .change, .firstRecorded: true
        case .notCompared, .noCollect: false
        }
    }
}
