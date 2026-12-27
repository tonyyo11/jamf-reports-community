import Foundation
import Synchronization
import OSLog

/// How a run ended, decided once where its record is finished (`decide`) and mapped to the
/// process exit (`exitCode(passthrough:)`). The tick's retries keep reading the run's own exit
/// code and `incomplete`, never this.
enum RunOutcome: String, Codable, Sendable {
    case ok, partial, failed, skipped

    /// The first rule that applies: a skip on purpose, a non-zero exit, nothing landed with no
    /// kind skipped as not due, anything missing, else ok.
    static func decide(
        exitCode: Int32, sheetFailures: Int = 0, incomplete: Bool, nothingLanded: Bool,
        skipped: Bool
    ) -> RunOutcome {
        if skipped { return .skipped }
        if exitCode != 0 || nothingLanded { return .failed }
        return incomplete || sheetFailures > 0 ? .partial : .ok
    }

    /// A backup, for the CLI and the scheduled path alike: one that kept nothing (no Jamf Pro
    /// part and no Protect part) with nothing short did what its configuration says, skipped.
    /// Protect short beside a Jamf Pro backup that stood is partial; jamf-cli's own 7 is failed,
    /// since a partial export is no restore point.
    static func backup(code: Int32, keptNothing: Bool, incomplete: Bool) -> RunOutcome {
        decide(
            exitCode: code, incomplete: incomplete, nothingLanded: false,
            skipped: code == 0 && keptNothing && !incomplete)
    }

    /// For a run stored without an outcome (an older build): never ok for a non-zero exit.
    static func derived(exitCode: Int32, incomplete: Bool) -> RunOutcome {
        decide(exitCode: exitCode, incomplete: incomplete, nothingLanded: false, skipped: false)
    }

    /// The process exit code. Partial is 7, jamf-cli's own "partial failure". Failed passes a
    /// real code through (a backup's jamf-cli code) and is 1 otherwise, a timeout's -2 included.
    func exitCode(passthrough: Int32) -> Int32 {
        switch self {
        case .ok, .skipped: return 0
        case .partial: return 7
        case .failed: return passthrough > 0 ? passthrough : 1
        }
    }

    /// A multi-profile run's outcome: failed, then partial, then ok, then skipped.
    static func worst(_ outcomes: [RunOutcome]) -> RunOutcome? {
        let order: [RunOutcome] = [.failed, .partial, .ok, .skipped]
        return order.first(where: outcomes.contains)
    }
}

/// A run log's last line, `[info] exit N after Ns outcome=<outcome>`. Read only as a whole line:
/// log lines carry tenant text with only control characters flattened, so a device named
/// `outcome=ok` in a run killed before its footer must not read as one.
enum RunFooter {
    struct Parsed: Equatable {
        let exitCode: Int32
        let duration: String
        /// Nil for a footer from before outcomes, or a word this build does not know.
        let outcome: RunOutcome?
    }

    static func line(exitCode: Int32, seconds: Int, outcome: RunOutcome) -> String {
        "[info] exit \(exitCode) after \(seconds)s outcome=\(outcome.rawValue)"
    }

    /// `3m 20s` is an older log's duration; an unknown outcome word keeps the exit code.
    static func parse(_ line: String) -> Parsed? {
        guard let match = line.wholeMatch(
            of: #/\[info\] exit (-?\d+) after (\d+m \d+s|\d+s)(?: outcome=([a-z]+))?/#),
            let code = Int32(match.1) else { return nil }
        return Parsed(
            exitCode: code, duration: String(match.2),
            outcome: match.3.flatMap { RunOutcome(rawValue: String($0)) })
    }
}

/// Writes the per-run artifacts that Run History and the Schedules screen read.
///
/// The headless `--scheduled-run` path (the tick and the GUI's "Run now") once wrote its output
/// only to `~/Library/Logs/JamfReports/<label>/` through a pre-2.8 plist's launchd redirect.
/// Neither `RunHistoryService` (which scans `<workspace>/automation/logs/`)
/// nor `LaunchAgentService.parse` (which reads
/// `<workspace>/automation/<label>_status.json`) ever sees those files, so
/// every native run was invisible: Run History stayed empty and Schedules
/// showed "Last Run —" with a default OK pill.
///
/// This recorder writes both artifacts:
/// - `<workspace>/automation/logs/<label>.<yyyyMMdd-HHmmss>.log` — one file
///   per run, picked up by `RunHistoryService.list`.
/// - `<workspace>/automation/<label>_status.json` — read by
///   `LaunchAgentService.parse` for the "Last Run" date and status pill.
///
/// Thread safety: log lines arrive from `@Sendable` stream callbacks; an
/// a `Mutex` guards the file handle.
final class ScheduledRunRecorder: Sendable {

    /// Per-run log files beyond this count are pruned, oldest first. Only
    /// files matching this recorder's `<label>.<timestamp>.log` pattern are
    /// pruned — legacy `.out.log` / `.err.log` files are never touched.
    static let maxRunLogs = 50
    /// Logs kept per workspace across every label. `maxRunLogs` is per label, so a schedule that
    /// runs several times a day (a split collect) never pushes another schedule's history out.
    static let maxWorkspaceRunLogs = 200

    /// The line a refused run's log ends on, before the exit footer; Run History reads it as a
    /// warning, not an OK.
    static let refusedLine = "[warn] run refused by the product guard; nothing ran"

    let logURL: URL
    let statusURL: URL

    private struct State {
        var handle: FileHandle?
        /// Guards the one-time "dropped line" warning so we emit it only once per
        /// recorder instance rather than flooding the log on every subsequent line.
        var hasWarnedHandleGone = false
        var hasWarnedWriteFailed = false
    }
    private let state = Mutex(State())
    private let started: Date
    private let label: String
    /// Hidden in each line, since every Mac on a shared workspace reads the record. A login added
    /// during a run is hidden from the next run.
    private let logins: RunRecordLogins
    /// The `[warn]` line of a run through a linked folder, written once when the record opens.
    private let linkLine: String?

    /// Returns nil when the label is not a valid LaunchAgent label, when the automation
    /// directories cannot be created, or when the log file cannot be opened — the run proceeds
    /// without recording rather than failing. A linked workspace records like any other (a run
    /// with no record reads overdue), and the record opens with the line that says so.
    init?(
        workspace: URL, label: String, now: Date = Date(), logins: RunRecordLogins? = nil
    ) {
        // Reject labels that fail the LaunchAgent validation so a
        // caller-side omission cannot write to an attacker-influenced path.
        guard LaunchAgentWriter.isValidLabel(label) else { return nil }
        self.started = now
        self.label = label
        self.logins = logins ?? RunRecordLogins(workspace: workspace)
        self.linkLine = WorkspacePaths.linkedRunWarning(workspace: workspace).map { "[warn] \($0)" }

        // A symlinked automation/ or logs/ would send run logs wherever a peer pointed it.
        guard let automationDir = WorkspacePaths.confinedFolderOrWarn(
                  ["automation"], under: workspace),
              let logsDir = WorkspacePaths.confinedFolderOrWarn(
                  ["automation", "logs"], under: workspace) else { return nil }
        let fm = FileManager.default
        do {
            // 0o700: run logs contain device serials, hostnames, and usernames. Walked by
            // descriptor, so a link that takes a name after the look above is refused.
            try WorkspacePaths.makeOwnerOnlySubfolder(["automation", "logs"], under: workspace)
        } catch {
            Self.warnUnrecorded("the logs folder could not be created: \(error.englishDescription)")
            return nil
        }

        let stamp = Self.timestamp(from: now)
        self.logURL = logsDir.appendingPathComponent("\(label).\(stamp).log")
        self.statusURL = automationDir.appendingPathComponent("\(label)_status.json")

        // 0600 atomically at create — never the process umask default.
        guard fm.createFile(
            atPath: logURL.path,
            contents: nil,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]
        ), let fh = try? FileHandle(forWritingTo: logURL) else {
            Self.warnUnrecorded("the run log could not be opened")
            return nil
        }
        state.withLock { $0.handle = fh }
        Self.markRunInProgress(fh, label: label)
        record("[info] run started \(ISO8601Time.string(now)) for \(label)")
        if let linkLine { _ = append(linkLine) }
    }

    /// For a main-actor caller: config.yaml is read off the actor, since it may be a file a
    /// synced folder has to fetch, and then the record opens.
    @MainActor
    static func opened(workspace: URL, label: String) async -> ScheduledRunRecorder? {
        let logins = await Task.detached { RunRecordLogins(workspace: workspace) }.value
        return ScheduledRunRecorder(workspace: workspace, label: label, logins: logins)
    }

    /// A run with no record never reaches Run History; the bundled agent's stderr goes nowhere,
    /// so the loss is logged here, once for every caller.
    private static func warnUnrecorded(_ reason: String) {
        AppLogger.event(.schedule, .error, "Run not recorded in Run History: \(reason)")
    }

    /// Append one line to the per-run log. A line that cannot be written is logged once per
    /// recorder (`recordWritten`) and the run goes on: a lost log line never costs the work.
    func record(_ text: String) {
        _ = recordWritten(text)
    }

    /// The line for a config.yaml that does not load. Unread names leave every other line of a
    /// run record unshown, and without this one the admin has nothing to act on, so then a
    /// sentence the app words itself (no path, name or file text) is written as it is. Otherwise,
    /// and for a decode error that quotes the file, `message` is recorded as any line is.
    /// `nothingRan` picks the product guard's wording of a linked file.
    func record(configRefusal error: Error?, nothingRan: Bool = false, or message: String) {
        guard logins.withholds, let error,
              let sentence = Self.appWorded(error, nothingRan: nothingRan) else {
            return record(message)
        }
        _ = append("[error] " + sentence, asWritten: true)
    }

    private static func appWorded(_ error: Error, nothingRan: Bool) -> String? {
        switch error as? ConfigLoader.LoadError {
        case .linked?:
            nothingRan
                ? ConfigLoader.undecodableText(error) : ConfigLoader.unreadableText(for: error)
        case .fileNotFound?, .fileTooLarge?, .notRegularFile?, .encodingError?, .folderNotListed?:
            ConfigLoader.unreadableText(for: error)
        case .decodeError(_, let underlying)?:
            underlying is YAMLCodec.CodecError ? ConfigLoader.unreadableText(for: error) : nil
        case nil:
            nil
        }
    }

    /// `record` that says whether the line reached the log, for a caller that stamps a day on
    /// the strength of it. When the log handle is gone (already closed by `finish`), emits one
    /// `AppLogger.schedule.warning` per recorder instance so the loss is visible in Console.app.
    func recordWritten(_ text: String) -> Bool {
        // The run says it again through its own log stream; the record has it from the start.
        guard text != linkLine else { return true }
        return append(text)
    }

    private func append(_ text: String, asWritten: Bool = false) -> Bool {
        // One record is one line: jamf-cli error text rides in some lines, and a
        // newline inside it would forge a second entry for the reversed tail scan.
        let flat = text.replacingOccurrences(of: #"\p{Cc}"#, with: " ", options: .regularExpression)
        // The log syncs on a shared workspace and may be tailed into a SIEM, so credentials
        // are scrubbed at write time, not only when Run History displays the line.
        let shown = LogRedactor.redact(flat)
        // The footer and the refusal line are read by their exact text.
        let kept = asWritten || RunFooter.parse(shown) != nil || shown == Self.refusedLine
        let data = ((kept ? shown : logins.hiding(in: shown)) + "\n").data(using: .utf8)
        return state.withLock { state in
            guard let handle = state.handle else {
                if !state.hasWarnedHandleGone {
                    state.hasWarnedHandleGone = true
                    AppLogger.schedule.warning(
                        "ScheduledRunRecorder: log handle gone for \(self.label, privacy: .private) — line dropped"
                    )
                }
                return false
            }
            guard let data else { return false }
            return Self.appendOrDrop(
                data, to: handle, label: label, warned: &state.hasWarnedWriteFailed)
        }
    }

    /// Append to a log handle without letting a write failure kill the process.
    ///
    /// `FileHandle.write(_:)` bridges to `-[NSFileHandle writeData:]`, which
    /// RAISES an Objective-C exception on failure. Swift cannot catch that, so
    /// it becomes an uncatchable abort. That is survivable on local disk, where
    /// writes to an open handle essentially never fail — but a workspace on a
    /// sync provider is different: the file can be evicted, the provider can go
    /// offline, or the path can vanish mid-run. It crashed a production collect
    /// on a OneDrive-hosted workspace.
    ///
    /// `write(contentsOf:)` is the throwing Swift API and reports the same
    /// failures as a catchable error. A dropped log line is the right trade:
    /// losing run-history detail must never lose the collect that produced it.
    static func appendOrDrop(
        _ data: Data,
        to handle: FileHandle,
        label: String,
        warned: inout Bool
    ) -> Bool {
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            guard !warned else { return false }
            warned = true
            AppLogger.schedule.warning(
                """
                ScheduledRunRecorder: log write failed for \(label, privacy: .private) \
                — further lines dropped: \(error.englishDescription, privacy: .private)
                """
            )
            return false
        }
    }

    /// Write the exit footer + status JSON, close the log, prune old run logs.
    ///
    /// `artifacts` are output files the run produced (workbook, HTML, CSV);
    /// they map to the `xlsx_report_path` / `html_report_path` /
    /// `inventory_csv_path` keys `LaunchAgentService.artifactLabels` reads; a CSV folder maps to
    /// `csv_folder_path`.
    ///
    /// `sheetFailures` is written as an additive `sheet_failures` key in the
    /// status JSON (0 when omitted). Existing parsers that do not read this key
    /// are unaffected.
    ///
    /// `refused` marks a run the product guard ended before it began: exit 0 so the tick does
    /// not retry, but readers of the status file must not take it for a success.
    ///
    /// A failed run records its process exit code (`RunOutcome.exitCode`): the real code, or 1
    /// for a collect where nothing landed (the tick still sees 0 for it) and for a timeout's -2;
    /// every other outcome records exit 0 and success, as older
    /// readers expect. `outcome` is written beside them for readers that know it.
    ///
    /// `failureCause` names why a failed run failed when the error says (`RunFailureCause`), as the
    /// closed word `failure_cause`; the exit code is unchanged. Only a failed run records one.
    func finish(
        outcome: RunOutcome, exitCode: Int32 = 0, sheetFailures: Int = 0, artifacts: [URL] = [],
        refused: Bool = false, failureCause: RunFailureCause? = nil
    ) {
        let seconds = max(0, Int(Date().timeIntervalSince(started).rounded()))
        let recorded: Int32 = outcome == .failed ? outcome.exitCode(passthrough: exitCode) : 0
        if refused { record(Self.refusedLine) }
        record(RunFooter.line(exitCode: recorded, seconds: seconds, outcome: outcome))

        closeHandle()

        writeStatusJSON(
            exitCode: recorded, outcome: outcome, sheetFailures: sheetFailures,
            artifacts: artifacts, refused: refused, failureCause: failureCause)
        let logs = logURL.deletingLastPathComponent()
        Self.pruneRunLogs(in: logs, keep: Self.maxRunLogs, label: label)
        Self.pruneRunLogs(in: logs, keep: Self.maxWorkspaceRunLogs)
    }

    private func closeHandle() {
        state.withLock {
            try? $0.handle?.close()
            $0.handle = nil
        }
    }

    /// Close the log and delete it, leaving the previous status file as it was. For a run
    /// that never began, such as a collect that was refused: nothing ran, so Run
    /// History should not list it.
    func discard() {
        closeHandle()
        do {
            try FileManager.default.removeItem(at: logURL)
        } catch {
            AppLogger.schedule.warning(
                """
                ScheduledRunRecorder: could not discard \(self.label, privacy: .private): \
                \(error.englishDescription, privacy: .private)
                """
            )
        }
    }

    // MARK: - Status JSON

    private func writeStatusJSON(
        exitCode: Int32, outcome: RunOutcome, sheetFailures: Int, artifacts: [URL], refused: Bool,
        failureCause: RunFailureCause?
    ) {
        var payload: [String: Any] = [
            "finished_at": ISO8601Time.string(Date()),
            "success": exitCode == 0,
            "exit_code": Int(exitCode),
            "outcome": outcome.rawValue,
            "label": label,
            // Additive key — parsers that don't read it are unaffected.
            "sheet_failures": sheetFailures,
        ]
        if refused { payload["refused"] = true }
        // A cause belongs to a failure. It is not an attention key, so the next run's rewrite
        // drops it with the failure it names.
        if outcome == .failed, let failureCause { payload["failure_cause"] = failureCause.rawValue }
        for url in artifacts {
            // A folder is told by its name: a profile such as `acme.example.com` puts a dot in
            // the name, so the extension says nothing.
            if ReportEngine.isCSVFolderName(url.lastPathComponent) {
                payload["csv_folder_path"] = url.path
                continue
            }
            switch url.pathExtension.lowercased() {
            case "xlsx": payload["xlsx_report_path"] = url.path
            case "html": payload["html_report_path"] = url.path
            case "csv": payload["inventory_csv_path"] = url.path
            default: break
            }
        }
        // The open attention items outlive the run that recorded them (`AttentionLog`).
        payload.merge(AttentionLog.storedKeys(in: statusURL)) { current, _ in current }
        let fm = FileManager.default
        do {
            try Self.replaceStatusFile(at: statusURL, with: payload)
        } catch {
            // The stale status file (if any) now has the PREVIOUS run's data.
            // Remove it so absence is unambiguous — a missing file is better
            // than wrong data masquerading as current.
            if fm.fileExists(atPath: statusURL.path) {
                do {
                    try fm.removeItem(at: statusURL)
                } catch let removeError {
                    AppLogger.schedule.error(
                        "ScheduledRunRecorder: failed to remove stale status JSON for \(self.label, privacy: .private): \(removeError.englishDescription, privacy: .private)"
                    )
                }
            }
            AppLogger.schedule.error(
                "ScheduledRunRecorder: writeStatusJSON failed for \(self.label, privacy: .private): \(error.englishDescription, privacy: .private)"
            )
        }
    }

    /// Writes `payload` to `statusURL` as a 0600 file, replacing a link at that name.
    static func replaceStatusFile(at statusURL: URL, with payload: [String: Any]) throws {
        let data = try JSONSerialization.checkedData(
            withJSONObject: payload, options: [.sortedKeys])
        try AtomicInstall.write(data, to: statusURL, mode: 0o600)
    }

    // MARK: - In progress

    /// While the recorder has its log open it holds an advisory exclusive lock on it, which the
    /// kernel drops when the handle closes or the process dies. That is what tells a run that
    /// is still going from one that was killed: neither has an exit footer. A filesystem
    /// without `flock` leaves the run unproven, and Run History then reads it as interrupted.
    private static func markRunInProgress(_ handle: FileHandle, label: String) {
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) != 0 else { return }
        AppLogger.schedule.info(
            """
            ScheduledRunRecorder: no run lock for \(label, privacy: .private) \
            (errno \(errno, privacy: .public)) — Run History cannot show it as running
            """
        )
    }

    /// True while a recorder in any process holds `logURL` open for writing.
    static func isRunInProgress(logURL: URL) -> Bool {
        // Non-blocking and type-checked, so a FIFO or link a peer planted at the name reads as
        // not running instead of hanging the open.
        let fd = open(logURL.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    // MARK: - Naming + pruning

    private static func stampFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }

    static func timestamp(from date: Date) -> String {
        stampFormatter().string(from: date)
    }

    /// When the run that wrote the log named `name` started, from the stamp in the name;
    /// nil for a log this recorder did not write.
    static func startDate(fromLogName name: String) -> Date? {
        guard let range = name.range(of: #"\.\d{8}-\d{6}\.log$"#, options: .regularExpression)
        else { return nil }
        let stamp = name[range].dropFirst().dropLast(".log".count)
        return stampFormatter().date(from: String(stamp))
    }

    /// Matches `<anything>.<yyyyMMdd-HHmmss>.log` — only files this recorder wrote.
    static func isRecorderLogName(_ name: String) -> Bool {
        name.range(of: #"\.\d{8}-\d{6}\.log$"#, options: .regularExpression) != nil
    }

    /// Matches `<label>.<yyyyMMdd-HHmmss>.log` exactly, so a longer label that starts with
    /// `label` (another profile's schedule) does not.
    static func isLogName(_ name: String, of label: String) -> Bool {
        name.hasPrefix(label + ".")
            && String(name.dropFirst(label.count + 1))
                .range(of: #"^\d{8}-\d{6}\.log$"#, options: .regularExpression) != nil
    }

    /// Delete recorder-written run logs beyond the newest `keep`, only `label`'s when given.
    /// Files not matching the recorder naming pattern are never touched. `sparing` is the log a
    /// recorder holds open: it is neither counted nor deleted, so a caller that prunes after
    /// opening it passes `keep - 1`. A peer's log dated ahead of ours cannot push it out.
    static func pruneRunLogs(
        in dir: URL, keep: Int, label: String? = nil, sparing: URL? = nil
    ) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let runLogs = entries
            .filter { url in
                let name = url.lastPathComponent
                guard name != sparing?.lastPathComponent else { return false }
                return label.map { isLogName(name, of: $0) } ?? isRecorderLogName(name)
            }
            .sorted { lhs, rhs in
                let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
                return lhsDate > rhsDate
            }
        guard runLogs.count > keep else { return }
        for url in runLogs.dropFirst(keep) {
            try? fm.removeItem(at: url)
        }
    }
}
