import Foundation

/// What the Overview's "Since last collect" section shows: the newest summary's change counts
/// and each security agent's coverage against the summary before it. Pure, so tests and demo
/// mode build it without a store.
struct OverviewChanges: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        let label: String
        let value: String
        /// The Computers list behind the count; nil for 0, not measured or no snapshot pair.
        var filter: ChangeFilter? = nil
        /// The screen the row opens without a filter (benchmark rules).
        var opens: Tab? = nil
        /// A `ChangeKind` raw value, "benchmarks" or the agent's name; never the translated label.
        var id: String

        init(label: String, value: String, filter: ChangeFilter? = nil, opens: Tab? = nil,
             id: String? = nil) {
            self.label = label
            self.value = value
            self.filter = filter
            self.opens = opens
            self.id = id ?? label
        }
    }

    /// The day of the summary the Mac counts (else the benchmark rules) come from; shown when
    /// it is not today's.
    let day: String
    let computers: ComputerChanges?
    let benchmarks: BenchmarkChanges?
    let patch: PatchChanges?
    let agents: [Row]
    /// The mobile figures against an earlier day; nil without two days that carry them.
    var mobile: MobileChanges? = nil
    /// Set by `withoutLinks()`: rows carry no `filter` or `opens`, so none leads to a device list.
    var linksRemoved = false

    /// This card with every row a plain row, for a screen that must not open a device list.
    func withoutLinks() -> OverviewChanges {
        var copy = self
        copy.linksRemoved = true
        return copy
    }

    /// This card without its mobile part, for a screen that shows Macs only; nil when nothing
    /// else is left.
    func withoutMobile() -> OverviewChanges? {
        guard computers != nil || benchmarks != nil || patch != nil else { return nil }
        var copy = self
        copy.mobile = nil
        return copy
    }

    /// A patch part from further back than one weekly scan plus a day is not shown: the scan
    /// has stopped landing, or is on hold. The mobile part has the same limit.
    static let patchMaxAgeDays = 8

    /// Each part from the newest summary that has it: Mac counts come every two days, patch
    /// scans weekly, so one summary rarely holds all three. A benchmark part from another
    /// day than the card's anchor day is not shown. With only a mobile part the card's day is
    /// that part's newer day. Nil when no summary carries a part.
    static func build(summaries: [DailySummary], format: PercentFormat) -> OverviewChanges? {
        let sorted = summaries.sorted { $0.date < $1.date }
        let computers = sorted.last { $0.changes?.computers != nil }
        let newestBenchmarks = sorted.last { $0.changes?.benchmarks != nil }
        let patch = sorted.last { $0.changes?.patch != nil }.flatMap { day in
            recent(day.parsedDate, newest: sorted.last?.parsedDate) ? day : nil
        }
        let mobile = MobileChanges.build(summaries: sorted, format: format)
        guard let day = (computers ?? newestBenchmarks ?? patch)?.date ?? mobile?.day else {
            return nil
        }
        // Rules from another day than the card's are a different comparison, not "now".
        let benchmarks = newestBenchmarks.flatMap { $0.date == day ? $0 : nil }
        let withAgents = sorted.filter { $0.securityAgentCoverage != nil }
        let agents = withAgents.count >= 2
            ? agentRows(newer: withAgents[withAgents.count - 1].securityAgentCoverage,
                        older: withAgents[withAgents.count - 2].securityAgentCoverage,
                        format: format)
            : []
        return OverviewChanges(
            day: day, computers: computers?.changes?.computers,
            benchmarks: benchmarks?.changes?.benchmarks, patch: patch?.changes?.patch,
            agents: agents, mobile: mobile)
    }

    fileprivate static func recent(_ day: Date, newest: Date?) -> Bool {
        guard let newest else { return false }
        let days = Calendar.current.dateComponents([.day], from: day, to: newest).day ?? .max
        return days <= patchMaxAgeDays
    }

    /// "41.2% → 43.0%" per agent both summaries list, sorted by name; an agent on one side
    /// only, or whose printed share did not change, is left out.
    static func agentRows(
        newer: [String: Double]?, older: [String: Double]?, format: PercentFormat
    ) -> [Row] {
        guard let newer, let older else { return [] }
        return newer.keys.sorted().compactMap { name in
            guard let now = newer[name], let before = older[name] else { return nil }
            let (was, isNow) = (format.text(before), format.text(now))
            return was == isNow ? nil : Row(label: name, value: "\(was) → \(isNow)")
        }
    }

    /// One row per Mac count; "Not measured" for a count the collect could not take.
    var computerRows: [Row] {
        guard let computers, computers.baselineUnreadable != true else { return [] }
        let kinds: [ChangeKind] = [.joined, .left, .becameStale, .noLongerStale, .fileVaultOff,
                                   .fileVaultStoppedReporting, .osChanged]
        return kinds.map { kind in
            Row(label: kind.label, value: Self.value(kind.count(in: computers)),
                filter: linksRemoved ? nil : ChangeFilter.from(computers, kind: kind),
                id: kind.rawValue)
        }
    }

    private static func value(_ count: Int?) -> String { count.map { "\($0)" } ?? L("Not measured") }

    /// Why the counts are missing, or the large-change note; nil when neither applies.
    var computerNote: String? {
        guard let computers else { return nil }
        if computers.baselineUnreadable == true {
            return Self.unreadable(computers.baselineUnreadableReason)
        }
        if let percent = computers.largeChangePercent {
            let share = PercentFormat.whole.text(Double(percent))
            return L("Large change: \(share) of the fleet joined or left. Check that the last collect finished.")
        }
        return nil
    }

    /// The patch rows, in policy failures (Mac and policy pairs); none without a part.
    var patchRows: [Row] {
        guard let patch else { return [] }
        return [ChangeKind.patchStarted, .patchNoLongerListed].map { kind in
            Row(label: kind.label,
                value: patch.baselineUnreadable == true
                    ? Self.unreadable(patch.baselineUnreadableReason)
                    : Self.value(kind.count(in: patch)),
                filter: linksRemoved ? nil : ChangeFilter.from(patch, kind: kind),
                id: kind.rawValue)
        }
    }

    /// One wording for every change row: the read limit differs by kind, so it is not named.
    static func unreadable(_ reason: ComputerChanges.UnreadableReason?) -> String {
        switch reason {
        case .tooLarge?: L("Could not be read: over the read limit")
        case .undecodable?: L("Could not be read: the file did not decode")
        case .readError?, nil: L("Could not be read")
        }
    }

    /// The scan's day when it differs from `day`; nil when its stamp does not parse.
    var patchScanDay: String? {
        guard let stamp = patch?.currentStamp,
              let date = PatchReleaseDateService.stampDate(stamp) else { return nil }
        let scanDay = SummaryJSONParser.dateFormatter.string(from: date)
        return scanDay == day ? nil : scanDay
    }

    var benchmarkRow: Row? {
        guard let benchmarks else { return nil }
        if benchmarks.baselineUnreadable == true {
            return Row(label: L("Benchmark rules newly failing"),
                       value: Self.unreadable(benchmarks.baselineUnreadableReason),
                       id: "benchmarks")
        }
        guard let newly = benchmarks.newlyFailing else { return nil }
        return Row(label: L("Benchmark rules newly failing"), value: "\(newly)",
                   opens: newly > 0 && !linksRemoved ? .complianceBenchmarks : nil,
                   id: "benchmarks")
    }
}

/// The mobile figures of the newest summary that has them against the newest earlier one that
/// does. The daily summary keeps counts, not devices, so a row is a change in a count and
/// opens no list.
struct MobileChanges: Equatable, Sendable {
    let day: String
    let earlier: String
    let rows: [OverviewChanges.Row]

    /// The `platforms` keys with the device name each row shows, in the order drawn.
    private static var platformNames: [(key: String, label: String)] {
        [("iOS", L("iPhones")), ("iPadOS", L("iPads")), ("tvOS", L("Apple TVs")),
         ("visionOS", L("Vision Pros"))]
    }

    static func build(summaries: [DailySummary], format: PercentFormat) -> MobileChanges? {
        let sorted = summaries.sorted { $0.date < $1.date }
        // Mobile figures that stopped landing (the devices are gone, or their collect fails) are
        // not "since last collect".
        guard let newer = sorted.last(where: { $0.mobile != nil }), let now = newer.mobile,
              OverviewChanges.recent(newer.parsedDate, newest: sorted.last?.parsedDate),
              let older = sorted.last(where: { $0.date < newer.date && $0.mobile != nil }),
              let was = older.mobile else { return nil }
        let since = FleetInsightInput.safeDate(older.date)
        // A figure neither day carries is one this workspace does not collect (Jamf School has
        // no jailbreak or OS-currency figure): no row. Absent on one day is checked before
        // comparability, because both comparable rules pass a day with no figure.
        func count(_ id: String, _ label: String, _ current: Int?, _ previous: Int?,
                   comparable: Bool = true) -> OverviewChanges.Row? {
            if current == nil, previous == nil { return nil }
            guard let current, let previous else {
                return .init(label: label, value: L("Not measured"), id: id)
            }
            guard comparable else { return .init(label: label, value: L("Not comparable"), id: id) }
            return .init(
                label: label,
                value: MobileFinding.changeText(current: current, previous: previous, since: since),
                id: id)
        }
        let platforms = platformNames.map { key, label -> OverviewChanges.Row? in
            guard let current = now.platforms?[key], let previous = was.platforms?[key] else {
                return nil
            }
            return count("mobile.managed.\(key)", label, current.managed, previous.managed)
        }
        let osCurrent: OverviewChanges.Row? = {
            let (id, label) = ("mobile.osCurrent", L("On current OS"))
            if now.osCurrent?.pct == nil, was.osCurrent?.pct == nil { return nil }
            guard let current = now.osCurrent?.pct, let previous = was.osCurrent?.pct else {
                return .init(label: label, value: L("Not measured"), id: id)
            }
            guard MobileSummary.osCurrentComparable(now, was) else {
                return .init(label: label, value: L("Not comparable"), id: id)
            }
            return .init(
                label: label,
                value: MobileFinding.shareChangeText(
                    current: current, previous: previous, since: since, format: format),
                id: id)
        }()
        return MobileChanges(
            day: newer.date, earlier: older.date,
            rows: ([count("mobile.managed", L("Managed devices"), now.managed, was.managed)]
                + platforms
                + [count("mobile.stale", L("Stale devices"), now.stale, was.stale,
                         comparable: DailySummary.mobileStaleComparable(newer, older)),
                   count("mobile.jailbroken", L("Jailbroken devices"), now.jailbroken,
                         was.jailbroken),
                   osCurrent]).compactMap { $0 })
    }
}
