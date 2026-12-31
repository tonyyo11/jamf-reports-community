import Foundation

extension ReportEngine {

    /// In the `state` folder: the local day (`yyyy-MM-dd`) of this Mac's last pass that checked
    /// every file it could. One per Mac, so a peer that collects first each day does not keep
    /// this Mac's pass off. Only a gate: the pass has no date cutoff.
    static var credentialScrubMarker: String {
        let host = SharedWorkspace.fileStem(for: SharedWorkspace.currentHost)
        return "\(credentialScrubMarkerPrefix)\(host).done"
    }

    static let credentialScrubMarkerPrefix = "credential-scrub."

    /// A log written to more recently than this may be a run, on this Mac or a peer, still
    /// writing it; the next day's pass checks it.
    static let recentLogAge = TimeInterval(TickLock.heartbeatLimit.components.seconds)

    /// One folder the pass reads: run logs, or the config.yaml copies.
    private struct ScrubPlace {
        let folder: URL
        /// No link is followed below it.
        let root: URL
        let isLog: Bool
        /// In a folder a workspace merge keeps and no workspace uses: its config.yaml is a copy
        /// too, and its name, which holds a profile's, stays out of the run log.
        var isMerged = false
    }

    private struct ScrubTally {
        var backups = 0
        var logs = 0
        /// Over `BoundedFile.documentLimit`, a link, a hard link, not a regular file, or an
        /// evicted cloud placeholder: checked again the next day.
        var skipped = 0
        /// A folder not walked (a link, unlistable, over the cap), or every log, when a remaining
        /// plist could not be read: usually lasting, so the marker still advances and the pass
        /// says so once a day.
        var unchecked: [String] = []
        /// Unreadable, a write that failed or a folder swapped mid-pass: these hold the marker
        /// back, so the next collect tries again.
        var retry = 0

        mutating func count(_ outcome: SnapshotRewriteWalk.Outcome, log: Bool) {
            switch outcome {
            case .unchanged: break
            case .rewritten: if log { logs += 1 } else { backups += 1 }
            case .skippedPermanent, .placeholder: skipped += 1
            case .unreadable, .writeFailed, .folderFailed, .fileChanged: retry += 1
            }
        }
    }

    /// R8 and R9 (2.13, W9): old `config.yaml.bak-*` copies (before 2.10 they kept the webhook
    /// URL) go through `ConfigService.scrubbedForBackup`, and run logs in `automation/logs`
    /// (before 2.10 nothing redacted them) through `LogRedactor.redact`, line by line as the
    /// recorder writes. A file is rewritten only when that changes its bytes, keeping its mode
    /// and modification date (`pruneRunLogs` keeps logs by that date). The folders a workspace
    /// merge keeps (`SavedCopyFolders`) get the same, their `config.yaml` copies included. The
    /// `config.yaml` of a workspace in use is never touched, no link is followed, and a log a
    /// recorder holds open or a remaining plist in `agentsDir` names as its output is left
    /// alone. Once a local day: the marker gates the
    /// pass, which then checks every file, so a copy a peer's sync delivers late is still
    /// scrubbed. Not a source: no failure record, no `[partial]`; one line with the counts.
    static func scrubCredentials(
        workspace: URL, dataDir: URL, now: Date = Date(),
        agentsDir: URL = credentialScrubAgentsDir,
        workspacesRoot: URL = ProfileService.workspacesRoot(),
        appSupport: URL = AppSupport.directory(),
        stillHolds: @escaping @Sendable () -> Bool = { TickLock.bodyHoldsLock },
        isSharedStorage: (URL) -> Bool = { CloudStorage.isSharedStorage($0) },
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        // A workspace folder that is a link (a moved root) is used where it leads, except on
        // shared storage, where a peer can plant the link: that pass is skipped. Below the
        // folder no link is followed.
        do {
            try ConfigService.rejectLinkedWorkspaceFolder(
                workspace.appendingPathComponent("config.yaml"), isSharedStorage: isSharedStorage)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn, text: "[warn] credential scrub: "
                + "the workspace folder is a link on shared storage, so it was not read through"))
            return
        }
        let workspace = workspace.resolvingSymlinksInPath().standardizedFileURL
        guard let stateDir = WorkspacePaths.confinedFolderOrWarn(
            ["state"], under: dataDir, onLine: onLine) else { return }
        let marker = stateDir.appendingPathComponent(credentialScrubMarker)
        let today = SummaryJSONParser.dateFormatter.string(from: now)
        // Only an exact match skips: a future or peer-written day costs at most that one day.
        if BoundedFile.stateText(marker)?.trimmingCharacters(in: .whitespacesAndNewlines)
            == today { return }

        var tally = ScrubTally()
        let deps = scrubDependencies(stillHolds: stillHolds)
        var places = [ScrubPlace(folder: workspace, root: workspace, isLog: false)]
        if let logs = WorkspacePaths.confinedFolderOrWarn(
            ["automation", "logs"], under: workspace, onLine: onLine) {
            places.append(ScrubPlace(folder: logs, root: workspace, isLog: true))
        }
        places += mergedPlaces(under: workspacesRoot, appSupport: appSupport, tally: &tally)
        // A plist we cannot read may still send launchd's output to one of these logs, and
        // replacing that file would orphan the one launchd appends to.
        let named = LegacyResidueCleanup.remainingOutputPaths(in: agentsDir).map {
            Set($0.joined())
        }
        if named == nil, places.contains(where: \.isLog) {
            tally.unchecked.append("run logs (a file in ~/Library/LaunchAgents could not be read)")
        }
        for place in places {
            scrub(place, named: named, tally: &tally, now: now, deps: deps)
        }
        report(tally, onLine)
        guard tally.retry == 0 else { return }
        do {
            try FileManager.default.createDirectory(
                at: stateDir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try AtomicInstall.write(Data(today.utf8), to: marker, mode: 0o600)
        } catch {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] credential scrub marker not written: \(error.englishDescription)"))
        }
    }

    /// `~/Library/LaunchAgents`; a test process reads none unless it passes a folder.
    static var credentialScrubAgentsDir: URL {
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("jrc-no-launch-agents-\(getpid())")
        }
        return LaunchAgentService.agentsDir
    }

    /// Each line through `LogRedactor.redact`, as the recorder writes it, so a pattern never
    /// reaches across a line break. A line that is not UTF-8 keeps its bytes.
    static func redactedLog(_ data: Data) -> Data {
        Data(data.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> Data in
            // A line with a byte that is not UTF-8 is redacted as decoded (U+FFFD for the byte),
            // but keeps its bytes when redaction finds nothing.
            let decoded = String(decoding: line, as: UTF8.self)
            let redacted = LogRedactor.redact(decoded)
            return redacted == decoded ? Data(line) : Data(redacted.utf8)
        }.joined(separator: [UInt8(0x0A)]))
    }

    /// `name` without the `.recovered-<stamp>` suffix `AtomicInstall.recover` gives a file a
    /// failed swap-back left aside, so that copy is scrubbed like the file it was.
    static func unrecoveredName(_ name: String) -> String {
        guard let range = name.range(of: #"\.recovered-[0-9]+$"#, options: .regularExpression)
        else { return name }
        return String(name[..<range.lowerBound])
    }

    /// Modified within `recentLogAge` of `now`, or after it; unknown counts as recent.
    private static func isRecent(_ url: URL, now: Date) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return true }
        return Double(info.st_mtimespec.tv_sec) > now.timeIntervalSince1970 - recentLogAge
    }

    /// Mode kept and no manifest (these are not snapshots); no write once the run's hold on
    /// the tick lock is gone.
    private static func scrubDependencies(
        stillHolds: @escaping @Sendable () -> Bool
    ) -> SnapshotRewriteWalk.Dependencies {
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.stamp = { _, _ in }
        deps.mode = nil
        deps.mayWrite = stillHolds
        return deps
    }

    /// The config and log folders of the merged folders that may be changed, whether or not
    /// their names are kept. One that still waits is left: Resume would refuse a changed file.
    private static func mergedPlaces(
        under root: URL, appSupport: URL, tally: inout ScrubTally
    ) -> [ScrubPlace] {
        var places: [ScrubPlace] = []
        // `dataDirOf` only decides whose names are kept, which does not matter here.
        let found = SavedCopyFolders.find(
            root: root, appSupport: appSupport, dataDirOf: { _ in nil })
        // One entry whatever the number, since an unlisted `_merged` counts as one.
        if found.waiting > 0 {
            tally.unchecked.append("merged folders (a link, not listable, or waiting for a "
                + "merge or another Mac)")
        }
        for one in found.ready {
            let folders = one.configFolders.map { ($0, false) } + one.logFolders.map { ($0, true) }
            for (components, isLog) in folders {
                guard let folder = try? WorkspacePaths.confinedFolder(components, under: root)
                else {
                    tally.unchecked.append("a merged folder (a link or outside the workspaces "
                        + "folder)")
                    continue
                }
                places.append(ScrubPlace(
                    folder: folder, root: root, isLog: isLog,
                    isMerged: !one.isLive(components)))
            }
        }
        return places
    }

    /// `named` holds the logs a remaining launch agent writes to, nil when that is not known.
    private static func scrub(
        _ place: ScrubPlace, named: Set<String>?, tally: inout ScrubTally, now: Date,
        deps: SnapshotRewriteWalk.Dependencies
    ) {
        if place.isLog, named == nil { return }
        let dir = place.folder
        let label = place.isMerged ? "a merged folder" : dir.lastPathComponent
        // A backup is a copy of config.yaml, so it gets config.yaml's own read limit.
        let limit = place.isLog ? BoundedFile.documentLimit : ConfigLoader.maxConfigBytes
        func isLogToRedact(_ url: URL) -> Bool {
            unrecoveredName(url.lastPathComponent).lowercased().hasSuffix(".log")
                && !ScheduledRunRecorder.isRunInProgress(logURL: url)
                && named?.isDisjoint(with: LegacyResidueCleanup.forms(of: url)) == true
                && !isRecent(url, now: now)
        }
        func isConfigCopy(_ url: URL) -> Bool {
            ConfigService.isBackupName(unrecoveredName(url.lastPathComponent))
                || place.isMerged && unrecoveredName(url.lastPathComponent) == "config.yaml"
        }
        // An interrupted pass leaves the unscrubbed original at a staging name; the sweep
        // removes it once it is a day old (its own date, so usually at once), never a link.
        AtomicInstall.removeStaleStaging(in: dir, now: now, scope: .workspace)
        switch SnapshotRewriteWalk.list(
            dir: dir, limit: LegacyResidueCleanup.maxEntries,
            including: place.isLog ? isLogToRedact : isConfigCopy) {
        case .missing:
            return
        case .tooManyEntries(let limit):
            tally.unchecked.append("\(label) (over \(limit) entries)")
        case .folderFailed(let why):
            tally.unchecked.append("\(label) (\(why))")
        case .files(let folder):
            for file in folder.files {
                tally.count(SnapshotRewriteWalk.rewrite(
                    file: file, in: folder, root: place.root, limit: limit,
                    prefilter: { _ in true },
                    reduce: place.isLog ? redactedLog : ConfigService.scrubbedForBackup,
                    keepModificationDate: true, dependencies: deps), log: place.isLog)
            }
        }
    }

    private static func report(
        _ tally: ScrubTally, _ onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        var parts: [String] = []
        if tally.backups + tally.logs > 0 {
            parts.append("removed credentials from \(tally.backups) config.yaml backup "
                + "copies and \(tally.logs) run logs")
        }
        if tally.skipped > 0 {
            parts.append("\(tally.skipped) files not checked (over the size limit, a link, not "
                + "a regular file or not downloaded); checked again tomorrow")
        }
        if !tally.unchecked.isEmpty {
            parts.append("not checked: \(tally.unchecked.joined(separator: ", ")); checked "
                + "again tomorrow")
        }
        if tally.retry > 0 {
            parts.append("\(tally.retry) files could not be checked; tried again on the "
                + "next collect")
        }
        guard !parts.isEmpty else { return }
        let problem = tally.skipped + tally.retry > 0 || !tally.unchecked.isEmpty
        onLine(.init(timestamp: Date(), level: problem ? .warn : .info,
            text: "[\(problem ? "warn" : "info")] credential scrub: "
                + parts.joined(separator: "; ")))
    }
}
