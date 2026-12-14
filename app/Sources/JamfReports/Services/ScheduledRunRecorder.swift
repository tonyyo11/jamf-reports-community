import Foundation
import Synchronization
import OSLog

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

    /// Returns nil when the label is not a valid LaunchAgent label, when the
    /// automation directories cannot be created, or when the log file cannot
    /// be opened — the run proceeds without recording rather than failing.
    init?(workspace: URL, label: String, now: Date = Date()) {
        // Reject labels that fail the LaunchAgent validation so a
        // caller-side omission cannot write to an attacker-influenced path.
        guard LaunchAgentWriter.isValidLabel(label) else { return nil }
        self.started = now
        self.label = label

        // A symlinked automation/ or logs/ would send run logs wherever a peer pointed it.
        guard let automationDir = WorkspacePaths.confinedFolderOrWarn(
                  ["automation"], under: workspace),
              let logsDir = WorkspacePaths.confinedFolderOrWarn(
                  ["automation", "logs"], under: workspace) else { return nil }
        let fm = FileManager.default
        do {
            // 0o700: run logs contain device serials, hostnames, and usernames.
            try fm.createDirectory(
                at: logsDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            Self.warnUnrecorded("the logs folder could not be created: \(error)")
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
    }

    /// A run with no record never reaches Run History; the bundled agent's stderr goes nowhere,
    /// so the loss is logged here, once for every caller.
    private static func warnUnrecorded(_ reason: String) {
        AppLogger.event(.schedule, .error, "Run not recorded in Run History: \(reason)")
    }

    /// Append one line to the per-run log. When the log handle is gone (already
    /// closed by `finish`), emits one `AppLogger.schedule.warning` per recorder
    /// instance so the loss is visible in Console.app.
    func record(_ text: String) {
        // One record is one line: jamf-cli error text rides in some lines, and a
        // newline inside it would forge a second entry for the reversed tail scan.
        let flat = text.replacingOccurrences(of: #"\p{Cc}"#, with: " ", options: .regularExpression)
        // The log syncs on a shared workspace and may be tailed into a SIEM, so credentials
        // are scrubbed at write time, not only when Run History displays the line.
        let data = (LogRedactor.redact(flat) + "\n").data(using: .utf8)
        state.withLock { state in
            guard let handle = state.handle else {
                if !state.hasWarnedHandleGone {
                    state.hasWarnedHandleGone = true
                    AppLogger.schedule.warning(
                        "ScheduledRunRecorder: log handle gone for \(self.label, privacy: .private) — line dropped"
                    )
                }
                return
            }
            guard let data else { return }
            Self.appendOrDrop(data, to: handle, label: label, warned: &state.hasWarnedWriteFailed)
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
    ) {
        do {
            try handle.write(contentsOf: data)
        } catch {
            guard !warned else { return }
            warned = true
            AppLogger.schedule.warning(
                """
                ScheduledRunRecorder: log write failed for \(label, privacy: .private) \
                — further lines dropped: \(error.englishDescription, privacy: .private)
                """
            )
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
    func finish(
        exitCode: Int32, sheetFailures: Int = 0, artifacts: [URL] = [], refused: Bool = false
    ) {
        let seconds = max(0, Int(Date().timeIntervalSince(started).rounded()))
        if refused { record(Self.refusedLine) }
        record("[info] exit \(exitCode) after \(seconds)s")

        closeHandle()

        writeStatusJSON(
            exitCode: exitCode, sheetFailures: sheetFailures, artifacts: artifacts,
            refused: refused)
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
        exitCode: Int32, sheetFailures: Int, artifacts: [URL], refused: Bool
    ) {
        var payload: [String: Any] = [
            "finished_at": ISO8601Time.string(Date()),
            "success": exitCode == 0,
            "exit_code": Int(exitCode),
            "label": label,
            // Additive key — parsers that don't read it are unaffected.
            "sheet_failures": sheetFailures,
        ]
        if refused { payload["refused"] = true }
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
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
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
    /// Files not matching the recorder naming pattern are never touched.
    static func pruneRunLogs(in dir: URL, keep: Int, label: String? = nil) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let runLogs = entries
            .filter { url in
                let name = url.lastPathComponent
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
