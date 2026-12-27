import Foundation
import XCTest
@testable import JamfReports

/// Metric alerts judge the newest summary against the run's start day. A collect that crosses
/// midnight dates its summary by its start, so the alerts must take the start too, or the
/// summary reads as "not today" and the card is skipped.
final class MetricAlertRunDayTests: XCTestCase {
    private let profile = "alertday"
    /// A valid LaunchAgent label, which the run recorder requires.
    private static let labelPrefix = "com.github.tonyyo11.jamf-reports-community.alertday"
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var workspace: URL!
    nonisolated(unsafe) private var config: ReportConfig!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alert-day-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile).appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let configURL = workspace.appendingPathComponent("config.yaml")
        try ("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
            + "alerts:\n  enabled: true\n  rules:\n"
            + "    - {metric: \"total_devices\", when: \"above\", threshold: 0}\n")
            .write(to: configURL, atomically: true, encoding: .utf8)
        config = try ConfigLoader.load(from: configURL)
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        let startDay = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        try #"{"date":"\#(startDay)","totalDevices":5,"source":"jamf-cli"}"#.write(
            to: summaries.appendingPathComponent("summary_\(startDay).json"),
            atomically: true, encoding: .utf8)
        WebhookCapture.start()
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private var afterMidnight: Date {
        Calendar.current.date(byAdding: .hour, value: 13, to: .testNoon) ?? .testNoon
    }

    func testTheRunStartDaysSummaryIsAlertedOnAfterTheClockCrossesMidnight() async {
        // The summary is dated the start day; only the run's start says so.
        await ScheduledRunSignals.notifyMetricAlerts(
            config: config, profile: profile, workspace: workspace, recorder: nil,
            now: .testNoon)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// A webhook this Mac has not confirmed gets no alert, and the run's log says so; the rule
    /// is not spent, so it alerts once the webhook is confirmed.
    func testAHeldWebhookIsSaidInTheRunsLog() async throws {
        let shown = try XCTUnwrap(SharedConfigPin.previewTreatAsShared(profile: profile))
        try SharedConfigPin.treatAsShared(profile: profile, shown: shown)
        let url = workspace.appendingPathComponent("config.yaml")
        try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\"\nalerts", with: "/other\"\nalerts")
            .write(to: url, atomically: true, encoding: .utf8)
        let changed = try ConfigLoader.load(from: url)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(
            workspace: workspace, label: "\(Self.labelPrefix).snapshot-only"))
        await ScheduledRunSignals.notifyMetricAlerts(
            config: changed, profile: profile, workspace: workspace, recorder: recorder,
            now: .testNoon)
        recorder.finish(outcome: .ok, exitCode: 0)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
        let log = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertTrue(
            log.contains("[warn] no card about a metric alert is sent for '\(profile)'"), log)

        try SharedConfigPin.confirm(profile: profile, keys: [.notifyURL])
        await ScheduledRunSignals.notifyMetricAlerts(
            config: changed, profile: profile, workspace: workspace, recorder: nil,
            now: .testNoon)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    func testTheNextDaysClockSkipsThatSummary() async {
        await ScheduledRunSignals.notifyMetricAlerts(
            config: config, profile: profile, workspace: workspace, recorder: nil,
            now: afterMidnight)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// A day that kept its earlier Security Score, because a later run could not measure a
    /// factor, sends no card and spends nothing, and a run that measures the score still alerts.
    func testAKeptSecurityScoreSendsNoCardAndSpendsNoRule() async throws {
        let configURL = workspace.appendingPathComponent("config.yaml")
        try ("""
            notify:
              enabled: true
              provider: teams
              url: "\(WebhookCapture.webhookURL)"
            alerts:
              enabled: true
              rules:
                - {metric: "security_score", when: "below", threshold: 100}
            security_policy:
              score_factors:
                - {factor: filevault, weight: 15}
                - {factor: secure_boot, weight: 5}

            """).write(to: configURL, atomically: true, encoding: .utf8)
        let scored = try ConfigLoader.load(from: configURL)
        let data = root.appendingPathComponent("data", isDirectory: true)
        func save(_ kind: String, _ text: String) throws {
            let folder = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(
                to: folder.appendingPathComponent("\(kind)_20261220T080000.json"),
                atomically: true, encoding: .utf8)
        }
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        let today = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: .testNoon)).json")
        try FileManager.default.removeItem(at: today)
        let engine = ReportEngine(config: scored, dataDir: data)
        func collect(_ live: Set<String>?) {
            BoundedFile.resetSizeRefusals()
            XCTAssertEqual(engine.emitSummaryJSON(
                summariesDir: summaries, liveKinds: live, day: .testNoon), .wrote)
        }
        func alert() async {
            await ScheduledRunSignals.notifyMetricAlerts(
                config: scored, profile: profile, workspace: workspace, recorder: nil,
                now: .testNoon)
        }
        try save("security", #"[{"section":"summary","data":"#
            + #"{"total_devices":3,"filevault_encrypted":3}}]"#)
        let computers = #"[{"id":"1","security":{"secureBootLevel":"MEDIUM_SECURITY"}}]"#
        try save("computers", computers)
        collect(nil)

        try save("computers", #"[{"id":"1","security":{"secureBoot"#)
        collect(["security"])
        let kept = try SummaryJSONParser.decode(Data(contentsOf: today))
        XCTAssertNotNil(kept.securityScore, "set up: the day kept it")
        await alert()
        XCTAssertTrue(WebhookCapture.posted.isEmpty, "\(WebhookCapture.posted)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AutomationStateFile.url(
            named: ".metric-alerts-ledger.json", in: workspace).path), "nothing spent")
        XCTAssertEqual(ScheduledRunSignals.waitingRuleLines(
            rules: scored.alerts?.resolvedRules ?? [], current: kept).count, 1)

        try save("computers", computers)
        collect(["computers"])
        await alert()
        XCTAssertEqual(WebhookCapture.posted.count, 1, "the measured score still alerts")
    }

    /// A summary dated after the run day (a clock set wrong on the machine that wrote it, a file
    /// put there) is a day that has not happened. It is neither today's figures nor a reason to
    /// skip them: the alert reads the day dated today.
    /// Plants a summary dated the day after the run's start and returns its date.
    @discardableResult
    private func plantTomorrowsSummary() throws -> String {
        let tomorrow = SummaryJSONParser.dateFormatter.string(
            from: Calendar.current.date(byAdding: .day, value: 1, to: .testNoon) ?? .testNoon)
        try #"{"date":"\#(tomorrow)","totalDevices":9,"source":"jamf-cli"}"#.write(
            to: WorkspacePaths.summariesDir(for: profile)
                .appendingPathComponent("summary_\(tomorrow).json"),
            atomically: true, encoding: .utf8)
        return tomorrow
    }

    /// The run log is where a left-out day is found, from the digest's path as well as the
    /// alerts': each names itself, and the digest's line does not depend on alerts being on.
    func testTheRunLogNamesALaterDayFromTheDigestAndFromTheAlerts() async throws {
        let tomorrow = try plantTomorrowsSummary()
        func log(
            _ label: String, _ run: (ScheduledRunRecorder) async -> Void
        ) async throws -> String {
            let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
            await run(recorder)
            recorder.finish(outcome: .ok)
            return try String(contentsOf: recorder.logURL, encoding: .utf8)
        }
        let digest = try await log("\(Self.labelPrefix).digest") {
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: .jamfCLIFull, artifact: nil,
                partial: false, recorder: $0, now: .testNoon)
        }
        XCTAssertTrue(digest.contains("dated \(tomorrow)"), digest)
        XCTAssertTrue(digest.contains("the success digest leaves it out"), digest)
        XCTAssertFalse(digest.contains("alert evaluation"), digest)
        let alerts = try await log("\(Self.labelPrefix).alerts") {
            await ScheduledRunSignals.notifyMetricAlerts(
                config: config, profile: profile, workspace: workspace, recorder: $0,
                now: .testNoon)
        }
        XCTAssertTrue(alerts.contains("alert evaluation leaves it out"), alerts)
    }

    /// A day dated past the 26 h limit never reaches the readers' list, so it is named from the
    /// reader that dropped it: the digest and the alerts each say so, and the alerts say so when
    /// that day was the only one in the folder.
    func testTheRunLogNamesADayDatedPastTheLimitEvenWhenItIsTheOnlyDay() async throws {
        let far = SummaryJSONParser.dateFormatter.string(
            from: Calendar.current.date(byAdding: .day, value: 3, to: .testNoon) ?? .testNoon)
        try #"{"date":"\#(far)","totalDevices":9,"source":"jamf-cli"}"#.write(
            to: WorkspacePaths.summariesDir(for: profile)
                .appendingPathComponent("summary_\(far).json"),
            atomically: true, encoding: .utf8)
        func log(
            _ label: String, _ run: (ScheduledRunRecorder) async -> Void
        ) async throws -> String {
            let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
            await run(recorder)
            recorder.finish(outcome: .ok)
            return try String(contentsOf: recorder.logURL, encoding: .utf8)
        }
        let digest = try await log("\(Self.labelPrefix).farDigest") {
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: .jamfCLIFull, artifact: nil,
                partial: false, recorder: $0, now: .testNoon)
        }
        XCTAssertTrue(digest.contains("dated \(far)"), digest)
        let startDay = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        try FileManager.default.removeItem(
            at: WorkspacePaths.summariesDir(for: profile)
                .appendingPathComponent("summary_\(startDay).json"))
        let alerts = try await log("\(Self.labelPrefix).farAlerts") {
            await ScheduledRunSignals.notifyMetricAlerts(
                config: config, profile: profile, workspace: workspace, recorder: $0,
                now: .testNoon)
        }
        XCTAssertTrue(alerts.contains("dated \(far)"), alerts)
        XCTAssertTrue(alerts.contains("alert evaluation leaves it out"), alerts)
    }

    /// Run History names a rule that waits on a share the day kept, once per metric however many
    /// rules judge it, and names none once a run has measured the share.
    func testTheRunLogNamesAWaitingRuleOncePerMetric() async throws {
        let configURL = workspace.appendingPathComponent("config.yaml")
        try ("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
            + "alerts:\n  enabled: true\n  rules:\n"
            + "    - {metric: \"protect_matched_pct\", when: \"below\", threshold: 50}\n"
            + "    - {metric: \"protect_matched_pct\", when: \"below\", threshold: 80}\n")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let rules = try ConfigLoader.load(from: configURL)
        let startDay = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        func log(carried: Bool, label: String) async throws -> String {
            let summary = #"{"date":"\#(startDay)","totalDevices":5,"source":"jamf-cli","#
                + #""protectMatched":{"met":1,"of":2}"#
                + (carried ? #","matchesCarried":{"protect":true}}"# : "}")
            try summary.write(
                to: WorkspacePaths.summariesDir(for: profile)
                    .appendingPathComponent("summary_\(startDay).json"),
                atomically: true, encoding: .utf8)
            let recorder = try XCTUnwrap(ScheduledRunRecorder(
                workspace: workspace, label: "\(Self.labelPrefix).\(label)"))
            await ScheduledRunSignals.notifyMetricAlerts(
                config: rules, profile: profile, workspace: workspace, recorder: recorder,
                now: .testNoon)
            recorder.finish(outcome: .ok)
            return try String(contentsOf: recorder.logURL, encoding: .utf8)
        }
        let kept = try await log(carried: true, label: "waiting")
        XCTAssertEqual(
            kept.components(separatedBy: "alert rule for protect_matched_pct is waiting").count - 1,
            1, kept)
        let measured = try await log(carried: false, label: "measured")
        XCTAssertFalse(measured.contains("is waiting"), measured)
    }

    /// A rule the run drops is named in the run log with the check it failed.
    func testTheRunLogNamesTheCheckADroppedRuleFailed() async throws {
        let configURL = workspace.appendingPathComponent("config.yaml")
        try ("notify:\n  enabled: true\n  provider: teams\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
            + "alerts:\n  enabled: true\n  rules:\n"
            + "    - {metric: \"total_devices\", when: \"above\", threshold: 0}\n"
            + "    - {metric: \"patch_pct\", when: \"drops_more_than\", threshold: 5,"
            + " lookback_days: 0}\n"
            + "    - {metric: \"patch_pct\", when: \"sideways\", threshold: 5}\n")
            .write(to: configURL, atomically: true, encoding: .utf8)
        let recorder = try XCTUnwrap(ScheduledRunRecorder(
            workspace: workspace, label: "\(Self.labelPrefix).dropped"))
        await ScheduledRunSignals.notifyMetricAlerts(
            config: try ConfigLoader.load(from: configURL), profile: profile,
            workspace: workspace, recorder: recorder, now: .testNoon)
        recorder.finish(outcome: .ok)
        let log = try String(contentsOf: recorder.logURL, encoding: .utf8)
        XCTAssertTrue(
            log.contains("when='drops_more_than': lookback_days 0 outside 1 to 3650"), log)
        XCTAssertTrue(
            log.contains("when='sideways': unknown metric/operator or invalid threshold"), log)
    }

    func testASummaryDatedAfterTheRunDayDoesNotStopTheAlert() async throws {
        let tomorrow = try plantTomorrowsSummary()
        XCTAssertEqual(
            TrendStore.readSummaries(profile: profile, now: .testNoon).last?.date, tomorrow,
            "set up: the reader keeps the later day, so it is the newest")
        await ScheduledRunSignals.notifyMetricAlerts(
            config: config, profile: profile, workspace: workspace, recorder: nil,
            now: .testNoon)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// The hold says so in the run log, only for a workspace that has alert rules to hold.
    func testTheHeldLineIsSaidOnlyWhereAlertRulesAreOn() throws {
        let line = try XCTUnwrap(ScheduledRunSignals.alertsHeldLine(config: config))
        XCTAssertTrue(line.hasPrefix("[info] metric alerts not evaluated"), line)
        XCTAssertNil(ScheduledRunSignals.alertsHeldLine(config: nil))
        let off = workspace.appendingPathComponent("off.yaml")
        try "alerts:\n  enabled: false\n  rules:\n    - {metric: \"total_devices\", when: \"above\", threshold: 0}\n"
            .write(to: off, atomically: true, encoding: .utf8)
        XCTAssertNil(ScheduledRunSignals.alertsHeldLine(config: try ConfigLoader.load(from: off)))
    }

    /// A CLI collect that stood down or lost its summary evaluates no alert and says why.
    func testACLIRunThatDidNotWriteTheSummaryPostsNoAlertAndSaysSo() async throws {
        let markers = [ReportEngine.standDownLine(reason: "[info] peer collected recently"),
                       "\(ReportEngine.summaryNotWrittenMarker) permission denied"]
        for (index, marker) in markers.enumerated() {
            WebhookCapture.start()
            let honesty = CollectHonestyWatcher()
            honesty.observe(marker)
            let recorder = try XCTUnwrap(ScheduledRunRecorder(
                workspace: workspace, label: "\(Self.labelPrefix).clihold\(index)"))
            var signals = CLIRunSignals(
                profile: profile, workspace: workspace, config: config,
                mode: CLIRunSignals.mode(for: .collect), kind: .collect,
                recorder: recorder, honesty: honesty)
            signals.startedAt = .testNoon
            await signals.finishSuccess()
            XCTAssertTrue(WebhookCapture.posted.filter { $0.contains("Metric alert") }.isEmpty,
                          marker)
            let log = try String(contentsOf: recorder.logURL, encoding: .utf8)
            XCTAssertTrue(log.contains("metric alerts not evaluated"), log)
        }
    }

    func testACLIRunAlertsOnItsStartDay() async {
        var signals = CLIRunSignals(
            profile: profile, workspace: workspace, config: config,
            mode: CLIRunSignals.mode(for: .collect), kind: .collect,
            recorder: nil, honesty: CollectHonestyWatcher())
        signals.startedAt = .testNoon
        await signals.finishSuccess()
        XCTAssertEqual(WebhookCapture.posted.filter { $0.contains("Metric alert") }.count, 1)
    }
}

/// A server-credential alert is sent once per (rule, credential, expiry, state), however many
/// days the condition lasts, and again when the credential is renewed or expires.
final class MetricAlertCredentialRunTests: XCTestCase {
    private let profile = "credalert"
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var workspace: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cred-alert-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile).appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(
            at: try WorkspacePaths.summariesDir(for: profile), withIntermediateDirectories: true)
        WebhookCapture.start()
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func config(detail: String = "full", rules: [String] = [
        "{metric: \"server_credential_days_left\", when: \"below\", threshold: 45}",
    ]) throws -> ReportConfig {
        let url = workspace.appendingPathComponent("config.yaml")
        try ("notify:\n  enabled: true\n  provider: teams\n  detail: \(detail)\n"
            + "  url: \"\(WebhookCapture.webhookURL)\"\n"
            + "alerts:\n  enabled: true\n  rules:\n"
            + rules.map { "    - \($0)\n" }.joined())
            .write(to: url, atomically: true, encoding: .utf8)
        return try ConfigLoader.load(from: url)
    }

    /// Writes the summary for `day` carrying one credential that expires `daysAhead` days after
    /// `Date.testNoon`.
    private func writeSummary(day: Date, expiries: [String: Double]) throws {
        let name = SummaryJSONParser.dateFormatter.string(from: day)
        let entries = expiries.map { key, days in
            #""\#(key)":{"expires":"\#(ISO8601Time.string(Date.testNoon.addingTimeInterval(days * 86_400)))","asOf":"\#(name)"}"#
        }.joined(separator: ",")
        try #"{"date":"\#(name)","totalDevices":5,"source":"jamf-cli","serverCredentialExpiries":{\#(entries)}}"#
            .write(to: try WorkspacePaths.summariesDir(for: profile)
                .appendingPathComponent("summary_\(name).json"), atomically: true, encoding: .utf8)
    }

    private func run(_ config: ReportConfig, on day: Date) async {
        await ScheduledRunSignals.notifyMetricAlerts(
            config: config, profile: profile, workspace: workspace, recorder: nil, now: day)
    }

    private func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: .testNoon) ?? .testNoon
    }

    func testACredentialPostsOnceThenStaysQuietOnLaterDays() async throws {
        let config = try config()
        try writeSummary(day: day(0), expiries: ["ca": 40])
        await run(config, on: day(0))
        await run(config, on: day(0))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        XCTAssertTrue(WebhookCapture.posted[0].contains("Built-in CA expires in 40 days"))
        try writeSummary(day: day(1), expiries: ["ca": 40])
        await run(config, on: day(1))
        XCTAssertEqual(WebhookCapture.posted.count, 1, "the next day does not repeat it")
    }

    func testExpiringThenExpiredPostsTwiceAndAnUnrenewedExpiryNeverAThirdTime() async throws {
        let config = try config()
        try writeSummary(day: day(0), expiries: ["ca": 3])
        await run(config, on: day(0))
        try writeSummary(day: day(4), expiries: ["ca": 3])
        await run(config, on: day(4))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
        XCTAssertTrue(WebhookCapture.posted[1].contains("Built-in CA expired 1 day ago"))
        try writeSummary(day: day(9), expiries: ["ca": 3])
        await run(config, on: day(9))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    func testAnExpiredCredentialPostsTwiceOverItsLifeEvenPastDay61() async throws {
        let config = try config()
        try writeSummary(day: day(0), expiries: ["ca": 3])
        await run(config, on: day(0))
        try writeSummary(day: day(4), expiries: ["ca": 3])
        await run(config, on: day(4))
        // Inside the window, past it (the ledger forgets the entry), and long after.
        for offset in [30, 62, 64, 66, 70, 200] {
            try writeSummary(day: day(offset), expiries: ["ca": 3])
            await run(config, on: day(offset))
        }
        XCTAssertEqual(WebhookCapture.posted.count, 2, "once on crossing, once on expiry")
    }

    func testTwoCredentialsCrossingOnDifferentDaysEachPostOnce() async throws {
        let config = try config()
        try writeSummary(day: day(0), expiries: ["ca": 40, "ade:1": 90])
        await run(config, on: day(0))
        try writeSummary(day: day(50), expiries: ["ca": 40, "ade:1": 90])
        await run(config, on: day(50))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
        XCTAssertTrue(WebhookCapture.posted[1].contains("ADE token expires in"))
        XCTAssertFalse(WebhookCapture.posted[1].contains("ade:1"), "no ID on the card")
    }

    func testARenewedCredentialReArms() async throws {
        let config = try config()
        try writeSummary(day: day(0), expiries: ["ca": 40])
        await run(config, on: day(0))
        try writeSummary(day: day(1), expiries: ["ca": 406])
        await run(config, on: day(1))
        XCTAssertEqual(WebhookCapture.posted.count, 1, "a renewed credential is out of range")
        try writeSummary(day: day(400), expiries: ["ca": 406])
        await run(config, on: day(400))
        XCTAssertEqual(WebhookCapture.posted.count, 2, "the new expiry crossing is a new key")
    }

    func testAFailedSendLeavesTheCredentialPending() async throws {
        let config = try config()
        try writeSummary(day: day(0), expiries: ["ca": 40])
        WebhookCapture.respond(with: 500)
        await run(config, on: day(0))
        WebhookCapture.respond(with: 200)
        await run(config, on: day(0))
        XCTAssertEqual(WebhookCapture.posted.count, 2, "the failed send was not recorded")
        await run(config, on: day(0))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    func testMinimalDetailNamesNeitherTheCredentialNorTheExpiry() async throws {
        let config = try config(detail: "minimal")
        try writeSummary(day: day(0), expiries: ["ca": 40])
        await run(config, on: day(0))
        let body = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(body.contains("A server credential is expiring"), body)
        XCTAssertFalse(body.contains("Built-in CA"), body)
        XCTAssertFalse(body.contains("rule"), "no rule count for credential hits: \(body)")
    }
}
