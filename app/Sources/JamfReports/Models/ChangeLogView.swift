import Foundation

/// A rollout, built when the log is read: one change that `keys.count` devices of a source
/// made on one day.
struct ChangeLogGroup: Sendable, Equatable {
    var source: DeviceSource
    var day: String
    var fact: ChangeFact
    var a: String
    var b: String
    var keys: Set<String>
}

/// The rules that apply when the log is read, so the order days were written in cannot change
/// what a person sees.
enum ChangeLogView {

    /// `lines` without the changes a next-day reversal cancels, the rollouts among what is left,
    /// and the dates of the cancelled changes by device key, then fact.
    ///
    /// A change a to b on day D and b to a on the next compared day of that source (the day whose
    /// `day` line names D as `prior`) cancel each other, and are cancelled before rollouts are
    /// grouped, so a member that reversed leaves its group. The date kept is D's.
    static func visible(_ lines: [ChangeLogLine], rolloutMinimum: Int = 20)
        -> (lines: [ChangeLogLine], groups: [ChangeLogGroup],
            reversals: [String: [ChangeFact: [String]]]) {
        var nextDay: [DayRef: String] = [:]
        var changes: [Track: [(day: String, a: String, b: String)]] = [:]
        for line in lines {
            switch line {
            case .day(let day):
                if day.st == .compared, let prior = day.prior {
                    nextDay[DayRef(source: day.s, day: prior)] = day.d
                }
            case .change(let change):
                changes[Track(source: change.s, key: change.k, fact: change.f), default: []]
                    .append((change.d, change.a, change.b))
            case .seen:
                break
            }
        }
        var cancelled: Set<ChangeLine> = []
        var reversals: [String: [ChangeFact: [String]]] = [:]
        for (track, found) in changes {
            let sorted = found.sorted { $0.day < $1.day }
            var index = 0
            while index < sorted.count {
                let first = sorted[index]
                guard index + 1 < sorted.count else { break }
                let second = sorted[index + 1]
                guard nextDay[DayRef(source: track.source, day: first.day)] == second.day,
                      second.a == first.b, second.b == first.a else {
                    index += 1
                    continue
                }
                for change in [first, second] {
                    cancelled.insert(ChangeLine(
                        d: change.day, s: track.source, k: track.key, f: track.fact, a: change.a,
                        b: change.b))
                }
                reversals[track.key, default: [:]][track.fact, default: []].append(first.day)
                index += 2
            }
        }
        let kept = lines.filter {
            if case .change(let change) = $0 { return !cancelled.contains(change) }
            return true
        }
        return (kept, groups(of: kept, minimum: rolloutMinimum), reversals.mapValues {
            $0.mapValues { $0.sorted() }
        })
    }

    /// The `seen` lines the Changed filter may match: not on a `large` day, and not on a day
    /// whose prior day is `large` (a partial collect reads as departures, and the devices show
    /// again as `seen` the next day). A day line missing from `lines` is not `large`.
    static func filterEligible(_ lines: [ChangeLogLine]) -> [SeenLine] {
        var days: [DayRef: DayLine] = [:]
        for case .day(let day) in lines { days[DayRef(source: day.s, day: day.d)] = day }
        return lines.compactMap { line in
            guard case .seen(let seen) = line else { return nil }
            let day = days[DayRef(source: seen.s, day: seen.d)]
            let prior = day?.prior.flatMap { days[DayRef(source: seen.s, day: $0)] }
            return day?.large == true || prior?.large == true ? nil : seen
        }
    }

    // MARK: - Rollouts

    private struct DayRef: Hashable {
        var source: DeviceSource
        var day: String
    }

    private struct Track: Hashable {
        var source: DeviceSource
        var key: String
        var fact: ChangeFact
    }

    private struct Move: Hashable {
        var source: DeviceSource
        var day: String
        var fact: ChangeFact
        var a: String
        var b: String
    }

    private static func groups(of lines: [ChangeLogLine], minimum: Int) -> [ChangeLogGroup] {
        var members: [Move: Set<String>] = [:]
        for case .change(let change) in lines {
            members[Move(source: change.s, day: change.d, fact: change.f, a: change.a,
                         b: change.b), default: []].insert(change.k)
        }
        return members.filter { $0.value.count >= minimum }.map {
            ChangeLogGroup(
                source: $0.key.source, day: $0.key.day, fact: $0.key.fact, a: $0.key.a,
                b: $0.key.b, keys: $0.value)
        }.sorted {
            ($0.day, $0.source.rawValue, $0.fact.rawValue, $0.a, $0.b)
                < ($1.day, $1.source.rawValue, $1.fact.rawValue, $1.a, $1.b)
        }
    }
}
