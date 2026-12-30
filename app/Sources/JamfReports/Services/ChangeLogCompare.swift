import Foundation

/// Two days of one source's device facts, compared into the lines the change log writes for the
/// later day. Pure: it reads nothing, writes nothing and keeps nothing. Absent is never a change,
/// a key that cannot name one device on both days is left out, and the stale verdict is judged
/// under the later day's rule on both sides, so a rule change is not read as the fleet going
/// stale.
enum ChangeLogCompare {

    /// The keys a pass may keep lines for, and the key kinds it may drop lines of.
    struct Keep: Sendable, Equatable {
        var keys: Set<String>
        var kinds: Set<String>
    }

    /// The lines of day `current`: its `day` line first, then its `chg` lines and `seen` lines
    /// in key order. With no `prior` the day is a baseline and has no other line. `keep` limits
    /// the lines written (nil writes every key): a line is left out only when its key is outside
    /// `keep.keys` and its kind is in `keep.kinds`, as `ChangeLogStore` drops. `newestKeys` maps
    /// a server ID to the key it has on the pass's newest parsed day, so one device is written
    /// under one key whichever days a pass compares; without it a pair takes `current`'s key.
    static func compare(
        prior: DayFacts?, current: DayFacts, keep: Keep?, rule: StaleRule?,
        by: WrittenBy = .collect, newestKeys: [String: String]? = nil
    ) -> [ChangeLogLine] {
        var day = DayLine(
            d: current.day, s: current.source, st: .baseline, by: by, file: current.file,
            cfile: current.complianceFile, rep: current.repeatedKeys.count,
            lookupUnread: current.lookupUnread > 0 ? current.lookupUnread : nil)
        guard let prior else { return [.day(day)] }
        let keys = KeyMap(prior: prior, current: current, newest: newestKeys)
        day.rekeyed = keys.pairs
        if identifiersDiffer(prior, current, pairs: keys.pairs) {
            day.st = .notCompared
            day.why = "identifiersDiffer"
            return [.day(day)]
        }
        let was = prior.remapped(keys.prior), now = current.remapped(keys.current)
        let written: (String) -> Bool = { key in
            guard let keep, keep.kinds.contains(ChangeLogFacts.keyKind(key)) else { return true }
            return keep.keys.contains(key)
                || keys.originals(of: key).contains(where: keep.keys.contains)
        }
        let joined = Set(now.devices.keys).subtracting(was.devices.keys)
            .subtracting(was.repeatedKeys)
        let left = Set(was.devices.keys).subtracting(now.devices.keys)
            .subtracting(now.repeatedKeys)
        var changes = factChanges(was, now, day: current.day).filter { written($0.k) }
        if let rule {
            day.rule = ruleKey(rule, source: current.source)
            changes += staleChanges(was, now, rule: rule, day: current.day).filter { written($0.k) }
        }
        changes.sort { ($0.k, $0.f.rawValue) < ($1.k, $1.f.rawValue) }
        day.st = .compared
        day.prior = prior.day
        day.n = Set(was.devices.keys).intersection(now.devices.keys).count
        day.joined = joined.count
        day.left = left.count
        day.large = SnapshotFleetDrift.largeChangePercent(
            moved: joined.count + left.count, currentCount: now.devices.count,
            priorCount: was.devices.count) != nil
        let seen = joined.filter(written).sorted().map {
            ChangeLogLine.seen(SeenLine(d: current.day, s: current.source, k: $0))
        }
        return [.day(day)] + changes.map(ChangeLogLine.change) + seen
    }

    /// A day that could not be compared: the reason is the stored `why`, and `file` names the
    /// snapshot (the legacy file, for `legacyLayout`).
    static func notCompared(
        _ why: NotComparedWhy, source: DeviceSource, day: String, file: String,
        cfile: String? = nil, by: WrittenBy = .collect
    ) -> ChangeLogLine {
        var file = file
        if case .legacyLayout(let legacy) = why { file = legacy }
        return .day(DayLine(
            d: day, s: source, st: .notCompared, why: why.why, by: by, file: file, cfile: cfile))
    }

    /// What a pass may remove, or nil when it may remove nothing: only when `current` was
    /// compared with `prior`, neither day is `large`, and `prior`'s own day line is `compared`
    /// or `baseline` (a prior no pass recorded, or recorded as not compared, removes nothing).
    /// A key repeated on either day stays, and a kind is droppable only when both days have it.
    static func keep(
        prior: DayFacts, current: DayFacts, currentDay: DayLine, priorDay: DayLine?,
        newestKeys: [String: String]? = nil
    ) -> Keep? {
        guard currentDay.st == .compared, currentDay.large != true, let priorDay,
              priorDay.st == .compared || priorDay.st == .baseline, priorDay.large != true
        else { return nil }
        let map = KeyMap(prior: prior, current: current, newest: newestKeys)
        var keys = Set(prior.devices.keys).union(current.devices.keys)
            .union(prior.repeatedKeys).union(current.repeatedKeys)
        keys.formUnion(map.prior.values)
        keys.formUnion(map.current.values)
        return Keep(
            keys: keys, kinds: Set(prior.keyKinds.keys).intersection(current.keyKinds.keys))
    }

    /// Older key to the newer key of every device a pair names (one non-empty server ID under an
    /// `id:` key on one day and another kind of key on the other): what `ChangeLogEdits.rekey`
    /// rewrites. Found whether or not the day was compared, since a pair is one device either way.
    static func rekeys(
        prior: DayFacts, current: DayFacts, newestKeys: [String: String]? = nil
    ) -> [String: String] {
        KeyMap(prior: prior, current: current, newest: newestKeys).prior
    }

    /// A day's keys by server ID; an ID two keys share names no device.
    static func keysByServerID(_ day: DayFacts) -> [String: String] {
        var found: [String: String] = [:], shared: Set<String> = []
        for (key, id) in day.serverIDs where day.devices[key] != nil {
            if found[id] != nil { shared.insert(id) }
            found[id] = key
        }
        return found.filter { !shared.contains($0.key) }
    }

    // MARK: - Keys

    /// More than half of the keys changed kind between the days, counted on the raw keys before
    /// any mapping: a server ID that is an `id:` key on one day and not on the other, or the
    /// swing in `id:` keys when the rows carry no server ID.
    private static func identifiersDiffer(
        _ prior: DayFacts, _ current: DayFacts, pairs: Int
    ) -> Bool {
        func idKeys(_ day: DayFacts) -> Int { day.keyKinds["id"] ?? 0 }
        func total(_ day: DayFacts) -> Int { day.keyKinds.values.reduce(0, +) }
        let flipped = max(pairs, abs(idKeys(current) - idKeys(prior)))
        return flipped * 2 > max(total(prior), total(current))
    }

    private static func isID(_ key: String) -> Bool { key.hasPrefix("id:") }

    /// Each day's keys that move to another key because one server ID names one device, and how
    /// many server IDs the two days hold under a different kind of key.
    private struct KeyMap {
        var prior: [String: String] = [:]
        var current: [String: String] = [:]
        var pairs = 0

        init(prior before: DayFacts, current now: DayFacts, newest: [String: String]?) {
            let old = ChangeLogCompare.keysByServerID(before)
            let new = ChangeLogCompare.keysByServerID(now)
            for (id, key) in new {
                if let other = old[id], other != key, isID(other) != isID(key) { pairs += 1 }
            }
            func target(_ id: String) -> String? {
                if let key = newest?[id] { return key }
                guard let after = new[id], let was = old[id], after != was,
                      isID(after) != isID(was) else { return nil }
                return after
            }
            func moves(_ ids: [String: String], on day: DayFacts) -> [String: String] {
                var moved: [String: String] = [:]
                for (id, key) in ids {
                    guard let key2 = target(id), key2 != key, isID(key2) != isID(key),
                          day.devices[key2] == nil, !day.repeatedKeys.contains(key2)
                    else { continue }
                    moved[key] = key2
                }
                return moved
            }
            prior = moves(old, on: before)
            current = moves(new, on: now)
        }

        /// The keys a mapped key stands for on the two days.
        func originals(of key: String) -> [String] {
            prior.filter { $0.value == key }.map(\.key) + current.filter { $0.value == key }
                .map(\.key)
        }
    }

    // MARK: - What changed

    /// Every fact both days report, when its value differs.
    private static func factChanges(_ prior: DayFacts, _ current: DayFacts, day: String)
        -> [ChangeLine] {
        var lines: [ChangeLine] = []
        for (key, was) in prior.devices {
            guard let now = current.devices[key] else { continue }
            for (fact, a) in was {
                guard let b = now[fact], a != b else { continue }
                lines.append(ChangeLine(d: day, s: current.source, k: key, f: fact, a: a, b: b))
            }
        }
        return lines
    }

    /// The stale verdict of each device on both days, judged under `rule` at each day's own
    /// snapshot date; a device with no date to judge on either day is not compared.
    private static func staleChanges(
        _ prior: DayFacts, _ current: DayFacts, rule: StaleRule, day: String
    ) -> [ChangeLine] {
        var lines: [ChangeLine] = []
        for (key, was) in prior.staleInputs {
            guard let now = current.staleInputs[key],
                  let a = isStale(was, rule: rule, at: prior.snapshotDate),
                  let b = isStale(now, rule: rule, at: current.snapshotDate), a != b
            else { continue }
            lines.append(ChangeLine(
                d: day, s: current.source, k: key, f: .stale, a: a ? "stale" : "fresh",
                b: b ? "stale" : "fresh"))
        }
        return lines
    }

    /// Macs by the full rule, mobile and School by `rule.days` alone (the same checks the
    /// Devices list makes); nil when a mobile or School device has no date.
    static func isStale(_ inputs: DayStaleInputs, rule: StaleRule, at date: Date) -> Bool? {
        switch inputs {
        case .mac(let inputs, let binaryMissing):
            return rule.isStale(inputs, binaryMissing: binaryMissing, judging: .now(date))
        case .mobile(let lastSeen?):
            return MobileSummary.isStale(lastSeen: lastSeen, staleDays: rule.days, now: date)
        case .school(let lastCheckin?):
            return SchoolFleetService.isStale(
                lastCheckin: lastCheckin, atDays: rule.days, now: date)
        case .mobile, .school:
            return nil
        }
    }

    /// The rule as the `day` line stores it: a Mac's days and basis, others' days alone.
    private static func ruleKey(_ rule: StaleRule, source: DeviceSource) -> String {
        source == .jamfProComputer ? RecordedStaleRule(rule).key : "\(rule.days)d"
    }
}

extension DayFacts {
    /// The facts with the keys in `moves` renamed.
    fileprivate func remapped(_ moves: [String: String]) -> DayFacts {
        guard !moves.isEmpty else { return self }
        var facts = self
        for (old, new) in moves {
            facts.devices[new] = facts.devices.removeValue(forKey: old)
            facts.staleInputs[new] = facts.staleInputs.removeValue(forKey: old)
            facts.serverIDs[new] = facts.serverIDs.removeValue(forKey: old)
        }
        return facts
    }
}
