import Foundation

extension ReportEngine {

    /// In the `state` folder; present once every daily summary written before 2.13 has been
    /// tried.
    static let staleBackfillMarker = "stale-history-backfill.done"
    static let staleBackfillMaxDays = 400

    /// What one backfill pass did.
    struct StaleBackfillResult: Equatable {
        var written = 0
        /// Days left as recorded: no snapshot within the cache age gives back their count.
        var kept = 0
        var writeFailures = 0
        var finished = true
    }

    /// Once per workspace, after a Jamf Pro collect: each daily summary written before 2.13
    /// gets the rule and the Macs by stale age it was counted with, measured from the snapshot
    /// its summary read (`TrendStore.measureStaleDays`, the recount's own selector and check),
    /// so a later threshold change recounts the day from the summary itself, also after
    /// retention removes the snapshot. The rule is the upgrade rule (`TrendStore
    /// .upgradeStaleRule`), never today's config, which may have changed since; with no summary
    /// recording one the pass waits for a later collect. The marker is written only when every
    /// day was tried and every write landed, so a stopped or failed pass resumes.
    /// Returns what the pass did, or nil when it could not fill anything (no confined `state`
    /// folder, the marker already there, no summary records a rule): the change log's history
    /// build reads nil as "cannot fill" and stops holding legacy Mac days.
    @discardableResult
    static func backfillStaleHistoryOnce(
        dataDir: URL, summariesDir: URL, maxCacheAgeHours: Int, now: Date,
        shouldStop: () -> Bool = { false },
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> StaleBackfillResult? {
        guard let stateDir = WorkspacePaths.confinedFolderOrWarn(
            ["state"], under: dataDir, onLine: onLine) else { return nil }
        let marker = stateDir.appendingPathComponent(staleBackfillMarker)
        guard BoundedFile.stateText(marker) == nil else { return nil }
        let summaries = SummaryJSONParser.parseDirectory(summariesDir)
        guard let rule = TrendStore.upgradeStaleRule(summaries) else { return nil }
        let result = backfillStaleSummaries(
            summaries, rule: rule, dataDir: dataDir, summariesDir: summariesDir,
            maxCacheAgeHours: maxCacheAgeHours, shouldStop: shouldStop)
        if result.written > 0 || result.kept > 0 {
            let kept = result.kept == 0 ? "" : "; \(result.kept) kept as recorded, with no "
                + "snapshot that gives back their count"
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] stale history: recorded the rule and stale ages of \(result.written) "
                    + "days written before the app recorded them\(kept)"))
        }
        guard result.finished, result.writeFailures == 0 else { return result }
        do {
            try FileManager.default.createDirectory(
                at: stateDir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try AtomicInstall.write(
                Data(SummaryJSONParser.dateFormatter.string(from: now).utf8), to: marker,
                mode: 0o600)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] stale history backfill marker not written: "
                    + "\(error.englishDescription)"))
        }
        return result
    }

    /// Adds `staleRule` and `staleAges` to each summary in `summaries` that has a stale count
    /// and no rule (newest first, at most `staleBackfillMaxDays`), when the snapshot its
    /// summary read gives back that count under `rule`. The file gains the two keys and keeps
    /// every other key as written; a file that already has either key, or whose count no
    /// longer matches, is left alone.
    static func backfillStaleSummaries(
        _ summaries: [DailySummary], rule: StaleRule, dataDir: URL, summariesDir: URL,
        maxCacheAgeHours: Int, shouldStop: () -> Bool = { false }
    ) -> StaleBackfillResult {
        let legacy = summaries
            .filter { $0.staleCount != nil && $0.staleRule == nil }
            .sorted { $0.date > $1.date }
            .prefix(staleBackfillMaxDays)
        guard !legacy.isEmpty else { return StaleBackfillResult() }
        var expected: [String: TrendStore.ExpectedStale] = [:]
        for day in legacy {
            if let count = day.staleCount {
                expected[day.date] = .init(rule: rule, count: count, source: nil)
            }
        }
        let measured = TrendStore.measureStaleDays(
            days: Set(expected.keys), rule: rule, dataDir: dataDir, budget: .infinity,
            computersMaxAgeHours: maxCacheAgeHours, expected: expected, shouldStop: shouldStop)
        var result = StaleBackfillResult(finished: measured.finished)
        for day in legacy {
            guard let ages = measured.ages[day.date], let count = day.staleCount else {
                if measured.finished { result.kept += 1 }
                continue
            }
            switch patchSummary(
                day: day.date, count: count, rule: rule, ages: ages, in: summariesDir) {
            case .written: result.written += 1
            case .unchanged: break
            case .failed: result.writeFailures += 1
            }
        }
        return result
    }

    private enum PatchOutcome { case written, unchanged, failed }

    private static func patchSummary(
        day: String, count: Int, rule: StaleRule, ages: StaleAgeCounts, in summariesDir: URL
    ) -> PatchOutcome {
        let file = summariesDir.appendingPathComponent("summary_\(day).json")
        guard let data = try? BoundedFile.read(
                file, limit: SummaryJSONParser.maxSummaryFileBytes, followSymlinks: false,
                inside: WorkspacePaths.readRoot(for: summariesDir)),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return .failed }
        // The file changed since it was read, or another Mac stamped it first.
        guard object["staleRule"] == nil, object["staleAges"] == nil,
              (object["staleCount"] as? NSNumber)?.intValue == count else { return .unchanged }
        do {
            object["staleRule"] = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(RecordedStaleRule(rule)))
            object["staleAges"] = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(ages))
            try AtomicInstall.write(
                JSONSerialization.checkedData(
                    withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
                to: file, mode: 0o600)
            return .written
        } catch {
            return .failed
        }
    }
}
