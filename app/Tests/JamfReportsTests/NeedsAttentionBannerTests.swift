import XCTest
@testable import JamfReports

/// The banner's "Needs attention" entry: its rank, its button and its Dismiss.
@MainActor
final class NeedsAttentionBannerTests: XCTestCase {
    private func freshness(_ kind: DataFreshnessIssue.Kind) -> DataFreshnessIssue {
        DataFreshnessIssue(
            snapshotKind: "security", tier: .refresh, kind: kind,
            lastSuccess: Date(timeIntervalSince1970: 1_700_000_000), consecutiveFailures: 3,
            lastFailure: nil)
    }

    private func item(_ code: AttentionCode, _ message: String, seen: TimeInterval = 0,
                      runLog: String? = nil) -> AttentionItem {
        let date = Date(timeIntervalSince1970: 1_790_000_000 + seen)
        return AttentionItem(code: code, message: message, firstSeen: date, lastSeen: date,
                             count: 1, profile: "p", runLog: runLog)
    }

    func testASentenceBeforeAnotherGivesUpItsFullStop() {
        let open = [item(.backupTimeUnread, "Delete the schedule and add it again."),
                    item(.webhookRejected, "webhook rejected"),
                    item(.runLogNotWritten, "This run could not write its run log.")]
        XCTAssertEqual(
            GlobalHealthBanner.headline(freshness: [], automation: [], attention: open)?.detail,
            "Delete the schedule and add it again; webhook rejected; "
                + "This run could not write its run log.")
    }

    func testItRanksBelowFailingCollectsAndAboveStaleData() throws {
        let open = [item(.webhookRejected, "webhook rejected (HTTP 404)"),
                    item(.protectBackupSkipped, "Protect not backed up")]
        let failing = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness(.failing)], automation: [], attention: open))
        XCTAssertTrue(failing.text.contains("failing to collect"), failing.text)

        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness(.stale)], automation: [], attention: open))
        XCTAssertEqual(shown.text, "2 things need attention")
        XCTAssertEqual(shown.detail, "webhook rejected (HTTP 404); Protect not backed up")
        XCTAssertEqual(GlobalHealthBanner.headline(
            freshness: [], automation: [], attention: [open[1]])?.text,
            "1 thing needs attention")
        XCTAssertEqual(GlobalHealthBanner.headline(
            freshness: [], automation: [], sharedConfig: ["output.output_dir"],
            attention: open)?.text, "Shared config needs confirming on this Mac")
    }

    func testTheButtonFollowsTheTopItemsCode() {
        func action(_ code: AttentionCode) -> GlobalHealthBanner.PrimaryAction {
            GlobalHealthBanner.primaryAction(
                freshness: [freshness(.stale)], canCollect: true,
                attention: [item(code, "x"), item(.webhookRejected, "y")])
        }
        XCTAssertEqual(action(.webhookRejected), .openAutomation)
        XCTAssertEqual(action(.protectBackupSkipped), .openBackups)
        XCTAssertEqual(action(.protectBackupPartial), .openBackups)
        for code in [AttentionCode.schoolZeroDevices, .eaSnapshotUnreadable,
                     .fleetDriftLargeChange, .lostModeStripFailed] {
            XCTAssertEqual(action(code), .openRunHistory, code.rawValue)
        }
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [freshness(.failing)], canCollect: true,
            attention: [item(.protectBackupSkipped, "x")]), .collectNow,
            "a failing collect keeps its button")
    }

    func testTheNewestSightingLeads() {
        let ordered = AttentionItem.ordered([
            item(.schoolZeroDevices, "old", seen: 0), item(.webhookRejected, "new", seen: 60),
        ])
        XCTAssertEqual(ordered.map(\.code), [.webhookRejected, .schoolZeroDevices])
        XCTAssertEqual(
            AttentionItem.ordered([
                item(.webhookRejected, "dated ahead", seen: 9e8), item(.backupStale, "now", seen: 60),
            ]).map(\.code), [.backupStale, .webhookRejected])
    }

    func testDismissHidesAnItemUntilItClearsAndOpensAgain() throws {
        let suite = "attention-dismiss-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(InMemoryDefaults(suiteName: suite))
        let open = item(.webhookRejected, "HTTP 404")
        AttentionDismissals.dismiss([open], in: defaults)
        XCTAssertTrue(AttentionDismissals.isDismissed(open, in: defaults))
        var repeated = open
        repeated.lastSeen = open.lastSeen.addingTimeInterval(3600)
        repeated.count = 2
        XCTAssertTrue(AttentionDismissals.isDismissed(repeated, in: defaults),
                      "an hourly repeat of the same open item stays hidden")
        let reopened = item(.webhookRejected, "HTTP 404", seen: 7200)
        XCTAssertFalse(AttentionDismissals.isDismissed(reopened, in: defaults),
                       "cleared and opened again, it shows")
        XCTAssertFalse(AttentionDismissals.isDismissed(
            item(.schoolZeroDevices, "x"), in: defaults))
    }

    /// Only an item worked out at each refresh is forgotten once it is gone: a logged one is
    /// absent from a list that did not read its log.
    func testOnlyItemsWithoutAFirstSightingAreForgotten() throws {
        let defaults = try XCTUnwrap(InMemoryDefaults(suiteName: "attention-forget-\(UUID())"))
        let logged = item(.webhookRejected, "HTTP 404")
        let workedOut = AttentionDismissals.workedOut.map { code in
            var made = item(code, "x")
            if code == .backupStale { return made }
            // What 3.0's betas stored for these is a date: not a dismissal of this one.
            AttentionDismissals.dismiss([made], in: defaults)
            made.dismissKey = AttentionDismissals.key(of: ["a", nil])
            XCTAssertFalse(AttentionDismissals.isDismissed(made, in: defaults), code.rawValue)
            return made
        }
        AttentionDismissals.dismiss(workedOut + [logged], in: defaults)
        AttentionDismissals.forgetCleared(workedOut, profiles: [logged.profile], in: defaults)
        XCTAssertTrue(workedOut.allSatisfy { AttentionDismissals.isDismissed($0, in: defaults) })
        AttentionDismissals.forgetCleared([], profiles: [logged.profile], in: defaults)
        XCTAssertFalse(workedOut.contains { AttentionDismissals.isDismissed($0, in: defaults) })
        XCTAssertTrue(AttentionDismissals.isDismissed(logged, in: defaults))
    }
}
