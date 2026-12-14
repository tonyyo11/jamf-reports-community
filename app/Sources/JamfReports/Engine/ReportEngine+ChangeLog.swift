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

    /// One `apply` for what the pass collected since the last flush, then the mark's retry day.
    /// The workspace folder is checked first: removing a workspace does not take the tick lock,
    /// and `apply` would make the log folder again.
    mutating func flush(_ store: ChangeLogStore) throws {
        guard let folder = ProfileService.workspaceURL(for: store.workspace),
              FileManager.default.fileExists(atPath: folder.path)
        else { throw ChangeLogStoreError.workspaceGone }
        try store.apply(edits)
        if let day = retryDay {
            var mark = store.mark ?? ChangeLogMark(
                workspace: store.workspace, dataDir: PerMacStoreKey.resolvedPath(store.dataDir))
            mark.retryDay = day
            try store.write(mark)
        }
        edits.add = [:]
        edits.replaceDays = []
        edits.rekey = [:]
        edits.horizon = [:]
        retryDay = nil
    }
}

extension ReportEngine {

    // MARK: - The collect writer

    /// What one pass shares across sources.
    private struct ChangeLogContext {
        let dataDir: URL
        let policy: SecurityControlPolicy
        let staleRule: StaleRule
        let maxCacheAgeHours: Int
        let skipAboveBytes: Int?
        let today: String
        let markedRetryDay: String?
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
            dataDir: dataDir, policy: policy, staleRule: staleRule,
            maxCacheAgeHours: maxCacheAgeHours, skipAboveBytes: skipAboveBytes,
            today: ChangeLogLine.dayString(now), markedRetryDay: store.mark?.retryDay)
        var pass = ChangeLogPass()
        var tally = ChangeLogTally()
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
                months: &months, pass: &pass, tally: &tally, onLine: onLine)
        }
        if listed { removeMovedChangeLogs(store, workspace: workspace, onLine: onLine) }
        logChangeLog(tally, onLine: onLine)
        return pass
    }

    /// Writes the pass; a failure is logged, never thrown into the collect.
    static func flushChangeLog(
        _ pass: inout ChangeLogPass, workspace: String, dataDir: URL,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        do {
            try pass.flush(ChangeLogStore(dataDir: dataDir, workspace: workspace))
        } catch ChangeLogStoreError.workspaceGone {
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] change log: the workspace folder is gone, so nothing more was written"))
        } catch {
            onLine(.init(timestamp: Date(), level: .warn, text:
                "[warn] change log not written: \(error.englishDescription)"))
        }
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
        tally: inout ChangeLogTally, onLine: @Sendable (CLIBridge.LogLine) -> Void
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
                why, source: source, day: day, file: names.file, cfile: names.cfile)]
        case .success(let dayFiles):
            lines = compareDay(
                source, day: day, files: dayFiles, earlier: earlier, context: context,
                months: &months, pass: &pass, onLine: onLine)
        }
        // An attempt that ends in a read error is the day's try, so a second pass today waits.
        if verdict == .retry || endsInReadError(lines) { pass.retryDay = context.today }
        pass.edits.add[day, default: []] += lines
        pass.edits.replaceDays.insert(DayKey(day: day, source: source))
        count(lines, in: &tally)
    }

    /// The day's lines: its comparison with the newest earlier day that reads, or a `day` line
    /// saying why the day could not be read. Records the pass's keep, rekey and newest day.
    private static func compareDay(
        _ source: DeviceSource, day: String, files: DayFiles, earlier: ArraySlice<String>,
        context: ChangeLogContext, months: inout ChangeLogMonths, pass: inout ChangeLogPass,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> [ChangeLogLine] {
        let current: DayFacts
        switch readDay(source, day: day, files: files, context: context) {
        case .failure(let why):
            return [ChangeLogCompare.notCompared(
                why, source: source, day: day, file: files.file.lastPathComponent,
                cfile: files.complianceFile?.lastPathComponent)]
        case .success(let facts): current = facts
        }
        let prior = priorDay(source, earlier: earlier, context: context)
        let lines = ChangeLogCompare.compare(
            prior: prior?.facts, current: current, keep: nil, rule: context.staleRule)
        pass.newest[source] = current
        pass.serverIDs[source] = ChangeLogCompare.keysByServerID(current)
        guard let prior else { return lines }
        let moves = ChangeLogCompare.rekeys(prior: prior.facts, current: current)
        if !moves.isEmpty { pass.edits.rekey[source] = moves }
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
