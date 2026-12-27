import XCTest
@testable import JamfReports

/// `html` and `backup` open a Run History record and post cards like `collect` and `generate`,
/// and the CLI's output seam survives a reader that went away.
final class CLIRunSignalsKindsTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "kindsprof"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cli-kinds-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile).appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func status(_ kind: CLIRunSignals.Kind) throws -> [String: Any] {
        let label = CLIRunSignals.cliLabel(
            workspace: try XCTUnwrap(WorkspaceID(profile)), kind: kind)
        let url = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("automation").appendingPathComponent("\(label)_status.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(json as? [String: Any])
    }

    // MARK: - the kinds

    func testHTMLAndBackupHaveLabelsModesAndNoAlerts() throws {
        let id = try XCTUnwrap(WorkspaceID(profile))
        for (kind, slug, mode) in [
            (CLIRunSignals.Kind.html, "cli-html", Schedule.RunMode.jamfCLIOnly),
            (.backup, "cli-backup", .backup),
        ] {
            let label = CLIRunSignals.cliLabel(workspace: id, kind: kind)
            XCTAssertEqual(label, "\(LaunchAgentWriter.labelPrefix).\(profile).\(slug)")
            XCTAssertTrue(LaunchAgentWriter.isValidLabel(label))
            XCTAssertEqual(CLIRunSignals.mode(for: kind), mode)
            XCTAssertFalse(CLIRunSignals.evaluatesAlerts(for: kind))
        }
    }

    func testABackupAnnouncesOnlyACompleteRun() {
        let complete = CollectHonestyWatcher()
        XCTAssertTrue(CLIRunSignals.announcesSuccess(for: .backup, honesty: complete))
        let short = CollectHonestyWatcher()
        short.observe("[partial] Jamf Protect part is not backed up")
        XCTAssertFalse(CLIRunSignals.announcesSuccess(for: .backup, honesty: short))
        XCTAssertTrue(CLIRunSignals.announcesSuccess(for: .html, honesty: short))
    }

    // MARK: - html

    func testHTMLWritesARecordOfItsOwnWithItsArtifact() async throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let config = try ConfigLoader.loadFromString("{}")
        let output = root.appendingPathComponent("out/report.html")

        let outcome = try await Html.write(
            config: config, dataDir: dataDir, outputURL: output, profile: profile)

        XCTAssertEqual(outcome, .ok)
        let json = try status(.html)
        XCTAssertEqual(json["outcome"] as? String, "ok")
        XCTAssertEqual(json["exit_code"] as? Int, 0)
        XCTAssertEqual(json["html_report_path"] as? String, output.path)
    }

    // MARK: - backup

    private func finishedBackup(
        code: Int32, keptNothing: Bool, partialLine: String? = nil
    ) async throws -> (RunOutcome, [String: Any]) {
        let signals = CLIRunSignals.begin(profile: profile, kind: .backup)
        if let partialLine { signals.honesty.observe(partialLine) }
        let outcome = await signals.finishBackup(
            code: code, keptNothing: keptNothing, failureDetail: code == 0 ? nil : "failed",
            missing: nil)
        return (outcome, try status(.backup))
    }

    func testABackupsCauseIsInItsRunRecord() async throws {
        let signals = CLIRunSignals.begin(profile: profile, kind: .backup)

        _ = await signals.finishBackup(
            code: 1, keptNothing: true, failureDetail: "failed", missing: nil,
            failureCause: .serverUnreachable)

        XCTAssertEqual(try status(.backup)["failure_cause"] as? String, "serverUnreachable")
    }

    func testABackupThatStoodIsOK() async throws {
        let (outcome, json) = try await finishedBackup(code: 0, keptNothing: false)
        XCTAssertEqual(outcome, .ok)
        XCTAssertEqual(json["outcome"] as? String, "ok")
    }

    func testABackupThatKeptNothingIsSkipped() async throws {
        let (outcome, json) = try await finishedBackup(code: 0, keptNothing: true)
        XCTAssertEqual(outcome, .skipped)
        XCTAssertEqual(json["outcome"] as? String, "skipped")
        XCTAssertEqual(outcome.exitCode(passthrough: 0), 0)
    }

    func testProtectShortBesideAJamfProBackupIsPartialAndExits7() async throws {
        let (outcome, json) = try await finishedBackup(
            code: 0, keptNothing: false, partialLine: "[partial] Jamf Protect was not backed up")
        XCTAssertEqual(outcome, .partial)
        XCTAssertEqual(json["outcome"] as? String, "partial")
        XCTAssertEqual(outcome.exitCode(passthrough: 0), 7)
    }

    /// The `backup` command's closing path for a Jamf Pro part held back because config.yaml
    /// could not be read: the line the bridge writes makes the run Partial, exit 7 and a
    /// `partial` record, though nothing was kept.
    func testAHeldBackJamfProPartIsPartialAndExits7() async throws {
        let (outcome, json) = try await finishedBackup(
            code: 0, keptNothing: true, partialLine: ProBackup.partialLine(for: .unreadable))
        XCTAssertEqual(outcome, .partial)
        XCTAssertEqual(json["outcome"] as? String, "partial")
        XCTAssertEqual(outcome.exitCode(passthrough: 0), 7)
    }

    func testJamfCLIsOwnSevenIsRecordedFailedAndAPassesThrough() async throws {
        let (outcome, json) = try await finishedBackup(code: 7, keptNothing: false)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(json["exit_code"] as? Int, 7)
        XCTAssertEqual(json["success"] as? Bool, false)
    }

    func testATimedOutBackupIsRecordedAsExit1() async throws {
        let (outcome, json) = try await finishedBackup(code: -2, keptNothing: true)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(json["exit_code"] as? Int, 1)
    }

    /// A config.yaml the full decode rejects still lets the failure card find its webhook.
    func testAnUndecodableConfigKeepsTheNotifyBlockForTheFailureCard() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try """
        thresholds: not-a-mapping
        notify:
          enabled: true
          provider: teams
          url: https://hooks.example.test/abc
        """.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)

        let signals = CLIRunSignals.begin(profile: profile, kind: .html)

        XCTAssertNil(signals.config)
        XCTAssertEqual(signals.fallbackNotify?.url, "https://hooks.example.test/abc")
    }

    /// `generate` with failed sheets: partial, which `CLIRun.finish` exits 7 for.
    func testAGenerateWithFailedSheetsIsPartial() async throws {
        let signals = CLIRunSignals.begin(profile: profile, kind: .generate)
        let artifact = root.appendingPathComponent("report.xlsx")
        let outcome = await signals.finishSuccess(artifact: artifact, sheetFailures: 1)
        XCTAssertEqual(outcome, .partial)
        XCTAssertEqual(outcome.exitCode(passthrough: 0), 7)
        let json = try status(.generate)
        XCTAssertEqual(json["outcome"] as? String, "partial")
        XCTAssertEqual(json["sheet_failures"] as? Int, 1)
    }

    /// A stand-down is skipped on purpose, not a product refusal: no `refusedLine`, no `refused`.
    func testAStandDownIsSkippedWithNoRefusedLine() async throws {
        let signals = CLIRunSignals.begin(profile: profile, kind: .collect)
        signals.teeing { _ in }(.init(
            timestamp: Date(), level: .info,
            text: ReportEngine.standDownLine(reason: "a peer collected recently")))
        let outcome = await signals.finishSuccess()
        XCTAssertEqual(outcome, .skipped)
        let json = try status(.collect)
        XCTAssertEqual(json["outcome"] as? String, "skipped")
        XCTAssertNil(json["refused"])
        let log = try String(
            contentsOf: try XCTUnwrap(signals.recorder?.logURL), encoding: .utf8)
        XCTAssertFalse(log.contains(ScheduledRunRecorder.refusedLine), log)
    }

    /// The reader goes away mid-run (`| head`): the run still finishes its record and gives the
    /// lock back, instead of dying with 141 holding it.
    func testAClosedStdoutMidRunFinishesTheRecordAndReleasesTheLock() async throws {
        signal(SIGPIPE, SIG_IGN)
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        close(fds[0])
        defer { close(fds[1]) }
        let writeEnd = fds[1]
        let lock = TickLock(url: root.appendingPathComponent(".tick.lock"))
        let profile = self.profile
        let outcome = try await CLIRun.exclusively(profile: profile, lock: lock) {
            let signals = CLIRunSignals.begin(profile: profile, kind: .collect)
            let onLine = signals.teeing {
                CLIRun.write(CLIRun.renderedLogLine($0), to: FileHandle(
                    fileDescriptor: writeEnd, closeOnDealloc: false))
            }
            for _ in 0..<64 {
                onLine(.init(
                    timestamp: Date(), level: .info, text: String(repeating: "x", count: 4096)))
            }
            return await signals.finishSuccess()
        }
        XCTAssertEqual(outcome, .ok)
        XCTAssertEqual(try status(.collect)["outcome"] as? String, "ok")
        guard case .acquired(let hold) = lock.claim() else {
            return XCTFail("the lock was not given back")
        }
        hold.release()
    }

    // MARK: - the output seam

    func testWriteAllToAClosedReaderReturnsInsteadOfRaising() throws {
        signal(SIGPIPE, SIG_IGN)
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        close(fds[0])
        defer { close(fds[1]) }
        CLIRun.write("line\n", to: FileHandle(fileDescriptor: fds[1], closeOnDealloc: false))
        CLIRun.writeAll(Array(repeating: 0x41, count: 200_000), to: fds[1])
    }

    func testWriteAllDeliversEveryByteToALiveReader() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let writer = FileHandle(fileDescriptor: fds[1], closeOnDealloc: false)
        CLIRun.write("alpha\u{1B}[2J\n", to: writer)
        close(fds[1])
        // A pipe is not a terminal, so the bytes arrive unchanged.
        XCTAssertEqual(String(decoding: reader.readDataToEndOfFile(), as: UTF8.self),
                       "alpha\u{1B}[2J\n")
    }

    /// A non-blocking stdout that fills (EAGAIN) waits for room instead of dropping the rest.
    func testWriteAllWaitsOutANonBlockingDescriptor() async throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        _ = fcntl(fds[1], F_SETFL, fcntl(fds[1], F_GETFL) | O_NONBLOCK)
        let readEnd = fds[0]
        let count = 300_000
        let read = Task.detached {
            FileHandle(fileDescriptor: readEnd, closeOnDealloc: true).readDataToEndOfFile().count
        }
        CLIRun.writeAll(Array(repeating: 0x41, count: count), to: fds[1])
        close(fds[1])
        let received = await read.value
        XCTAssertEqual(received, count)
    }
}
