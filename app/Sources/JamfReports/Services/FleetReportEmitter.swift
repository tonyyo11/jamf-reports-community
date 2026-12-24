import Foundation

/// Emits a consolidated fleet report (CSV) for a `ReportGroup` from each
/// member profile's trend summaries (v2.2.0 Phase 4).
///
/// The CSV is the consolidated report's first form: aggregated KPIs with
/// period-over-period delta columns. A full multi-sheet consolidated workbook
/// is a future enrichment; the CSV reuses the already-collected summaries and
/// is what the scheduled reports run and the Automation UI emit.
///
/// Cell values are fixed metric labels + numbers (no per-device user data), so
/// the CSV is formula-injection-safe by construction; the user-provided group
/// name only appears in the filename (sanitized by `ExportNaming`).
enum FleetReportEmitter {

    /// Shared output dir for consolidated reports — `_fleet-reports` under the
    /// workspaces root. The leading underscore is an invalid profile slug, so
    /// it never collides with profile discovery. Throws when the folder is a symbolic link,
    /// which a peer on a shared root could plant to redirect the reports.
    static func consolidatedDir() throws -> URL {
        try WorkspacePaths.confinedFolder(
            ["_fleet-reports"], under: ProfileService.workspacesRoot())
    }

    static let logFileName = "fleet-reports.log"

    /// Appends one timestamped line to `<dir>/<fileName>` without following a link at that
    /// name (`O_NOFOLLOW`), emptying the file first when it is over `maxBytes`.
    static func appendLog(
        _ message: String, in dir: URL, fileName: String = logFileName,
        maxBytes: Int = 1_048_576
    ) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(fileName).path
        // O_NONBLOCK so opening a FIFO planted at the name returns instead of waiting for a
        // reader; the type check then refuses anything but a regular file.
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
                      0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            try? handle.close()
            throw POSIXError(.EFTYPE)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        if Int(info.st_size) > maxBytes { _ = ftruncate(fd, 0) }
        let line = ISO8601Time.string(Date()) + " " + message + "\n"
        // write(contentsOf:), not write(_:): the latter raises on failure, which Swift cannot
        // catch. On a synced workspace the write really can fail.
        try handle.write(contentsOf: Data(line.utf8))
        try handle.close()
    }

    /// CSV text for a rollup: `Metric,Current,Previous,Delta`. Pure — testable.
    static func csv(for rollup: FleetRollup, notes: [String] = []) -> String {
        var lines = ["Metric,Current,Previous,Delta"]
        for metric in rollup.metrics {
            // The label is text; the figures are the app's own number formats, which a delta's
            // sign must not be guarded out of.
            lines.append([
                StaleDeviceService.csvField(metric.label),
                format(metric.value, unit: metric.unit),
                format(metric.previous, unit: metric.unit),
                formatDelta(metric.delta, unit: metric.unit),
            ].joined(separator: ","))
        }
        for note in (rollup.mixedScope.map { [$0] } ?? []) + rollup.withheld + notes {
            lines.append(StaleDeviceService.csvField("Note: " + note))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One line per profile of `profiles` whose persisted verdict is `limited`.
    static func siteScopeNotes(profiles: [String]) -> [String] {
        profiles.compactMap { profile in
            SiteScope.persisted(profile: profile).summary.map {
                "Note: \(ConfigSchema.displayText(profile)) sees \($0) (site-limited login)"
            }
        }
    }

    /// One line per member whose fleet figures are not what a reader would take them for: it is
    /// Protect-only and has none, its summaries folder or newest summary file could not be read,
    /// every summary is dated in the future, or the history folder config.yaml names is not
    /// used.
    static func memberNotes(
        _ members: [(profile: String, summaries: [DailySummary])], protectOnly: Set<String>,
        now: Date = Date()
    ) -> [String] {
        members.compactMap { member in
            let name = ConfigSchema.displayText(member.profile)
            if protectOnly.contains(member.profile) {
                return "\(name): Protect-only, so it has no fleet figures"
            }
            // "Left out" only of a workspace with no day loaded: this look at the folder comes
            // after that load, and a sync can change the folder in between.
            let counted = member.summaries.last.map { "so its figures are from \($0.date)" }
                ?? "so it is left out"
            let noFolder = "\(name): its summaries folder could not be read, " + counted
            let configured = try? WorkspacePaths.summariesDir(for: member.profile)
            guard let dir = configured ?? TrendStore.fallbackSummariesDir(for: member.profile)
            else { return noFolder }
            let elsewhere: String? = configured != nil ? nil
                : "\(name): the history folder config.yaml names is not used, "
                    + (member.summaries.last.map {
                        "so its figures are from its own summary of \($0.date)"
                    } ?? "and it has no summary of its own, so it is left out")
            // A note about the summaries says the same of a history folder that is not used.
            let unused = configured != nil ? ""
                : "; the history folder config.yaml names is not used"
            guard let files = FileManager.snapshotFolderEntries(
                in: dir, includingPropertiesForKeys: nil)
            else {
                // A workspace never collected has no folder, and says nothing.
                let there = FileManager.isLink(dir)
                    || FileManager.default.fileExists(atPath: dir.path)
                return there ? noFolder + unused : elsewhere
            }
            guard let newest = SummaryJSONParser.newestSummaryFile(in: files, now: now)
            else {
                let dated = files.contains {
                    CloudStorage.isCanonicalSummaryFilename($0.lastPathComponent)
                }
                return dated
                    ? "\(name): its daily summaries are dated in the future, " + counted + unused
                    : elsewhere
            }
            guard let day = member.summaries.last?.date else {
                return "\(name): no daily summary could be read, so it is left out" + unused
            }
            guard newest.lastPathComponent != "summary_\(day).json" else { return elsewhere }
            // One that arrived after the summaries were loaded was never tried: read it now.
            let late = try? SummaryJSONParser.parse(
                newest, inside: WorkspacePaths.readRoot(for: dir))
            if let late, SummaryJSONParser.isDay(late.date, of: newest) { return elsewhere }
            return "\(name): the newest daily summary could not be read, "
                + "so its figures are from \(day)" + unused
        }
    }

    /// Prior-period summary for deltas: the newest summary at least
    /// `lookbackDays` older than the current (last) summary, falling back to the
    /// immediately-prior summary. nil when fewer than two summaries exist.
    static func priorSummary(_ summaries: [DailySummary], lookbackDays: Int) -> DailySummary? {
        guard summaries.count >= 2, let current = summaries.last else { return nil }
        let cutoff = current.parsedDate.addingTimeInterval(-Double(lookbackDays) * 86_400)
        let older = summaries.dropLast().filter { $0.parsedDate <= cutoff }
        return older.last ?? summaries[summaries.count - 2]
    }

    /// Build the rollup for a group from per-profile summary lists (each sorted
    /// oldest→newest as `SummaryJSONParser.parseDirectory` returns). Pure.
    static func rollup(
        for group: ReportGroup,
        summariesByProfile: [[DailySummary]],
        lookbackDays: Int
    ) -> FleetRollup? {
        let nonEmpty = summariesByProfile.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        let current = nonEmpty.compactMap { $0.last }
        let previous = nonEmpty.compactMap { priorSummary($0, lookbackDays: lookbackDays) }
        let pairs = nonEmpty.compactMap { summaries in
            summaries.last.map { ($0, priorSummary(summaries, lookbackDays: lookbackDays)) }
        }
        let scope = FleetRollup.scopeComparable(pairs)
        return FleetRollup.compute(
            groupName: group.name, current: current, previous: previous,
            staleComparable: FleetRollup.staleComparable(pairs),
            scope: scope)
    }

    /// The group's workspaces with the summaries its CSV is built from, and those that are
    /// Protect-only: they have no Jamf Pro figure to add, and an older day of theirs is not one.
    static func members(
        of group: ReportGroup, summariesFor: (String) -> [DailySummary] = defaultSummaries
    ) -> (members: [(profile: String, summaries: [DailySummary])], protectOnly: Set<String>) {
        let protectOnly = Set(group.workspaces.filter {
            EnvironmentProfiles.showsProtectOnlyReport(workspace: $0)
        })
        let members = group.workspaces.map {
            (profile: $0, summaries: protectOnly.contains($0) ? [] : summariesFor($0))
        }
        return (members, protectOnly)
    }

    /// Load a group's summaries, compute the rollup, and write the consolidated
    /// CSV. Returns the written URL, or nil when no member profile has data.
    /// `summariesFor` is injectable for tests.
    @discardableResult
    static func emit(
        group: ReportGroup,
        lookbackDays: Int,
        timestamp: String,
        outputDir: URL? = nil,
        summariesFor: (String) -> [DailySummary] = defaultSummaries
    ) throws -> URL? {
        let (members, protectOnly) = members(of: group, summariesFor: summariesFor)
        guard let rollup = rollup(
            for: group, summariesByProfile: members.map(\.summaries), lookbackDays: lookbackDays)
        else { return nil }
        let dir = try outputDir ?? consolidatedDir()
        let stem = "fleet-\(ExportNaming.sanitize(group.name))"
        let url = dir.appendingPathComponent("\(stem)-\(timestamp).csv")
        try ReportWriteFailure.naming(url) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try csv(for: rollup, notes: memberNotes(members, protectOnly: protectOnly))
                .write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    /// Default loader: read `<profile>/…/summaries/summary_*.json`.
    static func defaultSummaries(_ profile: String) -> [DailySummary] {
        TrendStore.readSummaries(profile: profile)
    }

    // MARK: - Formatting

    /// Shared with `FleetWorkbookEmitter` and the period report — one Current/Previous
    /// formatting rule. A group report spans workspaces with no one config.yaml, so it keeps
    /// `.standard`; the period report passes its workspace's format.
    static func format(
        _ value: Double?, unit: FleetRollup.Unit, percent: PercentFormat = .standard
    ) -> String {
        guard let value else { return "—" }
        switch unit {
        case .count:   return wholeInt(value).map(String.init) ?? "—"
        case .percent: return percent.text(value)
        }
    }

    /// Shared with `FleetWorkbookEmitter` — one Δ formatting rule.
    static func formatDelta(
        _ delta: Double?, unit: FleetRollup.Unit, percent: PercentFormat = .standard
    ) -> String {
        guard let delta else { return "—" }
        let sign = delta > 0 ? "+" : ""
        switch unit {
        case .count:   return wholeInt(delta).map { "\(sign)\($0)" } ?? "—"
        case .percent: return "\(sign)\(percent.changeNumberText(delta))pp"
        }
    }
}
