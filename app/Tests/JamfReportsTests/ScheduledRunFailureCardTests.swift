import XCTest
@testable import JamfReports

/// Failures a scheduled run ends with before any collect still page the notify webhook.
final class ScheduledRunFailureCardTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var savedProbe: (@Sendable () -> String?)!
    private let profile = "card"
    nonisolated(unsafe) private var xdgBefore: String?

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sched-card-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        // Redaction seeds from the jamf-cli config: none here, never this Mac's.
        xdgBefore = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        setenv("XDG_CONFIG_HOME", root.path, 1)
        savedProbe = JamfCLIInstaller.installedVersionProbe
        WebhookCapture.start()
        try writeConfig(
            "notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n")
    }

    override func tearDownWithError() throws {
        JamfCLIInstaller.installedVersionProbe = savedProbe
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let xdgBefore { setenv("XDG_CONFIG_HOME", xdgBefore, 1) } else {
            unsetenv("XDG_CONFIG_HOME")
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func writeConfig(_ yaml: String) throws {
        let url = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("config.yaml")
        try yaml.write(to: url, atomically: true, encoding: .utf8)
    }

    private func schedule(_ mode: Schedule.RunMode) -> Schedule {
        Schedule(
            name: "card", profile: profile, schedule: "manual", cadence: "custom", mode: mode,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.card.\(mode.rawValue)")
    }

    func testAJamfCLIBelowTheFloorPostsAFailureCard() async {
        JamfCLIInstaller.installedVersionProbe = { "1.28.0" }
        let outcome = await runSchedule(schedule(.snapshotOnly), verbose: false)
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertEqual(outcome.outcome, .failed, "progress.outcome reaches the carrier")
        XCTAssertEqual(outcome.processExitCode, 1)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(WebhookCapture.posted.first?.contains("Failed") == true)
    }

    /// A CLI collect where no source landed is failed: record 1/false and one failure card.
    func testACLICollectWhereNothingLandedPostsTheFailureCard() async throws {
        let config = try XCTUnwrap(try routingConfig(profile: profile))
        let outcome = try await Collect.perform(
            profile: profile, tiers: [.refresh], force: true, config: config,
            proCollect: { _, _, _, _, _, _, onLine in
                onLine(.init(
                    timestamp: Date(), level: .fail,
                    text: "\(ReportEngine.summaryNotWrittenMarker) "
                        + ReportEngine.noSourceLandedReason))
                return .collected
            })
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(outcome.exitCode(passthrough: 0), 1)
        let label = CLIRunSignals.cliLabel(
            workspace: try XCTUnwrap(WorkspaceID(profile)), kind: .collect)
        let status = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("automation/\(label)_status.json")
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any])
        XCTAssertEqual(json["exit_code"] as? Int, 1)
        XCTAssertEqual(json["success"] as? Bool, false)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(WebhookCapture.posted.first?.contains("Failed") == true)
    }

    // MARK: - Refused runs

    private func refusedSchedule() -> Schedule {
        Schedule(
            name: "refused", profile: profile, schedule: "manual", cadence: "custom",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: true,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.r\(UUID().uuidString.prefix(8))")
    }

    func testARefusedRunPostsOneCardADayAndLeavesOnlyARefusedRecord() async throws {
        try ProductGuardSeed.seed(profile: profile, product: "protect", in: root)
        let schedule = refusedSchedule()
        for _ in 0..<3 {
            let outcome = await runSchedule(schedule, verbose: false)
            XCTAssertEqual(outcome.exitCode, 0)
            XCTAssertTrue(outcome.endsRetries)
        }
        XCTAssertEqual(WebhookCapture.posted.count, 1, "once a day, not once a wake")
        XCTAssertTrue(WebhookCapture.posted.first?.contains("Failed") == true)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        // The workspace has a config.yaml, so each refused run leaves a Run History record
        // marked refused; nothing else is written (no collect state, no `.fail` file).
        let automation = workspace.appendingPathComponent("automation")
        let statuses = try FileManager.default.contentsOfDirectory(atPath: automation.path)
            .filter { $0.hasSuffix("_status.json") }
        XCTAssertEqual(statuses.count, 1)
        let status = try Data(
            contentsOf: automation.appendingPathComponent(try XCTUnwrap(statuses.first)))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: status) as? [String: Any])
        XCTAssertEqual(payload["refused"] as? Bool, true)
        let logs = try FileManager.default.contentsOfDirectory(
            atPath: automation.appendingPathComponent("logs").path)
        // Three runs inside one second share a log name, so count the record, not the runs.
        XCTAssertFalse(logs.isEmpty, "a refused run leaves a Run History log")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: workspace.appendingPathComponent("jamf-cli-data").path), "nothing collected")
    }

    // MARK: - One card a day per failure

    private func loadConfig() throws -> ReportConfig {
        try ConfigLoader.load(from: try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("config.yaml"))
    }

    private func post(
        _ key: String, _ reason: String, state: URL, at day: Date, config: ReportConfig
    ) async {
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: config, profile: profile, mode: .snapshotOnly, errorDescription: reason,
            recorder: nil, scheduleKey: key, stateRoot: state, now: day)
    }

    func testTheSameFailurePostsOnceADayPerScheduleAndAgainTheNextDay() async throws {
        let config = try loadConfig()
        let state = root.appendingPathComponent("card-state")
        let today = Date.testNoon
        let tomorrow = today.addingTimeInterval(86_400)
        for (key, day) in [("a", today), ("a", today), ("b", today), ("a", tomorrow)] {
            await post(key, "refused", state: state, at: day, config: config)
        }
        XCTAssertEqual(WebhookCapture.posted.count, 3)
    }

    func testADifferentFailureTheSameDayPostsAndOnlyNumbersDoNotCount() async throws {
        let config = try loadConfig()
        let state = root.appendingPathComponent("card-state")
        let now = Date.testNoon
        await post("a", "collect timed out after 60 s", state: state, at: now, config: config)
        await post("a", "collect timed out after 61 s", state: state, at: now, config: config)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        await post("a", "authentication rejected", state: state, at: now, config: config)
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    /// A card held back for names that could not be hidden says so in the run log, and does not
    /// stop the card that can carry the error later the same day.
    func testAHeldBackCardIsSaidAndDoesNotCountAsTheErrorsCard() async throws {
        try XCTSkipIf(getuid() == 0, "root lists any folder")
        let config = try loadConfig()
        let state = root.appendingPathComponent("card-state")
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(
            workspace: try XCTUnwrap(ProfileService.workspaceURL(for: profile)),
            label: "com.github.tonyyo11.jamf-reports-community.card.snapshot-only"))
        let now = Date.testNoon
        func post(_ key: String = "a") async {
            await ScheduledRunSignals.notifyScheduledRunFailure(
                config: config, profile: profile, mode: .snapshotOnly,
                errorDescription: "the reason", recorder: recorder, scheduleKey: key,
                stateRoot: state, now: now)
        }
        // Without a record of what this Mac accepted the card is the short one (the test below).
        let shown = try XCTUnwrap(SharedConfigPin.previewTreatAsShared(profile: profile))
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown)
        // Searchable and not listable: the workspace's files open, its neighbours' names do not.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o300], ofItemAtPath: workspaces.path)
        await post()
        await post()
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: workspaces.path)
        await post()
        // The gap comes back the same day: the whole card has gone, so nothing is held.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o300], ofItemAtPath: workspaces.path)
        await post()
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: workspaces.path)
        XCTAssertEqual(WebhookCapture.posted.count, 2, "one held card, then the whole one")
        XCTAssertTrue(WebhookCapture.posted.first?.contains("Not sent") == true)
        XCTAssertTrue(WebhookCapture.posted.last?.contains("the reason") == true)

        // The whole card first: a gap later the same day holds nothing back to send.
        await post("b")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o300], ofItemAtPath: workspaces.path)
        await post("b")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: workspaces.path)
        XCTAssertEqual(WebhookCapture.posted.count, 3, "the whole card only")
        recorder.finish(outcome: .failed, exitCode: 1)

        let text = try String(contentsOf: recorder.logURL, encoding: .utf8)
        let said = "[warn] failure card for '\(profile)' sent without the error text"
        XCTAssertEqual(text.components(separatedBy: said).count - 1, 1, text)
    }

    /// With no record and a folder that cannot be listed, the app cannot tell whether the webhook
    /// is a teammate's change. A failure is told all the same, in the short card, which is that
    /// failure's one card of the day.
    func testAFailureIsToldInTheShortCardWhileTheFolderCannotBeListed() async throws {
        try XCTSkipIf(getuid() == 0, "root lists any folder")
        let config = try loadConfig()
        let state = root.appendingPathComponent("card-state")
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let reason = "jamf.example.com gave no answer for MAC-0042"
        for (count, folder) in [workspaces, workspaces.appendingPathComponent(profile)].enumerated() {
            chmod(folder.path, 0o300)
            await post("\(count)", reason, state: state, at: .testNoon, config: config)
            chmod(folder.path, 0o700)
            XCTAssertEqual(WebhookCapture.posted.count, count + 1, folder.lastPathComponent)
            await post("\(count)", reason, state: state, at: .testNoon, config: config)
            XCTAssertEqual(WebhookCapture.posted.count, count + 1, "one card a day")
        }
        for card in WebhookCapture.posted {
            XCTAssertTrue(card.contains("Failed") && card.contains(profile), card)
            for detail in ["example.com", "MAC-0042", "no answer", "Error"] {
                XCTAssertFalse(card.contains(detail), "\(detail): \(card)")
            }
        }
    }

    private func missing(
        _ reason: String, kept: Bool = true, standing: Bool = true
    ) -> CLIBridge.MissingPart {
        .init(reason: reason, keptFolder: kept, isStanding: standing)
    }

    /// A `backup` command whose backup stands without one product's part says so in its last
    /// line and in one card that does not call the run failed, and announces no success.
    func testABackupWithoutAPartSendsOneCard() async throws {
        for _ in 0..<2 {
            let signals = CLIRunSignals.begin(profile: profile, kind: .backup)
            let outcome = await signals.finishBackup(
                code: 0, keptNothing: false, failureDetail: nil,
                missing: missing("the backup is missing a part. Jamf Protect: not confirmed"))
            XCTAssertEqual(outcome, .ok, "the exit code stays as it was")
        }
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        for text in ["Backup is missing a part", "Part missing", "Jamf Protect: not confirmed"] {
            XCTAssertTrue(card.contains(text), "\(text): \(card)")
        }
        XCTAssertFalse(card.localizedCaseInsensitiveContains("failed"), card)
        let ends = "[ok] backup complete for \(profile), without Jamf Protect"
        let logs = try runLogs()
        XCTAssertTrue(logs.contains(ends), logs)
    }

    /// A part held back by a setting is told once for the workspace, whichever schedule or command
    /// meets it, and again when the reason changes or after a backup that had it.
    func testAStandingReasonIsToldOnceUntilItChangesOrComesBack() async throws {
        let config = try loadConfig()
        let state = root.appendingPathComponent("card-state")
        func backup(_ part: CLIBridge.MissingPart?, day: Double, key: String = "a") async -> Int {
            await ScheduledRunSignals.notifyMissingPart(
                part, config: config, profile: profile, fallbackNotify: nil, scheduleKey: key,
                stateRoot: state, now: Date.testNoon.addingTimeInterval(day * 86_400))
            return WebhookCapture.posted.count
        }
        let storage = missing("storage"), confirm = missing("not confirmed")
        let failed = missing("its backup failed", standing: false)
        for (step, expected) in [
            (await backup(storage, day: 0), 1), (await backup(storage, day: 1), 1),
            (await backup(storage, day: 1, key: "b"), 1), (await backup(confirm, day: 2), 2),
            (await backup(confirm, day: 3), 2), (await backup(nil, day: 4), 2),
            (await backup(confirm, day: 5), 3),
            // A failure is told each day, and ends the standing reason.
            (await backup(failed, day: 6), 4), (await backup(failed, day: 6), 4),
            (await backup(failed, day: 7), 5), (await backup(confirm, day: 8), 6),
        ] {
            XCTAssertEqual(step, expected)
        }
    }

    /// A failed run sends one card, so that card names the part the backup lacks besides, on the
    /// day the run began; and a failed run that had the part ends the standing reason.
    func testAFailedBackupsCardNamesThePartAndEndsAStandingReason() async throws {
        let now = Date()
        let part = missing("the backup is missing a part. Jamf Protect: not confirmed")
        func backup(
            code: Int32, _ part: CLIBridge.MissingPart?, daysAgo: Double = 0
        ) async -> Int {
            var signals = CLIRunSignals.begin(profile: profile, kind: .backup)
            signals.startedAt = now.addingTimeInterval(-daysAgo * 86_400)
            _ = await signals.finishBackup(
                code: code, keptNothing: false, failureDetail: code == 0 ? nil : "it failed.",
                missing: part)
            return WebhookCapture.posted.count
        }
        let first = await backup(code: 0, part)
        XCTAssertEqual(first, 1)
        let failed = await backup(code: 7, part)
        XCTAssertEqual(failed, 2)
        XCTAssertEqual(
            WebhookCapture.posted.last?.contains(
                "it failed. The backup is missing a part. Jamf Protect: not confirmed"), true)
        let still = await backup(code: 0, part)
        XCTAssertEqual(still, 2, "still held back, and told already")
        let had = await backup(code: 7, nil)
        XCTAssertEqual(had, 3)
        let back = await backup(code: 0, part)
        XCTAssertEqual(back, 4, "held back again")
        let dayBefore = await backup(code: 7, nil, daysAgo: 1)
        XCTAssertEqual(dayBefore, 5, "a card for the day the run began, not the day it ended")
        // The same for a part that failed beside a backup that did not.
        let short = missing("its backup failed", standing: false)
        let today = await backup(code: 0, short)
        XCTAssertEqual(today, 6)
        let before = await backup(code: 0, short, daysAgo: 1)
        XCTAssertEqual(before, 7)
    }

    /// The short card is not the one that gives the reason: that one follows once it may be sent.
    func testTheFullCardFollowsAShortOne() async throws {
        let state = root.appendingPathComponent("card-state")
        for (detail, count) in [("minimal", 1), ("minimal", 1), ("full", 2), ("full", 2)] {
            try writeConfig(
                "notify:\n  enabled: true\n  provider: teams\n  detail: \(detail)\n"
                    + "  url: \"\(WebhookCapture.webhookURL)\"\n")
            await ScheduledRunSignals.notifyMissingPart(
                missing("not confirmed"), config: try loadConfig(), profile: profile,
                fallbackNotify: nil, scheduleKey: "a", stateRoot: state)
            XCTAssertEqual(WebhookCapture.posted.count, count, detail)
        }
        XCTAssertEqual(WebhookCapture.posted.last?.contains("not confirmed"), true)
    }

    /// The short card says which kind of card it is, and nothing of the reason.
    func testTheShortCardSaysAPartIsMissing() async throws {
        try writeConfig(
            "notify:\n  enabled: true\n  provider: teams\n  detail: minimal\n"
                + "  url: \"\(WebhookCapture.webhookURL)\"\n")
        await ScheduledRunSignals.notifyMissingPart(
            missing("not confirmed"), config: try loadConfig(), profile: profile,
            fallbackNotify: nil, scheduleKey: "a",
            stateRoot: root.appendingPathComponent("card-state"))
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("Part missing"), card)
        XCTAssertFalse(card.contains("not confirmed"), card)
    }

    /// A backup that kept nothing for want of an answer is told by a command as by a schedule.
    func testACommandsBackupThatKeptNothingSendsACard() async throws {
        let signals = CLIRunSignals.begin(profile: profile, kind: .backup)
        _ = await signals.finishBackup(
            code: 0, keptNothing: true, failureDetail: nil,
            missing: missing(
                "the backup kept nothing. Jamf Pro: needs a choice", kept: false, standing: false))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(WebhookCapture.posted.first?.contains("kept nothing") == true)
    }

    /// The text of this workspace's run logs, all of them.
    private func runLogs() throws -> String {
        let folder = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("automation/logs")
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
    }

    /// A webhook this Mac has not confirmed gets no card, and the log of the run that failed says
    /// so: a scheduled run and a command alike.
    func testAFailedRunSaysThatNoCardIsSent() async throws {
        let shown = try XCTUnwrap(SharedConfigPin.previewTreatAsShared(profile: profile))
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown)
        JamfCLIInstaller.installedVersionProbe = { "1.28.0" }
        let said = "[warn] no card about this is sent for '\(profile)'"
        _ = await runSchedule(schedule(.snapshotOnly), verbose: false)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertFalse(try runLogs().contains(said), "it was sent")

        try writeConfig("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)/other\"\n")
        _ = await runSchedule(schedule(.snapshotOnly), verbose: false)
        XCTAssertEqual(try runLogs().components(separatedBy: said).count - 1, 1)
        let config = try loadConfig()
        _ = try await Collect.perform(
            profile: profile, tiers: [.refresh], force: true, config: config,
            proCollect: { _, _, _, _, _, _, onLine in
                onLine(.init(
                    timestamp: Date(), level: .fail,
                    text: "\(ReportEngine.summaryNotWrittenMarker) "
                        + ReportEngine.noSourceLandedReason))
                return .collected
            })
        XCTAssertEqual(try runLogs().components(separatedBy: said).count - 1, 2)
        _ = await CLIRunSignals.begin(profile: profile, kind: .backup).finishBackup(
            code: 0, keptNothing: false, failureDetail: nil, missing: missing("not confirmed"))
        XCTAssertEqual(try runLogs().components(separatedBy: said).count - 1, 3)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "nothing more was sent")
    }

    /// So does the log of a scheduled run that is refused before it starts.
    func testARefusedRunSaysThatNoCardIsSent() async throws {
        let shown = try XCTUnwrap(SharedConfigPin.previewTreatAsShared(profile: profile))
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown)
        try writeConfig("profiles:\n  protect: \(profile)\nnotify:\n  enabled: true\n"
            + "  provider: teams\n  url: \"\(WebhookCapture.webhookURL)/other\"\n")
        let outcome = await runSchedule(schedule(.snapshotOnly), verbose: false)
        XCTAssertEqual(outcome.outcome, .skipped)
        let said = "[warn] no card about this is sent for '\(profile)'"
        let logs = try runLogs()
        XCTAssertEqual(logs.components(separatedBy: said).count - 1, 1, logs)
        XCTAssertTrue(logs.contains("[skip] scheduled"), logs)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    func testAFailedSendStampsNothingSoTheNextPassRetries() async throws {
        try writeConfig("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"https://127.0.0.1:1/hook\"\n")
        let broken = try loadConfig()
        try writeConfig("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n")
        let working = try loadConfig()
        let state = root.appendingPathComponent("card-state")
        let now = Date.testNoon
        await post("a", "refused", state: state, at: now, config: broken)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
        await post("a", "refused", state: state, at: now, config: working)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// A webhook that answers non-2xx names the status in the run record, not just "failed".
    func testARejectedSendNamesTheStatusInTheRunRecord() async throws {
        WebhookCapture.respond(with: 503)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let recorder = try XCTUnwrap(ScheduledRunRecorder(
            workspace: workspace,
            label: "com.github.tonyyo11.jamf-reports-community.card.snapshot-only"))
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: try loadConfig(), profile: profile, mode: .snapshotOnly,
            errorDescription: "refused", recorder: recorder, scheduleKey: "a",
            stateRoot: root.appendingPathComponent("card-state"))
        recorder.finish(outcome: .failed, exitCode: 1)
        let text = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertTrue(text.contains("failure webhook notification failed for '\(profile)': HTTP 503"),
                      text)
        XCTAssertFalse(text.contains(WebhookCapture.captureHost), "the URL is never written")
    }
}
