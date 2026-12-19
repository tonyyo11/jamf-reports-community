import Foundation

/// The stale rule one day's count was measured under, as the daily summary records it.
/// The `device-compliance` snapshot a day's stale count was measured from, by file name, and
/// the instant its ages were judged at, so a later change of basis measures the same file at
/// the same time. The name is peer-written text: it is only ever matched against the files the
/// data folder lists, never used to build a path.
struct StaleSource: Codable, Sendable, Equatable {
    var snapshot: String
    var measuredAt: Date

    init(snapshot: String, measuredAt: Date) {
        self.snapshot = snapshot
        self.measuredAt = measuredAt
    }

    private enum CodingKeys: String, CodingKey { case snapshot, measuredAt }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .snapshot)
        guard !name.isEmpty, name.count <= 255, !name.contains("/"),
              let at = ISO8601Time.parse(try container.decode(String.self, forKey: .measuredAt))
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .snapshot, in: container, debugDescription: "not a snapshot file name")
        }
        snapshot = name
        measuredAt = at
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(snapshot, forKey: .snapshot)
        try container.encode(ISO8601DateFormatter().string(from: measuredAt), forKey: .measuredAt)
    }
}

struct RecordedStaleRule: Codable, Sendable, Equatable {
    var days: Int
    /// `StaleBasis` raw values in `StaleBasis.allCases` order.
    var basis: [String]

    init(_ rule: StaleRule) {
        days = rule.days
        basis = rule.basis.map(\.rawValue)
    }

    /// Nil for a basis word this build does not know.
    var rule: StaleRule? {
        let parsed = basis.compactMap(StaleBasis.parse)
        guard !parsed.isEmpty, parsed.count == basis.count else { return nil }
        return StaleRule(days: days, basis: parsed)
    }

    /// One text per rule, for the basis comparisons the Trends code shares.
    var key: String { "\(days)d:" + basis.joined(separator: ",") }

    /// The rule a `key` names; nil for any other text.
    init?(key: String) {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].hasSuffix("d"), let days = Int(parts[0].dropLast())
        else { return nil }
        self.days = days
        basis = parts[1].split(separator: ",").map(String.init)
    }
}

/// How many Macs had each stale age on one day under one basis: the stale count under any
/// `stale_device_days` is read from it, so a changed threshold reaches past days without
/// their snapshots. Counts only, never a device.
struct StaleAgeCounts: Codable, Sendable, Equatable {
    /// Ages above this are one bucket, `older`; a threshold above it cannot be answered.
    static let maxDays = 1000

    /// Macs by whole days of stale age, 0 through `maxDays` (a future date counts as 0).
    private(set) var days: [String: Int]
    /// Macs older than `maxDays`, and Macs that never checked in or inventoried.
    private(set) var older: Int
    /// Macs with no counted date that jamf-cli's own stale flag marks stale.
    private(set) var flagged: Int

    /// One entry per Mac: its age under the basis (nil when it has no counted date) and its
    /// source's stale flag.
    init(_ macs: [(age: StaleAge?, flag: Bool)]) {
        var days: [String: Int] = [:]
        var older = 0
        var flagged = 0
        for mac in macs {
            switch mac.age {
            case .days(let count)? where count <= Self.maxDays:
                days[String(max(count, 0)), default: 0] += 1
            case .days?, .never?:
                older += 1
            case nil:
                if mac.flag { flagged += 1 }
            }
        }
        self.days = days
        self.older = older
        self.flagged = flagged
    }

    /// The Macs stale at more than `threshold` days: what `StaleRule.isStale` counts for the
    /// same Macs. Nil for a threshold the buckets cannot answer.
    func count(atDays threshold: Int) -> Int? {
        guard threshold >= 0, threshold <= Self.maxDays else { return nil }
        let recent = days.reduce(0) { sum, entry in
            guard let age = Int(entry.key), age > threshold else { return sum }
            return sum + entry.value
        }
        return recent + older + flagged
    }

    /// The device-compliance rows' ages under `rule`, with the dates `computers` supplies; the
    /// rule the ages were measured under (check-in alone when the rule needs `computers` and
    /// there is none). The daily summary's stale count is read from these.
    static func measure(
        _ rows: [DeviceComplianceRow], rule: StaleRule, computers: ComputerDateIndex?, now: Date
    ) -> (ages: StaleAgeCounts, rule: StaleRule) {
        let applied = rule.needsComputers && computers == nil
            ? StaleRule(days: rule.days, basis: [.checkIn]) : rule
        let ages = StaleAgeCounts(rows.map { row in
            (row.staleAge(applied, computers: computers, now: now), row.stale == true)
        })
        return (ages, applied)
    }
}

extension StaleAgeCounts {
    private enum CodingKeys: String, CodingKey { case days, older, flagged }

    /// Never throws: a damaged part reads as empty or 0, so it costs the recount, never the day.
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container?.decodeIfPresent([String: Int].self, forKey: .days)) ?? nil
        days = (raw ?? [:]).filter {
            $0.value >= 0 && (Int($0.key).map { (0...Self.maxDays).contains($0) } ?? false)
        }
        older = max(0, (try? container?.decodeIfPresent(Int.self, forKey: .older)) ?? nil ?? 0)
        flagged = max(0, (try? container?.decodeIfPresent(Int.self, forKey: .flagged)) ?? nil ?? 0)
    }

    /// Every count, for the summary's range check.
    var counts: [Int] { Array(days.values) + [older, flagged] }

    /// The devices these ages cover. For `init(lastSeen:)` each device that reports a last-seen
    /// date lands in exactly one bucket (`flagged` stays 0), so this is that device count: the
    /// total a mobile stale share is taken over.
    var total: Int { days.values.reduce(0, +) + older + flagged }

    /// `stale` over `total` as a percent; nil when either is absent or `total` is 0 (unknown is
    /// not 0%). The one calculator for the stale share on every screen and rule.
    static func share(stale: Int?, of total: Int?) -> Double? {
        guard let stale, let total, total > 0 else { return nil }
        return (Double(stale) / Double(total)) * 100
    }

    /// Ages of devices last seen on `dates`, judged as of `now`; a device with no date is
    /// not counted (unknown is not stale).
    init(lastSeen dates: [Date], now: Date) {
        self.init(dates.map { (.days(max(0, StaleRule.wholeDays(from: $0, to: now))), false) })
    }
}

extension DailySummary {
    /// The share of Macs that are stale, as a percent; nil when the count or the Mac total is
    /// absent or 0.
    var staleShare: Double? { StaleAgeCounts.share(stale: staleCount, of: totalDevices) }

    /// Whether two days' stale counts compare: false when they counted different devices
    /// (`scopeBasis`), or when both recorded a rule and the rules differ, a day
    /// `TrendStore.resolvingStale` could not count again. A day written before 2.13 records no
    /// rule and compares with any on the rule alone.
    static func staleComparable(_ first: DailySummary?, _ second: DailySummary?) -> Bool {
        scopeComparable(.macs, first, second) && staleRuleComparable(first, second)
    }

    /// `staleComparable` on the rule alone, for a caller that names the two causes apart.
    static func staleRuleComparable(_ first: DailySummary?, _ second: DailySummary?) -> Bool {
        guard let one = first?.staleRule, let two = second?.staleRule else { return true }
        return (one.rule.map { $0 == two.rule } ?? false) || one == two
    }

    /// The same for the mobile stale count, by the threshold it was counted at.
    static func mobileStaleComparable(_ first: DailySummary?, _ second: DailySummary?) -> Bool {
        guard scopeComparable(.mobile, first, second) else { return false }
        guard let one = first?.mobile?.staleDays, let two = second?.mobile?.staleDays else {
            return true
        }
        return one == two
    }
}
