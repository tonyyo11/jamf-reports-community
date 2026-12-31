import Foundation

/// Reads completed run logs from `~/Jamf-Reports/<profile>/automation/logs/*.log`.
///
/// All path operations canonicalize against the expected directory and verify the
/// result stays inside `~/Jamf-Reports/<profile>/automation/logs/` after symlink
/// resolution — preventing directory traversal via crafted filenames or symlinks.
enum RunHistoryService {

    struct RunSummary: Identifiable, Sendable {
        var id: String { logURL.lastPathComponent }
        let logURL: URL
        let label: String
        let name: String
        /// When the run started, not when its log was last written.
        let date: Date
        let exitCode: Int32?
        /// `.warn` for a run with no outcome; `isRunning` says whether it is still going.
        let status: Schedule.LastStatus
        let duration: String?
        /// No exit footer yet and the recorder still has the log open.
        var isRunning: Bool = false
    }

    // MARK: - List

    /// All run summaries for `profile`, newest first. Returns [] for invalid profiles.
    static func list(profile: String) -> [RunSummary] {
        guard let logsDir = try? WorkspacePaths.runHistoryDir(for: profile) else { return [] }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: logsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let safeDirPath = logsDir.resolvingSymlinksInPath().path
        let safeDirPrefix = safeDirPath + "/"

        return entries
            .filter { $0.pathExtension == "log" }
            .compactMap { url -> RunSummary? in
                let resolved = url.resolvingSymlinksInPath()
                let resolvedPath = resolved.path
                guard resolvedPath == safeDirPath || resolvedPath.hasPrefix(safeDirPrefix) else {
                    return nil
                }

                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let label = url.deletingPathExtension().lastPathComponent
                let (exitCode, duration, logText) = parseLogTail(from: url)
                let started = ScheduledRunRecorder.startDate(fromLogName: url.lastPathComponent)
                let isRunning = exitCode == nil
                    && ScheduledRunRecorder.isRunInProgress(logURL: resolved)
                let status = runStatus(exitCode: exitCode, logText: logText)
                return RunSummary(
                    logURL: resolved,
                    label: label,
                    name: humanName(from: label),
                    date: started ?? mtime,
                    exitCode: exitCode,
                    status: status,
                    duration: duration,
                    isRunning: isRunning
                )
            }
            .sorted { $0.date > $1.date }
    }

    /// The newest finished run of each run label in `profile`'s Run History, keyed by the label
    /// without its `.yyyyMMdd-HHmmss` stamp. The schedule list's status pill reads this, so the
    /// pill and Run History judge a run the same way.
    static func newestFinishedRuns(profile: String) -> [String: RunSummary] {
        var newest: [String: RunSummary] = [:]
        for run in list(profile: profile) where !run.isRunning {
            let label = run.label.replacingOccurrences(
                of: #"\.\d{8}-\d{6}$"#, with: "", options: .regularExpression)
            if newest[label] == nil { newest[label] = run }
        }
        return newest
    }

    // MARK: - Load log

    /// Read `url` into classified log lines, capping at 5 MB (tail for larger files).
    /// Validates that the resolved path is inside `~/Jamf-Reports/<profile>/automation/logs/`,
    /// or the logs folder a linked workspace leads to. A refusal reads as one line saying the
    /// log was not read, never as an empty log.
    static func loadLog(_ url: URL) -> [CLIBridge.LogLine] {
        let unread = [CLIBridge.LogLine(
            timestamp: Date(), level: .warn, text: "[warn] this log could not be read")]
        guard isInsideLogsDir(url) else { return unread }

        // A link or FIFO planted at the log's name is refused; `isInsideLogsDir` has already
        // judged where the name leads.
        let maxBytes = 5 * 1024 * 1024
        // Redact credential patterns before surfacing log lines to clipboard/file
        // exports or the Runs UI. jamf-cli should not echo secrets, but a future
        // debug-mode flag or upstream regression could; the on-disk file is left
        // untouched so admins still have the raw record for investigation.
        // The whole text is redacted in one pass, before any cut, so multi-line patterns
        // (e.g. a bearer token split by a continuation line) are caught.
        guard let (data, truncated) = try? BoundedFile.redactedTail(
            url, limit: maxBytes,
            redact: { read in
                LogRedactor.redact(
                    String(data: read, encoding: .utf8)
                        ?? String(data: read, encoding: .isoLatin1) ?? "")
            })
        else { return unread }

        var lines: [CLIBridge.LogLine] = []
        if truncated {
            lines.append(.init(timestamp: Date(), level: .warn, text: BoundedFile.cutNotice))
        }
        let redactedText = String(decoding: data, as: UTF8.self)
        for line in redactedText.components(separatedBy: "\n") where !line.isEmpty {
            lines.append(.init(
                timestamp: Date(),
                level: CLIBridge.LogLevel.from(line: line),
                text: line
            ))
        }
        return lines
    }

    // MARK: - Private

    /// Validate `url` resolves inside `<workspaces-root>/<valid-profile>/automation/logs/`.
    ///
    /// Checks the configured root AND the default one. `list(profile:)` resolves
    /// logs through `WorkspacePaths.runHistoryDir`, which follows the configured
    /// root — so while this hardcoded `~/Jamf-Reports`, moving the workspace to
    /// a team folder made `list` enumerate real logs that this then rejected,
    /// and every run's log body rendered empty with no error shown. The default
    /// stays accepted so logs written before a move remain readable.
    private static func isInsideLogsDir(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        let roots = [ProfileService.workspacesRoot(), WorkspaceRootStore.defaultRoot]
        return roots.contains { root in
            let prefix = root.resolvingSymlinksInPath().path + "/"
            guard resolved.path.hasPrefix(prefix) else { return false }
            let parts = String(resolved.path.dropFirst(prefix.count))
                .components(separatedBy: "/")
            // Expected: <profile>/automation/logs/<file>.log → 4 components minimum
            return parts.count >= 4
                && ProfileName.name(fromPathComponent: parts[0]).map(ProfileService.isValid) == true
                && parts[1] == "automation"
                && parts[2] == "logs"
        } || isLinkedWorkspaceLogsFolder(resolved.deletingLastPathComponent())
    }

    /// Whether `folder`, already resolved, is the logs folder of a workspace that is a link: it
    /// lists and writes its logs where the link leads, outside the workspaces roots. Only that
    /// link is followed: a linked `automation` or `logs` folder resolves elsewhere.
    /// `name`, when given, is the one workspace whose folder counts.
    static func isLinkedWorkspaceLogsFolder(_ folder: URL, of name: String? = nil) -> Bool {
        let wanted = name.map(ProfileName.folderKey)
        return ProfileService.workspaceSearchRoots().contains { root in
            let workspaces = (try? ProfileService.rootEntries(of: root)) ?? []
            return workspaces.contains { workspace in
                ProfileName.name(fromPathComponent: workspace.lastPathComponent)
                    .map {
                        ProfileService.isValid($0)
                            && (wanted == nil || ProfileName.folderKey($0) == wanted)
                    } == true
                    && workspace.resolvingSymlinksInPath()
                        .appendingPathComponent("automation/logs").path == folder.path
            }
        }
    }

    /// Convert a plist/log label like
    /// `com.github.tonyyo11.jamf-reports-community.profile.daily-snapshot.out`
    /// to `"Daily Snapshot"`.
    static func humanName(from label: String) -> String {
        // The background item's own records (tick-level failures) carry no profile part.
        let unstamped = label.replacingOccurrences(
            of: #"\.\d{8}-\d{6}$"#, with: "", options: .regularExpression)
        if unstamped == AutomationHealth.tickerLabel { return "Background item" }
        if unstamped == WorkspaceStore.appRefreshRunLabel { return "Background refresh" }
        if unstamped == WorkspaceStore.appCollectRunLabel { return "Manual collect" }
        let prefix = "\(LaunchAgentWriter.labelPrefix)."
        guard label.hasPrefix(prefix) else { return label }
        let tail = String(label.dropFirst(prefix.count))
        guard let dot = tail.firstIndex(of: ".") else { return tail }
        var slug = String(tail[tail.index(after: dot)...])
        // Per-run logs written by ScheduledRunRecorder carry a trailing
        // `.yyyyMMdd-HHmmss` run timestamp — strip it from the display name.
        if let stamp = slug.range(of: #"\.\d{8}-\d{6}$"#, options: .regularExpression) {
            slug.removeSubrange(stamp)
        }
        if slug.hasSuffix(".out") || slug.hasSuffix(".err") {
            slug = String(slug.dropLast(4))
        }
        return displayName(fromSlug: slug)
    }

    /// Words of a run-label slug that are acronyms, shown upper case.
    private static let slugAcronyms: Set<String> = [
        "cli", "csv", "html", "pdf", "ea", "eas", "mdm", "ddm", "sofa", "api", "xlsx", "ui",
    ]

    /// "cli-generate" -> "CLI Generate": title case as `capitalized` gave, acronyms upper case.
    static func displayName(fromSlug slug: String) -> String {
        slug.split(separator: "-").map { part in
            let word = String(part)
            if slugAcronyms.contains(word.lowercased()) { return word.uppercased() }
            return word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }.joined(separator: " ")
    }

    /// The row's status: the footer's `outcome` first, then the exit code and the tail's markers.
    /// A skip other than a refusal (a stand-down, a School backup skip) keeps those rules.
    static func runStatus(exitCode: Int32?, logText: String) -> Schedule.LastStatus {
        switch footer(in: logText)?.outcome {
        case .ok: return .ok
        case .partial: return .partial
        case .failed: return .fail
        case .skipped, nil: break
        }
        // No exit footer and no failure marker: still running, or the run never recorded an
        // outcome (e.g. killed mid-flight). Do not read that as success.
        guard let code = exitCode else { return .warn }
        if code == 0 && logText.contains(ScheduledRunRecorder.refusedLine) { return .warn }
        if code == 0 && isPartialRun(logTailText: logText) { return .partial }
        return code == 0 ? .ok : .fail
    }

    /// The recorder's footer, read only from the tail's last non-empty line (`RunFooter`).
    static func footer(in tail: String) -> RunFooter.Parsed? {
        tail.components(separatedBy: "\n").last(where: { !$0.isEmpty }).flatMap(RunFooter.parse)
    }

    /// Read the last 1 KB of a log to infer exit code, duration, and tail text
    /// (returned for `isPartialRun` log-marker fallback). Exit code is `nil`
    /// when no `exit N` footer or failure marker was found — a crashed run
    /// must never be fabricated as `0`/success.
    static func parseLogTail(from url: URL) -> (Int32?, String?, String) {
        guard let (data, _) = try? BoundedFile.readTail(url, limit: 1024) else {
            return (nil, nil, "")
        }
        // Lossy: the cut can land inside a character, and the footer is on the last line.
        let text = String(decoding: data, as: UTF8.self)

        // Exit code and duration come from the footer alone, never from a `\d+s` or an `exit N`
        // elsewhere in the tail: a cadence label in a `[skip] … not due` line once read as a
        // two-day duration, and server text can carry an `exit 0`.
        if let footer = footer(in: text) { return (footer.exitCode, footer.duration, text) }
        let hasFatal = text.components(separatedBy: "\n")
            .contains { CLIBridge.LogLevel.from(line: $0) == .fail }
        return (hasFatal ? 1 : nil, nil, text)
    }

    /// True when a run's log tail holds a `[partial]` line. `runStatus` asks it only when the log's
    /// last line gives no ok, partial or failed outcome; Run History and the schedule list show
    /// that status. On a shared workspace a peer can write the log too.
    static func isPartialRun(logTailText: String) -> Bool {
        logTailText.components(separatedBy: "\n")
            .contains { $0.drop(while: \.isWhitespace).hasPrefix("[partial]") }
    }

}
