import Foundation

/// One pass's change log state: the edits collected so far, written by `flush` and nowhere
/// else. `newest` and `serverIDs` hold the newest day the pass parsed per source and its server
/// IDs by key, which a history build reads to write one device under one key.
struct ChangeLogPass: Sendable {
    var edits = ChangeLogEdits()
    var newest: [DeviceSource: DayFacts] = [:]
    var serverIDs: [DeviceSource: [String: String]] = [:]
    /// The local day this pass retried `read_error` days on, written to `mark.retryDay`.
    var retryDay: String?
    /// The local day of the whole-log removal scan this pass asked for (`edits.scanAllMonths`),
    /// written to `mark.scanDay` only once `apply` succeeded, so a scan that failed is tried again.
    var scanDay: String?

    /// One `apply` for what the pass collected since the last flush, then the mark's days.
    /// The workspace folder is checked first: removing a workspace does not take the tick lock,
    /// and `apply` would make the log folder again.
    mutating func flush(_ store: ChangeLogStore) throws {
        guard let folder = ProfileService.workspaceURL(for: store.workspace),
              FileManager.default.fileExists(atPath: folder.path)
        else { throw ChangeLogStoreError.workspaceGone }
        try store.apply(edits)
        if retryDay != nil || scanDay != nil {
            var mark = store.mark ?? ChangeLogMark(
                workspace: store.workspace, dataDir: PerMacStoreKey.resolvedPath(store.dataDir))
            if let day = retryDay { mark.retryDay = day }
            if let day = scanDay { mark.scanDay = day }
            try store.write(mark)
        }
        edits.add = [:]
        edits.replaceDays = []
        edits.rekey = [:]
        edits.horizon = [:]
        edits.scanAllMonths = false
        retryDay = nil
        scanDay = nil
    }
}

extension ReportEngine {

    // MARK: - The collect writer

    /// What one pass shares across sources.
    private struct ChangeLogContext {
        let dataDir: URL
        let policy: SecurityControlPolicy
        /// The stale rule a day is judged under: today's at collect, the day's own recorded one
        /// in the history build; nil writes no stale line.
        let rule: @Sendable (DeviceSource, String) -> StaleRule?
        let maxCacheAgeHours: Int
        let skipAboveBytes: Int?
        let today: String
        let markedRetryDay: String?
        let by: WrittenBy
    }

    /// The newest earlier day a comparison read, kept so the next older day does not read it again.
    private struct CarriedDay {
        let day: String
        let facts: DayFacts
    }

    private struct ChangeLogTally {
        var compared = 0
        var baseline = 0
        var notCompared = 0
        var changes = 0
        var unlisted: [String] = []
    }

    /// The month files read so far in a pass, each read once; one that could not be read is
    /// warned about once and stays unread.
    private struct ChangeLogMonths {
        let store: ChangeLogStore
        private var read: [String: [ChangeLogLine]] = [:]
        private var failed: Set<String> = []

        init(store: ChangeLogStore) { self.store = store }

        /// Forgets what was read, after a flush wrote the months.
        mutating func refresh() {
            read = [:]
            failed = []
        }

        /// The lines of the month `day` is in; nil when that month could not be read.
        mutating func lines(
            ofDay day: String, onLine: @Sendable (CLIBridge.LogLine) -> Void
        ) -> [ChangeLogLine]? {
            let month = String(day.prefix(7))
            if let found = read[month] { return found }
            guard !failed.contains(month) else { return nil }
            switch store.lines(month: month) {
            case .success(let loaded):
                read[month] = loaded.lines
                return loaded.lines
            case .failure(let failure):
                failed.insert(month)
                onLine(.init(timestamp: Date(), level: .warn, text:
                    "[warn] change log: month \(month) could not be read (\(failure.text)), "
                    + "so its sources were not compared"))
                return nil
            }
        }
    }

    /// Today's comparison for each source and the prune step; writes no month until `flush`.
    /// Per source it compares the newest selectable day with the newest earlier day that reads,
    /// unless that day already has a `day` line for the same files; a day that could not be
    /// compared gets a `day` line saying why.
    static func recordChangeLog(
        workspace: String, dataDir: URL, sources: [DeviceSource], policy: SecurityControlPolicy,
        staleRule: StaleRule, maxCacheAgeHours: Int, skipAboveBytes: Int?, now: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> ChangeLogPass {
        let store = ChangeLogStore(dataDir: dataDir, workspace: workspace)
        let context = ChangeLogContext(
            dataDir: dataDir, policy: policy, rule: { _, _ in staleRule },
            maxCacheAgeHours: maxCacheAgeHours, skipAboveBytes: skipAboveBytes,
            today: ChangeLogLine.dayString(now), markedRetryDay: store.mark?.retryDay,
            by: .collect)
        var pass = ChangeLogPass()
        var tally = ChangeLogTally()
        var carry: [DeviceSource: CarriedDay] = [:]
        var months = ChangeLogMonths(store: store)
        var listed = false
        for source in sources {
            guard let days = ChangeLogFacts.snapshotDays(source, in: dataDir) else {
                tally.unlisted.append(source.rawValue)
                continue
            }
            listed = true
            // The oldest kept day: an earlier line goes, and an empty folder sets none.
            if let oldest = days.first { pass.edits.horizon[source] = oldest }
            guard let newest = days.last else { continue }
            recordDay(
                source, day: newest, earlier: days.dropLast(), context: context,
                months: &months, pass: &pass, tally: &tally, carry: &carry, onLine: onLine)
        }
        if listed { removeMovedChangeLogs(store, workspace: workspace, onLine: onLine) }
        logChangeLog(tally, onLine: onLine)
        return pass
    }

    /// Writes the pass; a failure is logged, never thrown into the collect. False when nothing
    /// more should be written this pass. A removal scan that did not land is asked for again.
    @discardableResult
    static func flushChangeLog(
        _ pass: inout ChangeLogPass, workspace: String, dataDir: URL,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> Bool {
        do {
            try pass.flush(ChangeLogStore(dataDir: dataDir, workspace: workspace))
            return true
        } catch ChangeLogStoreError.workspaceGone {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] change log: the workspace folder is gone, so nothing more was written"))
        } catch {
            onLine(.init(timestamp: Date(), level: .warn, text:
                "[warn] change log not written: \(error.englishDescription)"))
        }
        pass.edits.scanAllMonths = false
        pass.scanDay = nil
        return false
    }

    private static func removeMovedChangeLogs(
        _ store: ChangeLogStore, workspace: String,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        do {
            try ChangeLogStore.removeMoved(
                workspace: workspace, keeping: store.dataDir, root: store.root)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn, text:
                "[warn] change log: a log of a moved data folder was not removed: "
                + error.englishDescription))
        }
    }

    private static func logChangeLog(
        _ tally: ChangeLogTally, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        if !tally.unlisted.isEmpty {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] change log: the snapshots of \(tally.unlisted.joined(separator: ", ")) "
                + "could not be listed, so nothing was compared or pruned there"))
        }
        guard tally.compared + tally.baseline + tally.notCompared > 0 else { return }
        onLine(.init(timestamp: Date(), level: .info, text:
            "[info] change log: \(tally.compared) compared, \(tally.baseline) baseline, "
            + "\(tally.notCompared) not compared, \(tally.changes) changes"))
    }

    // MARK: - One source's day

    /// What a day's existing `day` line says to do about the files now there.
    private enum Redo { case skip, compare, retry }

    private static func redo(
        _ existing: DayLine?, file: String, cfile: String?, context: ChangeLogContext
    ) -> Redo {
        guard let existing else { return .compare }
        guard existing.file == file, existing.cfile == cfile else { return .compare }
        // Too large, undecodable, identifiers differ, legacy layout and light list wait for
        // their file to change; only a read error is tried again, once per local day.
        guard existing.st == .notCompared,
              existing.why == ComputerChanges.UnreadableReason.readError.rawValue
        else { return .skip }
        return context.markedRetryDay == context.today ? .skip : .retry
    }

    private static func recordDay(
        _ source: DeviceSource, day: String, earlier: ArraySlice<String>,
        context: ChangeLogContext, months: inout ChangeLogMonths, pass: inout ChangeLogPass,
        tally: inout ChangeLogTally, carry: inout [DeviceSource: CarriedDay],
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard let found = months.lines(ofDay: day, onLine: onLine) else { return }
        let files = ChangeLogFacts.dayFiles(
            source, day: day, dataDir: context.dataDir,
            maxCacheAgeHours: context.maxCacheAgeHours)
        let names = fileNames(files, day: day, dataDir: context.dataDir)
        let existing = dayLine(in: found, day: day, source: source)
        let verdict = redo(existing, file: names.file, cfile: names.cfile, context: context)
        guard verdict != .skip else { return }
        if let limit = context.skipAboveBytes,
           let size = largestFile(files, earlier: earlier.last, source: source, context: context),
           size > limit {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] change log: \(source.rawValue) not compared, its snapshots are over "
                + "\(limit) bytes; a scheduled run compares them"))
            return
        }
        var lines: [ChangeLogLine]
        switch files {
        case .failure(let why):
            lines = [ChangeLogCompare.notCompared(
                why, source: source, day: day, file: names.file, cfile: names.cfile,
                by: context.by)]
        case .success(let dayFiles):
            lines = compareDay(
                source, day: day, files: dayFiles, earlier: earlier, context: context,
                months: &months, pass: &pass, carry: &carry, onLine: onLine)
        }
        // An attempt that ends in a read error is the day's try, so a second pass today waits.
        if verdict == .retry || endsInReadError(lines) { pass.retryDay = context.today }
        pass.edits.add[day, default: []] += lines
        pass.edits.replaceDays.insert(DayKey(day: day, source: source))
        count(lines, in: &tally)
    }

    /// The day's lines: its comparison with the newest earlier day that reads, or a `day` line
    /// saying why the day could not be read. The collect writer records the pass's newest day,
    /// keep and rekey; the history build compares older days under the newest day's keys and
    /// keep, takes the day's facts from the comparison before when it has them, and adds its
    /// rekeys to the pass's.
    private static func compareDay(
        _ source: DeviceSource, day: String, files: DayFiles, earlier: ArraySlice<String>,
        context: ChangeLogContext, months: inout ChangeLogMonths, pass: inout ChangeLogPass,
        carry: inout [DeviceSource: CarriedDay], onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> [ChangeLogLine] {
        let current: DayFacts
        if let held = carry[source], held.day == day {
            current = held.facts
        } else {
            switch readDay(source, day: day, files: files, context: context) {
            case .failure(let why):
                return [ChangeLogCompare.notCompared(
                    why, source: source, day: day, file: files.file.lastPathComponent,
                    cfile: files.complianceFile?.lastPathComponent, by: context.by)]
            case .success(let facts): current = facts
            }
        }
        let prior = priorDay(source, earlier: earlier, context: context)
        carry[source] = prior.map { CarriedDay(day: $0.day, facts: $0.facts) }
        let building = context.by == .build
        // The first day a build parses stands for the newest when today's comparison did not.
        if building, pass.serverIDs[source] == nil {
            pass.newest[source] = current
            pass.serverIDs[source] = ChangeLogCompare.keysByServerID(current)
        }
        let newestKeys = building ? pass.serverIDs[source] : nil
        let lines = ChangeLogCompare.compare(
            prior: prior?.facts, current: current, keep: building ? passKeep(pass, source) : nil,
            rule: context.rule(source, day), by: context.by, newestKeys: newestKeys)
        if !building {
            pass.newest[source] = current
            pass.serverIDs[source] = ChangeLogCompare.keysByServerID(current)
        }
        guard let prior else { return lines }
        let moves = ChangeLogCompare.rekeys(
            prior: prior.facts, current: current, newestKeys: newestKeys)
        if !moves.isEmpty { pass.edits.rekey[source, default: [:]].merge(moves) { $1 } }
        guard !building else { return lines }
        let priorLine = months.lines(ofDay: prior.day, onLine: onLine).flatMap {
            dayLine(in: $0, day: prior.day, source: source)
        }
        if let today = dayLine(in: lines, day: day, source: source),
           let keep = ChangeLogCompare.keep(
            prior: prior.facts, current: current, currentDay: today, priorDay: priorLine) {
            pass.edits.keep[source] = keep.keys
            pass.edits.keepKinds[source] = keep.kinds
        }
        return lines
    }

    private static func passKeep(_ pass: ChangeLogPass, _ source: DeviceSource)
        -> ChangeLogCompare.Keep? {
        guard let keys = pass.edits.keep[source], let kinds = pass.edits.keepKinds[source]
        else { return nil }
        return ChangeLogCompare.Keep(keys: keys, kinds: kinds)
    }

    /// The newest day before `earlier`'s end whose files read: a day that does not is skipped
    /// here and costs nothing but its read (its own `day` line is a history build's business).
    private static func priorDay(
        _ source: DeviceSource, earlier: ArraySlice<String>, context: ChangeLogContext
    ) -> (day: String, facts: DayFacts)? {
        for day in earlier.reversed() {
            guard case .success(let files) = ChangeLogFacts.dayFiles(
                source, day: day, dataDir: context.dataDir,
                maxCacheAgeHours: context.maxCacheAgeHours),
                  case .success(let facts) = readDay(
                    source, day: day, files: files, context: context)
            else { continue }
            return (day, facts)
        }
        return nil
    }

    private static func readDay(
        _ source: DeviceSource, day: String, files: DayFiles, context: ChangeLogContext
    ) -> Result<DayFacts, NotComparedWhy> {
        guard let stamp = CloudStorage.trustedSnapshotTimestamp(of: files.file) else {
            return .failure(.unreadable(SnapshotReadFailure(.readError, file: files.file)))
        }
        return ChangeLogFacts.dayFacts(
            source, files: files, dataDir: context.dataDir,
            inputs: DayInputs(day: day, dataDir: context.dataDir), policy: context.policy,
            snapshotDate: stamp)
    }

    // MARK: - The history build

    /// What a scheduled run's build may still spend: the scan budget from the start of the
    /// passes before it, and the run's own stop.
    struct ChangeLogBudget: Sendable {
        let passStart: Date
        let budget: TimeInterval
        let runStop: (@Sendable () -> RunStop?)?

        var skipReason: String? {
            ReportEngine.changeLogBuildSkipReason(
                passStart: passStart, now: Date(), budget: budget, runStop: runStop)
        }

        var shouldStop: Bool {
            ReportEngine.passShouldStop(
                passStart: passStart, now: Date(), budget: budget, runStop: runStop)
        }
    }

    /// Why a history build must not start: the run's stop first, else the scan budget. Never
    /// `stopsRun`: the build is not a source, so it records no run stop.
    static func changeLogBuildSkipReason(
        passStart: Date, now: Date, budget: TimeInterval, runStop: (@Sendable () -> RunStop?)?
    ) -> String? {
        if let stop = runStop?() {
            switch stop {
            case .budgetUsed: return "run budget used"
            case .manualRefresh: return "a refresh is waiting in the app"
            }
        }
        return now.timeIntervalSince(passStart) >= budget ? "scan budget used" : nil
    }

    /// One day the build still has to compare, with the kept days before it.
    private struct BuildItem {
        let source: DeviceSource
        let day: String
        let earlier: ArraySlice<String>
    }

    /// The stale rule a day's summary recorded: a Mac's `staleRule`; a mobile or School day's
    /// `mobile.staleDays`, else `staleRule`. Read from the summary itself, never through
    /// `TrendStore`, whose recount rewrites it.
    private static func recordedRule(_ summary: DailySummary?, _ source: DeviceSource)
        -> StaleRule? {
        guard let summary else { return nil }
        if source != .jamfProComputer, let days = summary.mobile?.staleDays {
            return StaleRule(days: days)
        }
        return summary.staleRule?.rule
    }

    /// Compares the kept days before today's, newest first, each with the kept day before it,
    /// until `shouldStop`; a day that already has a `day` line is left alone (a read error is
    /// tried again once per local day). Writes each month it finishes and the rest at the end,
    /// and once per local day applies the departure filter to every month. A Jamf Pro Mac day
    /// waits while the stale backfill can still record its rule.
    static func buildChangeLogHistory(
        _ pass: inout ChangeLogPass, workspace: String, dataDir: URL, summariesDir: URL?,
        sources: [DeviceSource], policy: SecurityControlPolicy, maxCacheAgeHours: Int, now: Date,
        staleBackfill: StaleBackfillResult?, shouldStop: () -> Bool,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        let store = ChangeLogStore(dataDir: dataDir, workspace: workspace)
        let today = ChangeLogLine.dayString(now)
        let summaries = Dictionary(
            (summariesDir.map(SummaryJSONParser.parseDirectory) ?? []).map { ($0.date, $0) },
            uniquingKeysWith: { first, _ in first })
        let context = ChangeLogContext(
            dataDir: dataDir, policy: policy,
            rule: { source, day in recordedRule(summaries[day], source) },
            maxCacheAgeHours: maxCacheAgeHours, skipAboveBytes: nil, today: today,
            markedRetryDay: store.mark?.retryDay, by: .build)
        var months = ChangeLogMonths(store: store)
        var carry: [DeviceSource: CarriedDay] = [:]
        var tally = ChangeLogTally()
        var kept: [DeviceSource: [String]] = [:]
        for source in sources {
            if let days = ChangeLogFacts.snapshotDays(source, in: dataDir) { kept[source] = days }
        }
        let canFill = staleBackfill?.finished == false
        let plan = buildPlan(
            kept, sources: sources, months: &months, summaries: summaries, holdMacs: canFill,
            context: context, onLine: onLine)
        let scanDue = store.mark?.scanDay != today
        guard !plan.todo.isEmpty || scanDue else { return }
        func derive() {
            for source in sources
            where pass.newest[source] == nil || pass.edits.keep[source] == nil {
                deriveKeep(
                    source, days: kept[source] ?? [], months: &months, pass: &pass,
                    carry: &carry, context: context, onLine: onLine)
            }
        }
        // The removal scan needs a valid keep, which the build itself can make: the first pass
        // on a log with no history has one only once the day before today's has its line.
        var scanned = !scanDue
        func scan() -> Bool {
            guard !scanned, !shouldStop(),
                  pass.edits.keep.values.contains(where: { !$0.isEmpty }) else { return true }
            scanned = true
            pass.edits.scanAllMonths = true
            pass.scanDay = today
            return AppLogger.signpost("Change log removal scan") {
                flushChangeLog(&pass, workspace: workspace, dataDir: dataDir, onLine: onLine)
            }
        }
        derive()
        guard scan() else { return }
        var built = 0
        var lastMonth: String?
        for item in plan.todo {
            if shouldStop() { break }
            let month = String(item.day.prefix(7))
            if let last = lastMonth, last != month,
               !flushChangeLog(&pass, workspace: workspace, dataDir: dataDir, onLine: onLine) {
                return
            }
            lastMonth = month
            recordDay(
                item.source, day: item.day, earlier: item.earlier, context: context,
                months: &months, pass: &pass, tally: &tally, carry: &carry, onLine: onLine)
            built += 1
        }
        if lastMonth != nil {
            flushChangeLog(&pass, workspace: workspace, dataDir: dataDir, onLine: onLine)
        }
        if !scanned {
            months.refresh()
            derive()
            _ = scan()
        }
        let waiting = plan.waiting + plan.todo.count - built
        guard built > 0 || waiting > 0 else { return }
        let total = kept.values.reduce(0) { $0 + $1.count }
        onLine(.init(timestamp: Date(), level: .info, text:
            "[info] change log history: \(built) days built (\(tally.compared) compared, "
            + "\(tally.baseline) baseline, \(tally.notCompared) not compared), "
            + "\(tally.changes) changes; history \(total - waiting) of \(total) days"
            + (plan.held > 0 ? "; \(plan.held) days wait for the stale history pass" : "")))
    }

    /// The days to build, newest first, and how many days cannot be built now: `held` Mac days
    /// wait for the stale rule the backfill may still record; `waiting` adds the days of a month
    /// that could not be read.
    private static func buildPlan(
        _ kept: [DeviceSource: [String]], sources: [DeviceSource], months: inout ChangeLogMonths,
        summaries: [String: DailySummary], holdMacs: Bool, context: ChangeLogContext,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> (todo: [BuildItem], held: Int, waiting: Int) {
        var todo: [BuildItem] = []
        var held = 0
        var unread = 0
        for source in sources {
            let days = kept[source] ?? []
            for (index, day) in days.enumerated() {
                guard let found = months.lines(ofDay: day, onLine: onLine) else {
                    unread += 1
                    continue
                }
                let existing = dayLine(in: found, day: day, source: source)
                if let existing {
                    // Only a day that did not compare can change by itself: a read error, or
                    // a compliance file that has since landed.
                    guard existing.st == .notCompared else { continue }
                    let files = ChangeLogFacts.dayFiles(
                        source, day: day, dataDir: context.dataDir,
                        maxCacheAgeHours: context.maxCacheAgeHours)
                    let names = fileNames(files, day: day, dataDir: context.dataDir)
                    guard redo(existing, file: names.file, cfile: names.cfile, context: context)
                        != .skip else { continue }
                } else if holdMacs, source == .jamfProComputer,
                          let summary = summaries[day], summary.staleCount != nil,
                          summary.staleRule == nil {
                    held += 1
                    continue
                }
                todo.append(BuildItem(source: source, day: day, earlier: days[..<index]))
            }
        }
        // Newest first; a stable sort keeps the sources' order within a day.
        let ordered = todo.enumerated().sorted {
            ($1.element.day, $0.offset) < ($0.element.day, $1.offset)
        }.map(\.element)
        return (ordered, held, held + unread)
    }

    /// The pass's keep for a source today's comparison did not parse: the newest day's own
    /// `day` line must say it was compared with a kept day whose line is `compared` or
    /// `baseline`, neither large; the two days are then read for their keys only.
    private static func deriveKeep(
        _ source: DeviceSource, days: [String], months: inout ChangeLogMonths,
        pass: inout ChangeLogPass, carry: inout [DeviceSource: CarriedDay],
        context: ChangeLogContext, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        func line(_ day: String) -> DayLine? {
            months.lines(ofDay: day, onLine: onLine).flatMap {
                dayLine(in: $0, day: day, source: source)
            }
        }
        func facts(_ day: String) -> DayFacts? {
            guard case .success(let files) = ChangeLogFacts.dayFiles(
                source, day: day, dataDir: context.dataDir,
                maxCacheAgeHours: context.maxCacheAgeHours),
                  case .success(let read) = readDay(
                    source, day: day, files: files, context: context)
            else { return nil }
            return read
        }
        guard let newest = days.last, let today = line(newest), today.st == .compared,
              today.large != true, let priorDay = today.prior, let before = line(priorDay),
              before.st == .compared || before.st == .baseline, before.large != true,
              let current = facts(newest), let prior = facts(priorDay)
        else { return }
        pass.newest[source] = current
        pass.serverIDs[source] = ChangeLogCompare.keysByServerID(current)
        carry[source] = CarriedDay(day: priorDay, facts: prior)
        if let keep = ChangeLogCompare.keep(
            prior: prior, current: current, currentDay: today, priorDay: before,
            newestKeys: pass.serverIDs[source]) {
            pass.edits.keep[source] = keep.keys
            pass.edits.keepKinds[source] = keep.kinds
        }
    }

    // MARK: - Small pieces

    /// The `file` and `cfile` a day line records for a day, also when its files did not pair.
    private static func fileNames(
        _ files: Result<DayFiles, NotComparedWhy>, day: String, dataDir: URL
    ) -> (file: String, cfile: String?) {
        switch files {
        case .success(let found):
            return (found.file.lastPathComponent, found.complianceFile?.lastPathComponent)
        case .failure(.legacyLayout(let file)):
            return (file, nil)
        case .failure(.noCompliance):
            let computers = ChangeLogFacts.datedFiles(["computers"], on: day, in: dataDir)
            return (computers.last?.url.lastPathComponent ?? "", nil)
        case .failure:
            return ("", nil)
        }
    }

    private static func dayLine(in lines: [ChangeLogLine], day: String, source: DeviceSource)
        -> DayLine? {
        for case .day(let line) in lines where line.d == day && line.s == source { return line }
        return nil
    }

    /// The largest file of the day and of the newest earlier day, from the file attributes.
    private static func largestFile(
        _ files: Result<DayFiles, NotComparedWhy>, earlier: String?, source: DeviceSource,
        context: ChangeLogContext
    ) -> Int? {
        var days = [files]
        if let earlier {
            days.append(ChangeLogFacts.dayFiles(
                source, day: earlier, dataDir: context.dataDir,
                maxCacheAgeHours: context.maxCacheAgeHours))
        }
        let urls = days.flatMap { day -> [URL] in
            guard case .success(let found) = day else { return [] }
            return [found.file] + [found.complianceFile].compactMap { $0 }
        }
        return urls.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.max()
    }

    private static func endsInReadError(_ lines: [ChangeLogLine]) -> Bool {
        lines.contains {
            if case .day(let day) = $0 {
                return day.st == .notCompared
                    && day.why == ComputerChanges.UnreadableReason.readError.rawValue
            }
            return false
        }
    }

    private static func count(_ lines: [ChangeLogLine], in tally: inout ChangeLogTally) {
        for line in lines {
            switch line {
            case .day(let day):
                switch day.st {
                case .compared: tally.compared += 1
                case .baseline: tally.baseline += 1
                case .notCompared: tally.notCompared += 1
                }
            case .change: tally.changes += 1
            case .seen: break
            }
        }
    }
}
