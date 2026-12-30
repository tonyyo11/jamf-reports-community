import Foundation
import Synchronization

/// Every day's stale counts under today's `thresholds.stale_device_days` and `stale_basis`, so
/// a changed rule reaches past days instead of stepping the series. A day's own `staleAges`
/// answer any threshold on its basis; a day on another basis is measured again from the
/// `device-compliance` snapshot its summary read, when that snapshot is kept and gives back
/// the count the day recorded, else it keeps what it recorded, and a recorded rule that
/// differs is a definition change. Days are counted again from the newest back until one
/// cannot be, so the series changes definition once. A day written before 2.13 records no
/// rule: it counts as measured under the first rule a later day records (the rule in force at
/// the upgrade), so the upgrade alone moves no history. A day that records a fleet scope is
/// never measured again from a snapshot, which holds every Mac: its own `staleAges` are
/// already over the devices it counted and answer a new threshold, and a day on any other
/// basis keeps what it recorded.
extension TrendStore {
    /// The rule a summary's stale count is read under: the workspace's, on Jamf School the
    /// threshold alone, since School counts the last check-in only.
    nonisolated static func staleRule(for config: ReportConfig?, profile: String) -> StaleRule {
        let rule = config?.staleRule ?? StaleRule(days: 30)
        let school = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        return school ? StaleRule(days: rule.days) : rule
    }

    /// `resolvingStale(_:rule:dataDir:)` for `profile`, with its config and data folder. A
    /// config.yaml that is there but does not load leaves every day as recorded: its rule is
    /// unknown, and the defaults would recount history under a rule nobody set.
    nonisolated static func resolvingStale(
        _ summaries: [DailySummary], profile: String
    ) -> [DailySummary] {
        guard summaries.contains(where: { $0.staleCount != nil || $0.mobile?.stale != nil })
        else { return summaries }
        // The Active walk needs no rule, so a day it cannot recount still gets it.
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            return endingTheDatedRun(summaries)
        }
        let file = workspace.appendingPathComponent("config.yaml")
        // `loadIfPresent`: nil only for no file; a file that does not load, a dangling link
        // included, leaves history as recorded.
        let config: ReportConfig?
        do { config = try ConfigLoader.loadIfPresent(from: file) } catch {
            return endingTheDatedRun(summaries)
        }
        return resolvingStale(
            summaries, rule: staleRule(for: config, profile: profile),
            dataDir: WorkspacePaths.dataDirOrLog(for: profile, category: .report),
            computersMaxAgeHours: ReportConfig.cacheAgeHours(config))
    }

    /// `summaries` with each stale count under `rule`, where the day can be counted again. On
    /// the main thread only ages already measured are used, so a screen never waits on a
    /// snapshot; the loads off it measure the rest. Days are counted again from the newest
    /// back, and the first that cannot be ends it: every older day keeps what it recorded,
    /// so the series changes definition once, not on every day a snapshot was missing.
    nonisolated static func resolvingStale(
        _ summaries: [DailySummary], rule: StaleRule, dataDir: URL?,
        computersMaxAgeHours: Int = JamfCLIConfig.defaultMaxCacheAgeHours,
        budget: TimeInterval? = nil
    ) -> [DailySummary] {
        let oldestFirst = summaries.sorted { $0.date < $1.date }
        let upgradeRule = upgradeStaleRule(summaries)
        // Nothing records a rule yet: every day was counted under the rule in force.
        let recorded: (DailySummary) -> StaleRule = { $0.staleRule?.rule ?? upgradeRule ?? rule }
        var expected: [String: ExpectedStale] = [:]
        for summary in summaries {
            guard let count = summary.staleCount, recorded(summary) != rule,
                  summary.fleetScope == nil, !sameBasis(summary, rule) else { continue }
            expected[summary.date] = ExpectedStale(
                rule: recorded(summary), count: count, source: summary.staleSource)
        }
        let budget = budget ?? (Thread.isMainThread ? 0 : staleMeasureBudget)
        let measured = dataDir.map {
            snapshotStaleAges(
                days: Set(expected.keys), rule: rule, dataDir: $0, budget: budget,
                computersMaxAgeHours: computersMaxAgeHours, expected: expected)
        } ?? [:]
        var recounted: [String: DailySummary] = [:]
        for summary in oldestFirst.reversed() {
            guard summary.staleCount != nil, recorded(summary) != rule else { continue }
            let ages = sameBasis(summary, rule) ? nil : measured[summary.date]
            guard sameBasis(summary, rule) || ages != nil,
                  let day = summary.recountingStale(under: rule, ages: ages) else { break }
            recounted[summary.date] = day
        }
        let mobileDays = upgradeMobileStaleDays(oldestFirst)
        return endingTheDatedRun(summaries.map { summary in
            var resolved = summary
            if let day = recounted[summary.date] {
                resolved = day
            } else if recorded(summary) != rule, let upgradeRule {
                // Not counted again: it shows as counted under another rule.
                resolved = summary.assumingStaleRule(upgradeRule)
            }
            if let mobileDays { resolved = resolved.assumingMobileStaleDays(mobileDays) }
            return resolved.recountingMobileStale(atDays: rule.days) ?? resolved
        })
    }

    /// Active reads `dated` from the newest day back until the first day with a stale count
    /// that cannot say; every day older than it then reads `notStale` (its Active split
    /// cleared), so the series changes definition once, even when development-build days sit
    /// between backfilled ones. It reads no snapshot and moves no stale figure: only the three
    /// Active fields of `staleAges` are cleared. A scoped day is covered, which the recount
    /// skips.
    nonisolated static func endingTheDatedRun(_ summaries: [DailySummary]) -> [DailySummary] {
        var resolved = summaries
        var ended = false
        for index in summaries.indices.sorted(by: { summaries[$0].date > summaries[$1].date }) {
            guard summaries[index].staleCount != nil else { continue }
            if ended {
                resolved[index] = summaries[index].withoutActivity()
            } else if summaries[index].activeDefinition == .notStale {
                ended = true
            }
        }
        return resolved
    }

    /// The threshold the first day that records one counted mobile devices under: a mobile
    /// stale count from before 2.13 records none and is taken to be under it, as the Mac count
    /// is under `upgradeRule`.
    private nonisolated static func upgradeMobileStaleDays(_ oldestFirst: [DailySummary]) -> Int? {
        oldestFirst.lazy.compactMap { $0.mobile?.staleDays }.first
    }

    /// True when the day's own ages are on `rule`'s basis.
    private nonisolated static func sameBasis(_ summary: DailySummary, _ rule: StaleRule) -> Bool {
        summary.staleAges != nil && summary.staleRule?.rule?.basis == rule.basis
    }

    /// The longest one load spends measuring days again; the rest wait for the next load,
    /// keeping what they recorded meanwhile.
    nonisolated static let staleMeasureBudget: TimeInterval = 10

    /// The rule a day written before 2.13 is taken to have been counted under: the one the
    /// oldest summary that records a rule records, the rule in force at the upgrade. The
    /// recount reads it and the history backfill stamps it, so the two never disagree.
    nonisolated static func upgradeStaleRule(_ summaries: [DailySummary]) -> StaleRule? {
        summaries.filter { $0.staleRule != nil }.min { $0.date < $1.date }?.staleRule?.rule
    }

    /// What a day recorded: the rule, the count, and the snapshot and instant it was measured
    /// at when the summary names them.
    struct ExpectedStale: Sendable {
        let rule: StaleRule
        let count: Int
        var source: StaleSource?
    }

    /// The Macs by stale age under `rule` for each of `days`, from the snapshot the summary
    /// writer read that day. A day whose summary names its snapshot (`StaleSource`, 2.13) is
    /// measured from that file at the instant it records; otherwise from the newest
    /// `device-compliance` snapshot stamped by the end of the day and no more than
    /// `jamf_cli.max_cache_age_hours` older (`computersMaxAgeHours`; 0 or less is no limit),
    /// judged as of its stamp. Without a recorded instant, an earlier day's snapshot stands in
    /// only while both rules count the check-in alone, which a row's own day count answers; a
    /// rule that counts the inventory or contact date was aged against the summary's write
    /// time, so it takes a snapshot of that day. A rule that counts those dates also needs a
    /// `computers` snapshot no older than the cache age before the instant, else the day is
    /// left out, never measured on the check-in alone. A day in `expected` takes only a
    /// snapshot that, under the rule the day recorded, gives the count it recorded, so a
    /// snapshot or measurement the writer did not use never recounts it. Each measurement is
    /// made once per Mac (`StaleAgesStore`).
    nonisolated static func snapshotStaleAges(
        days: Set<String>, rule: StaleRule, dataDir: URL,
        budget: TimeInterval = staleMeasureBudget,
        computersMaxAgeHours: Int = JamfCLIConfig.defaultMaxCacheAgeHours,
        expected: [String: ExpectedStale] = [:]
    ) -> [String: StaleAgeCounts] {
        measureStaleDays(
            days: days, rule: rule, dataDir: dataDir, budget: budget,
            computersMaxAgeHours: computersMaxAgeHours, expected: expected).ages
    }

    /// The dated snapshots of every spelling the report is saved under, oldest first: a day saved
    /// as `computers-list` or `device_compliance` is measured, as the report reads it.
    nonisolated static func datedSnapshots(
        acrossSpellingsOf kind: String, in dataDir: URL
    ) -> [(url: URL, date: Date)] {
        CoreDashboard.snapshotCandidates(names: CoreDashboard.spellings(of: kind), dataDir: dataDir)
            .filter { $0.pathExtension.lowercased() == "json" }
            .filter(FileManager.isSelectableSnapshot)
            .compactMap { url in
                CloudStorage.trustedSnapshotTimestamp(of: url).map { (url: url, date: $0) }
            }
            .sorted { $0.date < $1.date }
    }

    /// A compliance snapshot to count a day from, judged at `judgedAt`, with the `computers`
    /// file the day names.
    private struct Candidate {
        let url: URL
        let date: Date
        let judgedAt: Date
        var computers: String?
    }

    /// `snapshotStaleAges`, and whether every day was tried: false when the budget ran out or
    /// `shouldStop` answered first.
    nonisolated static func measureStaleDays(
        days: Set<String>, rule: StaleRule, dataDir: URL,
        budget: TimeInterval = staleMeasureBudget,
        computersMaxAgeHours: Int = JamfCLIConfig.defaultMaxCacheAgeHours,
        expected: [String: ExpectedStale] = [:], shouldStop: () -> Bool = { false }
    ) -> (ages: [String: StaleAgeCounts], finished: Bool) {
        guard !days.isEmpty else { return ([:], true) }
        let snapshots = datedSnapshots(acrossSpellingsOf: "device-compliance", in: dataDir)
        guard !snapshots.isEmpty else { return ([:], true) }
        let computers = rule.needsComputers || expected.values.contains { $0.rule.needsComputers }
            ? datedSnapshots(acrossSpellingsOf: "computers", in: dataDir) : []
        let store = StaleAgesStore(dataDir: dataDir)
        store.keepOnly(
            snapshotPaths: Set(snapshots.map { StaleAgesStore.relativePath($0.url, in: dataDir) }))
        let started = Date()
        var outOfTime = false
        // `named` is the `computers` file the day says it was counted from.
        func ages(
            _ snapshot: (url: URL, date: Date), under rule: StaleRule, at instant: Date,
            named: String?
        ) -> StaleAgeCounts? {
            // The named file while it is listed, past the cache limit or not, since the writer
            // took it; else the newest at `instant` within the limit.
            let computersFile = rule.needsComputers
                ? computers.last { $0.url.lastPathComponent == named }
                    ?? computers.last { $0.date <= instant
                        && within(computersMaxAgeHours, from: $0.date, to: instant) }
                : nil
            if rule.needsComputers, computersFile == nil { return nil }
            // A day that names its file was counted to `measuredAt`, a date after it being 0
            // days; an older day keeps the reading it was saved under.
            let judging = named == nil ? JudgingDate.now(instant) : .file(instant, run: started)
            func keyed(_ version: Int?) -> String {
                StaleAgesStore.key(
                    snapshot.url, computers: computersFile?.url, basis: rule.basis, in: dataDir,
                    at: instant == snapshot.date ? nil : instant, dated: named != nil,
                    version: version)
            }
            let key = keyed(StaleAgesStore.version)
            if let hit = store.entry(key) { return hit }
            var servedIfUnread: StaleAgeCounts? = nil
            // An entry under the key from before versions began is measured again while there is
            // time, so a cached measurement of an older shape never pins a day to `notStale`;
            // with none left, or when the read fails, it serves as it is.
            // One that says the file can never be used is not served: a later build may read it.
            if let older = store.entry(keyed(nil)), let old = older {
                servedIfUnread = old
                if shouldStop() {
                    outOfTime = true
                    return nil
                }
                if Date().timeIntervalSince(started) >= budget { return old }
            }
            guard Date().timeIntervalSince(started) < budget, !shouldStop() else {
                outOfTime = true
                return nil
            }
            let measured = measure(
                snapshot, computers: computersFile?.url, rule: rule, judging: judging,
                dataDir: dataDir)
            // nil: a read failed, which a later load may not; record nothing so it retries.
            guard let outcome = measured else { return servedIfUnread }
            store.record(key, outcome)
            store.forget(keyed(nil))
            return outcome
        }
        var measured: [String: StaleAgeCounts] = [:]
        // Newest days first, so a load that runs out of time has the recent history.
        for day in days.sorted(by: >) {
            guard let start = SummaryJSONParser.dateFormatter.date(from: day),
                  let end = Calendar.current.date(byAdding: .day, value: 1, to: start)
            else { continue }
            let check = expected[day]
            var candidates: [Candidate]
            if let source = check?.source,
               let named = snapshots.last(where: { $0.url.lastPathComponent == source.snapshot }) {
                candidates = [Candidate(
                    url: named.url, date: named.date, judgedAt: source.measuredAt,
                    computers: source.computers)]
            } else {
                let carries = !rule.needsComputers && check?.rule.needsComputers != true
                candidates = snapshots.reversed().filter { snapshot in
                    snapshot.date < end
                        && (carries ? within(computersMaxAgeHours, from: snapshot.date, to: end)
                            : snapshot.date >= start)
                }.map { Candidate(url: $0.url, date: $0.date, judgedAt: $0.date) }
            }
            for candidate in candidates {
                let snapshot = (url: candidate.url, date: candidate.date)
                guard let found = ages(
                    snapshot, under: rule, at: candidate.judgedAt, named: candidate.computers)
                else {
                    if outOfTime { break }
                    continue
                }
                if let check {
                    let reproduced = check.rule.basis == rule.basis
                        ? found
                        : ages(
                            snapshot, under: check.rule, at: candidate.judgedAt,
                            named: candidate.computers)
                    guard reproduced?.count(atDays: check.rule.days) == check.count else {
                        if outOfTime { break }
                        continue
                    }
                }
                measured[day] = found
                break
            }
            if outOfTime { break }
        }
        store.save()
        return (measured, !outOfTime)
    }

    /// True when `earlier` is no more than `hours` before `later`; 0 or less is no limit.
    nonisolated static func within(
        _ hours: Int, from earlier: Date, to later: Date
    ) -> Bool {
        hours <= 0 || later.timeIntervalSince(earlier) <= Double(hours) * 3_600
    }

    /// `.some(ages)` or `.some(nil)` for a file that will never be usable (it does not decode,
    /// or is over the read limit), both worth recording; nil when a read failed for a reason
    /// that may pass (an evicted or busy file), which must be tried again.
    private nonisolated static func measure(
        _ snapshot: (url: URL, date: Date), computers: URL?, rule: StaleRule,
        judging: JudgingDate, dataDir: URL
    ) -> StaleAgeCounts?? {
        let read = BoundedFile.readLoggedResult(
            snapshot.url, inside: dataDir, category: .report, record: false)
        guard case .success(let data) = read else { return refusedForGood(read) }
        // A `null` file is passed over for an earlier snapshot, as one that does not decode is,
        // instead of pinning the day to zero stale; `[]` stays a measured zero.
        guard let rows = try? JSONDecoder().decode(
            [DeviceComplianceRow].self, from: data.unwrappingResults)
        else { return .some(nil) }
        var index: ComputerDateIndex?
        if let computers {
            let computersRead = BoundedFile.readLoggedResult(
                computers, inside: dataDir, category: .report, record: false)
            guard case .success(let computersData) = computersRead else {
                return refusedForGood(computersRead)
            }
            guard let parsed = ComputerDateIndex(snapshot: computersData) else { return .some(nil) }
            index = parsed
        }
        return .some(
            StaleAgeCounts.measure(rows, rule: rule, computers: index, judging: judging).ages)
    }

    private nonisolated static func refusedForGood(
        _ read: Result<Data, BoundedFile.Failure>
    ) -> StaleAgeCounts?? {
        if case .failure(.tooLarge) = read { return .some(nil) }
        return nil
    }
}

/// This Mac's memory of each snapshot's ages, in Application Support (never the workspace,
/// which other Macs may share), one file per data folder. A snapshot never changes once
/// written, so an entry keyed by its name and size stays right; `nil` records a file that
/// can never be used (undecodable or over the read limit), which is not retried. A read that
/// failed is not recorded. Counts only, never a device.
final class StaleAgesStore: @unchecked Sendable {
    /// What a measurement holds: 2 added the active overlays, 3 keyed a file by its path under
    /// the data folder, not its name, 4 reads a list in its envelope, which 3 recorded as a file
    /// that can never be used. An entry under another version is not read as current and
    /// a load forgets it (`keepOnly`); a change to `StaleAgeCounts` that old entries cannot
    /// answer bumps it. The unversioned key (`version: nil`) is the one before versions began
    /// and is the only older key a load still reads, so the next bump names its own predecessor.
    /// An entry of either older key for a file in a kind folder names it by its name alone, so it
    /// matches no key now and the day is measured again once.
    static let version = 4

    private static let memory = Mutex<[String: [String: StaleAgeCounts?]]>([:])
    private let file: URL
    private var entries: [String: StaleAgeCounts?]
    private var changed = false
    private var keptNames: Set<String>?
    /// Keys this load dropped: `save` removes them from what another load of the folder holds
    /// too, as the merge never deletes.
    private var forgotten = Set<String>()
    /// Keys this load measured. `save` merges only these over memory, so a key another load
    /// forgot does not come back through the entries this load read at `init`.
    private var recorded = Set<String>()

    init(dataDir: URL) {
        let file = AppSupport.directory().appendingPathComponent("stale-ages", isDirectory: true)
            .appendingPathComponent(PerMacStoreKey.forDataDir(dataDir) + ".json")
        self.file = file
        if let held = Self.memory.withLock({ $0[file.path] }) {
            entries = held
        } else {
            entries = (try? BoundedFile.read(
                file, limit: BoundedFile.deviceDetailLimit, followSymlinks: false))
                .flatMap { try? JSONDecoder().decode([String: StaleAgeCounts?].self, from: $0) }
                // An entry with a count out of range is measured again, never summed.
                .map { $0.filter { $0.value?.countsAreInRange ?? true } }
                ?? [:]
        }
    }

    /// `url`'s path under `dataDir` (its own full path when it is not under it): a nested
    /// snapshot and a flat one of the same name are two files, so two keys.
    static func relativePath(_ url: URL, in dataDir: URL) -> String {
        let base = dataDir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    static func key(
        _ snapshot: URL, computers: URL?, basis: [StaleBasis], in dataDir: URL,
        at instant: Date? = nil, dated: Bool = false, version: Int? = StaleAgesStore.version
    ) -> String {
        func part(_ url: URL?) -> String {
            guard let url else { return "" }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            return "\(relativePath(url, in: dataDir)):\(size)"
        }
        // A measurement at another instant than the snapshot's stamp is its own entry.
        let when = instant.map { "|@\(Int($0.timeIntervalSince1970))" } ?? ""
        let tag = version.map { "|v\($0)" } ?? ""
        // The same files at the same instant count differently when the day names its file.
        let mode = dated ? "|dated" : ""
        return [part(snapshot), part(computers), basis.map(\.rawValue).joined(separator: ",")]
            .joined(separator: "|") + tag + when + mode
    }

    func entry(_ key: String) -> StaleAgeCounts?? { entries[key] }

    /// Forgets the entries of snapshots that are gone (retention moved them) and those of an
    /// earlier version, which name a file by its name alone, so the file holds at most one
    /// entry per kept snapshot and basis.
    func keepOnly(snapshotPaths paths: Set<String>) {
        keptNames = paths
        let kept = entries.filter { key, _ in Self.retains(key, paths: paths) }
        if kept.count != entries.count {
            entries = kept
            changed = true
        }
    }

    /// A key of a kept snapshot that no earlier version wrote: the file and the process's memory
    /// both drop the rest.
    private static func retains(_ key: String, paths: Set<String>) -> Bool {
        paths.contains(String(key.prefix { $0 != ":" })) && !isOfEarlierVersion(key)
    }

    /// A key that carries a version tag below the current one. The unversioned key carries none
    /// and is read as before.
    private static func isOfEarlierVersion(_ key: String) -> Bool {
        guard let tag = key.split(separator: "|").first(where: {
            $0.hasPrefix("v") && Int($0.dropFirst()) != nil
        }) else { return false }
        return (Int(tag.dropFirst()) ?? version) < version
    }

    func record(_ key: String, _ ages: StaleAgeCounts?) {
        entries[key] = .some(ages)
        recorded.insert(key)
        forgotten.remove(key)
        changed = true
    }

    /// Drops an entry a newer measurement replaced.
    func forget(_ key: String) {
        forgotten.insert(key)
        recorded.remove(key)
        guard entries.removeValue(forKey: key) != nil else { return }
        changed = true
    }

    /// Writes what this load measured, merged over what another load of the same data folder
    /// saved meanwhile (this load wins per key it measured), so overlapping loads do not drop
    /// each other's entries. A failed write only costs measuring again.
    func save() {
        let merged = Self.memory.withLock { held -> [String: StaleAgeCounts?] in
            var all = held[file.path] ?? entries
            for key in recorded { all[key] = entries[key] }
            for key in forgotten { all.removeValue(forKey: key) }
            if let keptNames {
                all = all.filter { key, _ in Self.retains(key, paths: keptNames) }
            }
            held[file.path] = all
            return all
        }
        entries = merged
        guard changed, let data = try? JSONEncoder().encode(merged) else { return }
        do {
            try AutomationStateFile.write(data, to: file)
        } catch {
            AppLogger.report.notice("stale ages not kept on this Mac: \(error.englishDescription)")
        }
    }
}
