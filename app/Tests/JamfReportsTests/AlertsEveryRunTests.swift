import Foundation
import XCTest
@testable import JamfReports

/// A run that wrote its own summary judges the alert rules on it, whatever shape the run had: a
/// full run did, and the snapshot-only run and the included CLI's `collect` ask the same
/// question. A write that fails after this run's own write leaves its file on disk, so the rules
/// are judged on it; only the success card waits for a clean write. The CLI collect is run here;
/// the snapshot-only block of `HeadlessRun` has no seam to run, so
/// `CollectHonestyTests.testEveryAlertEvaluationSiteIsGatedAndSaysWhenItHolds` reads its source.
final class AlertsEveryRunTests: XCTestCase {
    private let profile = "alertsrun"
    private static let labelPrefix = "com.github.tonyyo11.jamf-reports-community.alertsrun"
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var workspace: URL!
    nonisolated(unsafe) private var config: ReportConfig!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alerts-every-run-\(UUID().uuidString)", isDirectory: true)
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
        let day = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        try #"{"date":"\#(day)","totalDevices":5,"source":"jamf-cli"}"#.write(
            to: summaries.appendingPathComponent("summary_\(day).json"),
            atomically: true, encoding: .utf8)
        WebhookCapture.start()
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func cliCollect(
        observing lines: [String], label: String
    ) throws -> (signals: CLIRunSignals, recorder: ScheduledRunRecorder) {
        let honesty = CollectHonestyWatcher()
        for line in lines { honesty.observe(line) }
        let recorder = try XCTUnwrap(ScheduledRunRecorder(workspace: workspace, label: label))
        return (CLIRunSignals(
            profile: profile, workspace: workspace, config: config,
            mode: CLIRunSignals.mode(for: .collect), kind: .collect,
            recorder: recorder, honesty: honesty, startedAt: .testNoon), recorder)
    }

    private func log(of recorder: ScheduledRunRecorder) throws -> String {
        try String(contentsOf: recorder.logURL, encoding: .utf8)
    }

    /// The collect wrote its summary and a later write failed: the file on disk is this run's, so
    /// its rules are judged (one alert post, no hold line), and the success card, which names
    /// that file, is not sent.
    func testACliCollectJudgesAlertsAfterALaterWriteFailedButSendsNoSuccessCard() async throws {
        let (signals, recorder) = try cliCollect(observing: [
            ReportEngine.earlySummaryWrittenLine,
            "\(ReportEngine.summaryNotWrittenMarker) disk full",
        ], label: "\(Self.labelPrefix).later")
        XCTAssertFalse(signals.announcesSuccess, "the card waits for a clean write")
        await signals.finishSuccess()
        XCTAssertEqual(WebhookCapture.posted.count, 1, "the alert rule is judged, no card")
        XCTAssertTrue(WebhookCapture.posted[0].contains("Metric alert"), "the post is the alert")
        XCTAssertFalse(try log(of: recorder).contains("metric alerts not evaluated"))
    }

    /// A run Run History shows as Partial must not post a card that says Success.
    func testAPartialCliCollectPostsAPartialCard() async throws {
        let (signals, _) = try cliCollect(observing: [
            ReportEngine.earlySummaryWrittenLine,
            ReportEngine.unlandedSourcesLine(["scripts"], attempted: 3),
        ], label: "\(Self.labelPrefix).partial")
        let outcome = await signals.finishSuccess()
        XCTAssertEqual(outcome, .partial)
        let card = try XCTUnwrap(
            WebhookCapture.posted.first { $0.contains("Scheduled run finished") },
            "\(WebhookCapture.posted)")
        XCTAssertTrue(card.contains("Partial"), card)
        XCTAssertFalse(card.contains("Success"), card)
        XCTAssertTrue(card.contains(#""style":"warning""#), card)
    }

    /// The MDM summary was not written, and the environment overlay then rewrote the day's file
    /// that was already there: the file on disk carries this run's fields, so the rules are
    /// judged. The overlay prints no `[ok] wrote` line and is not the run writing the day's
    /// summary, so Trends did not advance and the success card stays out.
    func testAnOverlayRewriteAfterAFailedSummaryWriteStillJudgesAlerts() async throws {
        let failure = "\(ReportEngine.summaryNotWrittenMarker) disk full"
        let overlay = "[info] summary_2026-12-01.json"
            + "\(ReportEngine.environmentFieldsAddedInfix)products protect"
        let overlayOnly = CollectHonestyWatcher()
        overlayOnly.observe(overlay)
        XCTAssertTrue(overlayOnly.rewroteSummaryWithEnvironment)
        XCTAssertFalse(overlayOnly.wroteSummary, "the overlay is not the run writing the summary")
        XCTAssertFalse(overlayOnly.advancedTrends, "the overlay does not advance Trends")
        let both = CollectHonestyWatcher()
        both.observe(failure)
        both.observe(overlay)
        XCTAssertTrue(
            ScheduledRunSignals.evaluatesAlertsAfterRun(mode: .snapshotOnly, honesty: both))
        let (signals, _) = try cliCollect(
            observing: [failure, overlay], label: "\(Self.labelPrefix).overlay")
        await signals.finishSuccess()
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// A summary that never reached disk, or a stand-down, leaves an earlier run's file as the
    /// day's: nothing is judged, nothing is sent, and the run log says the rules were held.
    func testACliCollectThatWroteNothingJudgesNoAlertsAndSaysSo() async throws {
        for (index, lines) in [
            ["\(ReportEngine.summaryNotWrittenMarker) disk full"],
            [ReportEngine.standDownLine(reason: "[info] peer collected recently")],
        ].enumerated() {
            WebhookCapture.start()
            let (signals, recorder) = try cliCollect(
                observing: lines, label: "\(Self.labelPrefix).none\(index)")
            await signals.finishSuccess()
            XCTAssertTrue(WebhookCapture.posted.isEmpty, "\(lines)")
            XCTAssertTrue(
                try log(of: recorder).contains("metric alerts not evaluated"), "\(lines)")
        }
    }
}
