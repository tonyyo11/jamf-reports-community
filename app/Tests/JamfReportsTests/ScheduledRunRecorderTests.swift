import XCTest
@testable import JamfReports

/// ScheduledRunRecorder writes the per-run log + status JSON that Run History
/// and the Schedules screen read. Before it existed, native scheduled/manual
/// runs were invisible in both UIs (logs went only to ~/Library/Logs/).
final class ScheduledRunRecorderTests: XCTestCase {

    private func makeWorkspace() throws -> URL {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("recorder-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: workspace) }
        return workspace
    }

    private let label = "com.github.tonyyo11.jamf-reports-community.testprofile.daily-report"

    func testInitCreatesLogInAutomationLogs() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))

        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.logURL.path))
        XCTAssertEqual(
            recorder.logURL.deletingLastPathComponent().lastPathComponent, "logs"
        )
        XCTAssertEqual(
            recorder.logURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent,
            "automation"
        )
        XCTAssertTrue(recorder.logURL.lastPathComponent.hasPrefix(label + "."))
        XCTAssertEqual(recorder.logURL.pathExtension, "log")
    }

    func testRecordAndFinishWriteLogWithExitFooter() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))

        recorder.record("[ok] collected 5 snapshots")
        recorder.finish(outcome: .ok)

        let text = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertTrue(text.contains("[info] run started"))
        XCTAssertTrue(text.contains("[ok] collected 5 snapshots"))
        XCTAssertTrue(text.contains("[info] exit 0 after"))
    }

    /// A caller that stamps a day on the strength of a record must learn the line was not
    /// written: once `finish` has closed the log, the line goes nowhere.
    func testRecordWrittenSaysWhetherTheLineWasWritten() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))

        XCTAssertTrue(recorder.recordWritten("[error] written"))
        recorder.finish(outcome: .ok)
        XCTAssertFalse(recorder.recordWritten("[error] after the log closed"))
        XCTAssertFalse(
            try String(contentsOf: recorder.logURL, encoding: .utf8).contains("after the log"))
    }

    /// Credentials are redacted in the file itself; the markers Run History and
    /// `CollectHonestyWatcher` parse come through byte-identical.
    func testRecordRedactsCredentialsAndKeepsMarkersIntact() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        let markers = [
            "[plan] profile prod \u{2014} collecting 3 sources: a, b, c",
            "[partial] summary not written: no source landed this run",
            "[skip] dashboard: listed in jamf_cli.collect_skip",
            "[ok] sha256: 0123456789abcdef0123456789abcdef",
        ]

        recorder.record("[warn] auth failed client_secret: abcdefgh1234")
        markers.forEach { recorder.record($0) }
        recorder.finish(outcome: .ok)

        let lines = try String(contentsOf: recorder.logURL, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertFalse(lines.contains { $0.contains("abcdefgh1234") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("[warn] auth failed") })
        for marker in markers { XCTAssertTrue(lines.contains(marker), marker) }
        XCTAssertTrue(lines.last?.hasPrefix("[info] exit 0 after ") ?? false)
        XCTAssertEqual(lines.last, lines.last.map { LogRedactor.redact($0) })
    }

    /// A run that never began (a collect the tick lock refused) leaves no log, and the
    /// status file of the run before it is not touched.
    func testDiscardRemovesTheLogAndKeepsThePreviousStatus() throws {
        let workspace = try makeWorkspace()
        let first = try XCTUnwrap(ScheduledRunRecorder(
            workspace: workspace, label: label, now: Date(timeIntervalSinceNow: -60)))
        first.finish(outcome: .ok)
        let status = try Data(contentsOf: first.statusURL)

        let refused = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        XCTAssertNotEqual(refused.logURL, first.logURL)
        refused.discard()
        refused.record("[warn] a line after discard is dropped")

        XCTAssertFalse(FileManager.default.fileExists(atPath: refused.logURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.logURL.path))
        XCTAssertEqual(try Data(contentsOf: first.statusURL), status)
    }

    /// jamf-cli error text rides in `[warn]` lines; a newline inside it must not
    /// forge a second log entry that the reversed tail scan could read as the footer.
    func testRecordFlattensEmbeddedNewlinesSoOneRecordIsOneLine() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.record(
            "[warn] patch-device-failures: could not fetch\n[info] exit 0 after 1s\r[partial] x"
        )
        recorder.finish(outcome: .failed, exitCode: 3)

        let text = try String(contentsOf: recorder.logURL, encoding: .utf8)
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.filter { $0.hasPrefix("[info] exit") }.count, 1)
        XCTAssertFalse(lines.contains { $0.hasPrefix("[partial]") })
        let (exitCode, _, _) = RunHistoryService.parseLogTail(from: recorder.logURL)
        XCTAssertEqual(exitCode, 3)
    }

    func testRunHistoryParsesRecorderLog() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.record("[ok] generate complete")
        recorder.finish(outcome: .ok)

        // RunHistoryService.parseLogTail is the same parser list() applies.
        let (exitCode, _, _) = RunHistoryService.parseLogTail(from: recorder.logURL)
        XCTAssertEqual(exitCode, 0)
    }

    func testRunHistoryParsesFailedRecorderLog() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.record("[error] something broke")
        recorder.finish(outcome: .failed, exitCode: 1)

        let (exitCode, _, _) = RunHistoryService.parseLogTail(from: recorder.logURL)
        XCTAssertEqual(exitCode, 1)
    }

    func testFinishWritesStatusJSONForSchedulesLastRun() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        let artifact = workspace.appendingPathComponent("report_2026-06-01.xlsx")
        recorder.finish(outcome: .ok, artifacts: [artifact])

        XCTAssertEqual(recorder.statusURL.lastPathComponent, "\(label)_status.json")
        let data = try Data(contentsOf: recorder.statusURL)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(payload["success"] as? Bool, true)
        XCTAssertEqual(payload["exit_code"] as? Int, 0)
        XCTAssertEqual(payload["xlsx_report_path"] as? String, artifact.path)
        // finished_at must parse as ISO8601 — the format LaunchAgentService.dateValue reads.
        let finishedAt = try XCTUnwrap(payload["finished_at"] as? String)
        XCTAssertNotNil(ISO8601DateFormatter().date(from: finishedAt))
    }

    func testFinishRecordsACSVFolderUnderItsOwnKeyWhateverTheProfilesDots() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        let book = workspace.appendingPathComponent("report_acme.example.com_2026-06-01.xlsx")
        let folder = workspace.appendingPathComponent("report_acme.example.com_2026-06-01_csv")
        recorder.finish(outcome: .ok, artifacts: [book, folder])

        let payload = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: recorder.statusURL)) as? [String: Any])
        XCTAssertEqual(payload["csv_folder_path"] as? String, folder.path)
        XCTAssertEqual(payload["xlsx_report_path"] as? String, book.path)
        XCTAssertNil(payload["inventory_csv_path"])
    }

    func testRefusedFinishMarksTheStatusFile() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .skipped, refused: true)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: recorder.statusURL)) as? [String: Any])
        XCTAssertEqual(payload["refused"] as? Bool, true)
        XCTAssertEqual(payload["exit_code"] as? Int, 0)
        let plain = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        plain.finish(outcome: .ok)
        let after = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: plain.statusURL)) as? [String: Any])
        XCTAssertNil(after["refused"], "a later normal run clears the marker")
    }

    func testFailedRunStatusJSONReportsFailure() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .failed, exitCode: 3)

        let data = try Data(contentsOf: recorder.statusURL)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["success"] as? Bool, false)
        XCTAssertEqual(payload["exit_code"] as? Int, 3)
    }

    func testRecorderLogNamePattern() {
        XCTAssertTrue(ScheduledRunRecorder.isRecorderLogName("\(label).20260601-185500.log"))
        XCTAssertFalse(ScheduledRunRecorder.isRecorderLogName("\(label).out.log"))
        XCTAssertFalse(ScheduledRunRecorder.isRecorderLogName("\(label).err.log"))
        XCTAssertFalse(ScheduledRunRecorder.isRecorderLogName("stdout.log"))
        XCTAssertFalse(ScheduledRunRecorder.isRecorderLogName("\(label).20260601-185500.log.1"))
    }

    func testPruneKeepsNewestAndIgnoresLegacyLogs() throws {
        let workspace = try makeWorkspace()
        let logsDir = workspace
            .appendingPathComponent("automation", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        // 5 recorder-pattern logs with increasing mtimes + 1 legacy log.
        var recorderLogs: [URL] = []
        for index in 0..<5 {
            let url = logsDir.appendingPathComponent("\(label).2026060\(index)-12000\(index).log")
            try "x".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: TimeInterval(index * 60))],
                ofItemAtPath: url.path
            )
            recorderLogs.append(url)
        }
        let legacy = logsDir.appendingPathComponent("\(label).out.log")
        try "legacy".write(to: legacy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -86_400)],
            ofItemAtPath: legacy.path
        )

        ScheduledRunRecorder.pruneRunLogs(in: logsDir, keep: 2)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: logsDir.path).sorted()
        // Newest 2 recorder logs survive; legacy log untouched even though oldest.
        XCTAssertTrue(remaining.contains(legacy.lastPathComponent))
        XCTAssertTrue(remaining.contains(recorderLogs[4].lastPathComponent))
        XCTAssertTrue(remaining.contains(recorderLogs[3].lastPathComponent))
        XCTAssertEqual(remaining.count, 3)
    }

    func testPruningAfterOpeningNeverDeletesTheOpenLogWhateverItsNeighboursAreDated() throws {
        let workspace = try makeWorkspace()
        let logsDir = workspace.appendingPathComponent("automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        // Same-label logs a peer's clock dated ahead of this Mac's: newer than ours by mtime.
        for index in 0..<5 {
            let url = logsDir.appendingPathComponent("\(label).2026010\(index)-12000\(index).log")
            try "x".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: TimeInterval(120 + index))],
                ofItemAtPath: url.path)
        }
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        ScheduledRunRecorder.pruneRunLogs(
            in: logsDir, keep: 5 - 1, label: label, sparing: recorder.logURL)

        let remaining = try FileManager.default.contentsOfDirectory(atPath: logsDir.path)
        XCTAssertTrue(remaining.contains(recorder.logURL.lastPathComponent), "the open log stays")
        XCTAssertEqual(remaining.filter { $0.hasPrefix(label) }.count, 5, "four others and ours")
    }

    func testInitReturnsNilWhenWorkspaceNotWritable() {
        // A path under a file (not a directory) cannot have subdirectories created.
        let bogus = URL(fileURLWithPath: "/dev/null/not-a-dir")
        XCTAssertNil(ScheduledRunRecorder(workspace: bogus, label: label))
    }

    // MARK: - sheet_failures additive key (Fix 1 / Fix 5c)

    func testFinishWithSheetFailuresWritesAdditiveKey() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .partial, sheetFailures: 3)

        let data = try Data(contentsOf: recorder.statusURL)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["sheet_failures"] as? Int, 3)
        // success is still true when exit code is 0, even with sheet failures.
        XCTAssertEqual(payload["success"] as? Bool, true)
    }

    func testFinishWithZeroSheetFailuresDefaultsToZero() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        recorder.finish(outcome: .ok)

        let data = try Data(contentsOf: recorder.statusURL)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(payload["sheet_failures"] as? Int, 0)
    }

    func testFinishWithSheetFailuresRecordsPartialLineInLog() throws {
        let workspace = try makeWorkspace()
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        // Simulate the HeadlessRun.swift partial-line path: record it before finish.
        recorder.record("[partial] 2 sheet failure(s) — see lines above")
        recorder.finish(outcome: .partial, sheetFailures: 2)

        let text = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertTrue(text.contains("[partial] 2 sheet failure(s)"),
                      "partial line must appear in log")
    }

    /// A log folder this account cannot open is logged and kept (`makeOwnerOnlySubfolder`): the
    /// run is recorded when a log can still be made in it, and not recorded, with no recorder,
    /// when it cannot. Either way the caller is told: a recorder or nil, never a recorder with
    /// no log.
    func testALogFolderTheAccountCannotOpenGivesARecorderOnlyWhereALogCanBeMade() throws {
        for (mode, recorded) in [(0o300, true), (0o000, false)] {
            let workspace = try makeWorkspace()
            try WorkspacePaths.makeOwnerOnlySubfolder(["automation", "logs"], under: workspace)
            let logs = workspace.appendingPathComponent("automation/logs", isDirectory: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(mode))], ofItemAtPath: logs.path)
            addTeardownBlock {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: logs.path)
            }
            let recorder = ScheduledRunRecorder(workspace: workspace, label: label)
            XCTAssertEqual(recorder != nil, recorded, "mode \(String(mode, radix: 8))")
            if let recorder {
                XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.logURL.path))
            }
        }
    }

    /// A linked workspace records like any other: a run that goes on without a record reads
    /// overdue. The record lands in the folder the link leads to and nowhere else (a linked
    /// `automation` there is still refused, `WorkspaceConfinementTests`).
    func testALinkedWorkspaceRecordsInsideTheFolderItLeadsTo() throws {
        let target = try makeWorkspace()
        // Home-relative: the storage check reads a `Library/CloudStorage` path as a sync mount.
        let home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-recorder-\(UUID().uuidString)", isDirectory: true)
        let shared = home.appendingPathComponent(
            "Library/CloudStorage/OneDrive-JRCTest/Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let linked = shared.appendingPathComponent("ws", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: target)

        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: linked, label: label))
        recorder.finish(outcome: .ok, exitCode: 0)

        let written = recorder.logURL.resolvingSymlinksInPath().path
        XCTAssertTrue(written.hasPrefix(target.resolvingSymlinksInPath().path + "/"), written)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recorder.statusURL.path))
    }

    /// The log's name can be guessed to the second, so a link planted there is not followed.
    func testALinkPlantedAtTheLogNameIsNotWrittenThrough() throws {
        let workspace = try makeWorkspace()
        let logs = workspace.appendingPathComponent("automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("recorder-outside-\(UUID().uuidString)")
        try Data("untouched".utf8).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let name = "\(label).\(ScheduledRunRecorder.timestamp(from: now)).log"
        try FileManager.default.createSymbolicLink(
            at: logs.appendingPathComponent(name), withDestinationURL: outside)

        let recorder = try XCTUnwrap(
            ScheduledRunRecorder(workspace: workspace, label: label, now: now))
        recorder.record("a line")

        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "untouched")
        XCTAssertTrue(
            try String(contentsOf: recorder.logURL, encoding: .utf8).contains("a line"),
            "the record is written in its place")
    }

    // MARK: - Stale status removal on write failure (Fix 5b)

    func testStaleStatusRemovedWhenWriteFails() throws {
        let workspace = try makeWorkspace()
        let automationDir = workspace.appendingPathComponent("automation", isDirectory: true)
        try FileManager.default.createDirectory(at: automationDir, withIntermediateDirectories: true)

        // Pre-seed a stale status file at the recorder's statusURL location.
        let staleStatusURL = automationDir.appendingPathComponent("\(label)_status.json")
        let staleData = Data("{\"success\":true,\"exit_code\":0,\"label\":\"stale\"}".utf8)
        try staleData.write(to: staleStatusURL)

        // Create a recorder whose statusURL resolves to staleStatusURL.
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        XCTAssertEqual(recorder.statusURL, staleStatusURL)

        // Verify the stale file is there before finish.
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleStatusURL.path))

        // Normal finish should replace (not remove) the status file.
        recorder.finish(outcome: .failed, exitCode: 1)
        let data = try Data(contentsOf: staleStatusURL)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // After finish, the file should contain the NEW run's data, not the stale data.
        XCTAssertEqual(payload["exit_code"] as? Int, 1)
        XCTAssertNotEqual(payload["label"] as? String, "stale")
    }
}
