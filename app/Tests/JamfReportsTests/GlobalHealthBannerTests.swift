import XCTest
@testable import JamfReports

/// Headline derivation for the app-wide health strip.
///
/// The banner is the only surface that follows the operator onto every screen,
/// so what it chooses to say when several things are wrong at once matters:
/// a reproducing collection failure outranks the staleness it causes, and
/// staleness outranks a schedule issue that Overview already reports in detail.
@MainActor
final class GlobalHealthBannerTests: XCTestCase {

    private func freshness(
        _ kind: String,
        _ issueKind: DataFreshnessIssue.Kind,
        failures: Int = 0,
        neverCollected: Bool = false
    ) -> DataFreshnessIssue {
        DataFreshnessIssue(
            snapshotKind: kind,
            tier: .refresh,
            kind: issueKind,
            lastSuccess: neverCollected ? nil : Date(timeIntervalSince1970: 1_700_000_000),
            consecutiveFailures: failures,
            lastFailure: nil
        )
    }

    private func schedule(_ label: String) -> AutomationHealthIssue {
        AutomationHealthIssue(
            label: label, displayName: "Managed Reports", kind: .overdue,
            expectedFire: Date(), lastRunFinishedAt: nil
        )
    }

    private func failingSchedule(
        _ name: String, cause: RunFailureCause? = nil
    ) -> AutomationHealthIssue {
        AutomationHealthIssue(
            label: "l.\(name)", displayName: name, kind: .failing, expectedFire: nil,
            lastRunFinishedAt: Date(), lastRunExitCode: 1, lastRunCause: cause)
    }

    /// One failing schedule says why beside its name, so the admin sees a rotated secret from
    /// any screen without opening Automation.
    func testALoneFailingScheduleNamesItsCause() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [failingSchedule("Nightly", cause: .signInRejected)]))
        XCTAssertEqual(headline.text, "1 scheduled run is failing")
        XCTAssertEqual(
            headline.detail,
            "Nightly — " + RunFailureCause.signInRejected.text(operation: "Last run"))
    }

    /// A schedule the app will never run has no run to take a cause from: it says why instead.
    func testALoneRefusedScheduleNamesItsReason() throws {
        let refused = AutomationHealthIssue(
            label: "a", displayName: "Nightly", kind: .failing, expectedFire: nil,
            lastRunFinishedAt: nil, reason: "Its time cannot be read.")
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [refused]))
        XCTAssertEqual(headline.detail, "Nightly — Its time cannot be read.")
    }

    func testSeveralFailingSchedulesKeepTheirNamesOnly() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [],
            automation: [
                failingSchedule("A", cause: .signInRejected),
                failingSchedule("B", cause: .signInRejected),
            ]))
        XCTAssertEqual(headline.detail, "A, B")
    }

    func testAFailingScheduleWithNoCauseKeepsItsName() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [failingSchedule("Nightly")]))
        XCTAssertEqual(headline.detail, "Nightly")
    }

    /// A data source that fails to collect still leads: the schedule's cause is its row's, not
    /// the banner's.
    func testAFailingDataSourceStillOutranksAFailingSchedule() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("computers", .failing, failures: 3)],
            automation: [failingSchedule("Nightly", cause: .signInRejected)]))
        XCTAssertTrue(headline.text.contains("failing to collect"), headline.text)
        XCTAssertFalse(try XCTUnwrap(headline.detail).contains("Nightly"))
    }

    /// A linked-folder note drops out of the headline, so it does not move the button either.
    func testALinkedFolderNoteLeavesTheReviewAction() {
        let note = AutomationHealthIssue(
            label: "a", displayName: "Managed Reports", kind: .warning,
            expectedFire: nil, lastRunFinishedAt: nil, reason: "linked")

        XCTAssertTrue(GlobalHealthBanner.reviewLeads(
            freshness: [], sharedConfig: [], firstSightReview: ["output.output_dir"],
            automationFolderRefused: false, attention: [], automation: [note]))
        XCTAssertFalse(GlobalHealthBanner.reviewLeads(
            freshness: [], sharedConfig: [], firstSightReview: ["output.output_dir"],
            automationFolderRefused: false, attention: [], automation: [note, schedule("b")]))
    }

    func testHealthyFleetShowsNothing() {
        XCTAssertNil(GlobalHealthBanner.headline(freshness: [], automation: []))
    }

    func testFailingKindOutranksStaleAndSchedule() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [
                freshness("security", .stale), freshness("computers", .failing, failures: 3)
            ],
            automation: [schedule("a")]
        ))
        XCTAssertEqual(headline.tone, .danger)
        XCTAssertTrue(headline.text.contains("failing to collect"), headline.text)
        XCTAssertTrue(try XCTUnwrap(headline.detail).contains("computers"))
    }

    func testSharedConfigNeedingConfirmationRanksBelowFailingAndAboveStale() throws {
        let keys = ["output.output_dir", "retention.mode"]
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("security", .stale)], automation: [schedule("a")],
            sharedConfig: keys))
        XCTAssertEqual(shown.tone, .warn)
        XCTAssertEqual(shown.text, "Shared config needs confirming on this Mac")
        XCTAssertTrue(try XCTUnwrap(shown.detail).contains("output.output_dir, retention.mode"))
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [freshness("security", .stale)], canCollect: true, sharedConfig: keys),
            .openConfigDoctor)

        let failing = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("computers", .failing, failures: 3)], automation: [],
            sharedConfig: keys))
        XCTAssertTrue(failing.text.contains("failing to collect"), failing.text)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [freshness("computers", .failing, failures: 3)], canCollect: true,
            sharedConfig: keys), .collectNow)
    }

    /// Hand-built schedules do not run while the list cannot be read: the row ranks with a linked
    /// automation folder, below failing collects and held keys, above what needs attention, and
    /// its button is Automation with no dismiss of the attention list it ranks above.
    func testAnUnreadableScheduleListRanksWithTheLinkedFolderAndLeadsAttention() throws {
        let why = "schedules.json is not valid schedule data, so it was not read. "
            + "Restore a copy of the file."
        let attention = [AttentionItem(
            code: .proBackupChoiceNeeded, message: "m", firstSeen: Date(), lastSeen: Date(),
            count: 1, profile: "a", runLog: nil)]
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("security", .stale)], automation: [schedule("a")],
            scheduleStoreUnreadable: why, attention: attention))
        XCTAssertEqual(shown.tone, .warn)
        XCTAssertEqual(shown.text, "schedules.json could not be read")
        XCTAssertTrue(try XCTUnwrap(shown.detail).hasPrefix(why), shown.detail ?? "")
        XCTAssertTrue(try XCTUnwrap(shown.detail).contains("hand-built schedules do not run"))
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [freshness("security", .stale)], canCollect: true,
            scheduleStoreUnreadable: true, attention: attention), .openAutomation)
        XCTAssertFalse(GlobalHealthBanner.attentionLeads(
            freshness: [], sharedConfig: [], automationFolderRefused: false,
            scheduleStoreUnreadable: true, attention: attention), "no dismiss on this row")
        XCTAssertFalse(GlobalHealthBanner.reviewLeads(
            freshness: [], sharedConfig: [], firstSightReview: ["notify.url"],
            automationFolderRefused: false, scheduleStoreUnreadable: true, attention: []))

        let failing = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("computers", .failing, failures: 3)], automation: [],
            scheduleStoreUnreadable: why))
        XCTAssertTrue(failing.text.contains("failing to collect"), failing.text)
        let held = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], sharedConfig: ["notify.url"],
            scheduleStoreUnreadable: why))
        XCTAssertEqual(held.text, "Shared config needs confirming on this Mac")
        XCTAssertNil(GlobalHealthBanner.headline(freshness: [], automation: []))
    }

    /// Both can be true at once: the list is unreadable and the background item is off. The
    /// list's headline keeps the banner (its fix is a file the app cannot repair), and its
    /// detail names the second fact, so "Automation is off" is not hidden until the file reads.
    func testAnUnreadableListStillSaysTheBackgroundItemIsOff() throws {
        let why = "schedules.json is not valid schedule data, so it was not read."
        let disabled = AutomationHealthIssue(
            label: AutomationHealth.tickerLabel, displayName: "Background item disabled",
            kind: .tickerDisabled, isMulti: true, profile: "",
            expectedFire: nil, lastRunFinishedAt: nil)
        let both = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [disabled], scheduleStoreUnreadable: why))
        XCTAssertEqual(both.text, "schedules.json could not be read")
        XCTAssertEqual(
            both.detail,
            "\(why) Until it reads, hand-built schedules do not run, and \(ProductName.display) is not "
                + "allowed to run in the background.")
        let alone = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [schedule("a")], scheduleStoreUnreadable: why))
        XCTAssertEqual(
            alone.detail,
            "\(why) Until it reads, hand-built schedules do not run and the background item "
                + "is left as it is.")
    }

    /// The banner's `scheduleStoreUnreadable` defaults to nil, so deleting the argument at the
    /// one place the app builds the banner still compiles and the unreadable-list headline
    /// never shows. The tests above call `headline` directly; this pins the wiring.
    func testTheAppPassesTheUnreadableListToTheBanner() throws {
        let content = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/ContentView.swift"),
            encoding: .utf8)
        XCTAssertEqual(
            content.components(separatedBy: "GlobalHealthBanner(").count - 1, 1,
            "a second banner site needs its own pin")
        let passed = #"scheduleStoreUnreadable:\s*AutomationHealthModel\.shared\.scheduleStoreUnreadable"#
        XCTAssertNotNil(content.range(of: passed, options: .regularExpression))
    }

    /// An item can be about a workspace that is not the open one: the button opens that one's
    /// Backups, not the open one's.
    func testOpenBackupsGoesToTheWorkspaceTheItemIsAbout() throws {
        var opened: [String?] = []
        let item = AttentionItem(
            code: .backupStale, message: "The newest backup is old", firstSeen: Date(),
            lastSeen: Date(), count: 1, profile: "other", runLog: nil)
        let banner = GlobalHealthBanner(
            freshnessIssues: [], automationIssues: [], isRemediating: false,
            onOpenAutomation: { XCTFail("opened Automation") }, attentionItems: [item],
            onOpenBackups: { opened.append($0) })
        banner.bannerAction().handler()
        XCTAssertEqual(opened, ["other"])

        let content = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/ContentView.swift"),
            encoding: .utf8)
        let body = try XCTUnwrap(content.components(separatedBy: "func openBackups(of owner: String?) {")
            .last?.components(separatedBy: "\n    }\n").first)
        XCTAssertTrue(body.contains("openWorkspace(of: owner)"), body)
        XCTAssertTrue(content.contains("onOpenBackups: { openBackups(of: $0) }"))
    }

    func testSharedConfigNamesAtMostThreeKeys() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [],
            sharedConfig: ["a", "b", "c", "d", "e"]))
        XCTAssertTrue(try XCTUnwrap(headline.detail).hasPrefix("a, b, c +2 more"))
    }

    func testStaleOutranksSchedule() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("security", .stale)],
            automation: [schedule("a")]
        ))
        XCTAssertEqual(headline.tone, .warn)
        XCTAssertTrue(headline.text.contains("behind schedule"), headline.text)
    }

    func testScheduleIssueSurfacesWhenDataIsFine() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [schedule("a")]
        ))
        XCTAssertTrue(headline.text.contains("overdue"), headline.text)
        XCTAssertEqual(headline.detail, "Managed Reports")
    }

    func testDisabledBackgroundItemSaysAutomationIsOffNotFailing() throws {
        let disabled = AutomationHealthIssue(
            label: AutomationHealth.tickerLabel, displayName: "Background item disabled",
            kind: .tickerDisabled, isMulti: true, profile: "",
            expectedFire: nil, lastRunFinishedAt: nil)
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [disabled]
        ))
        XCTAssertEqual(headline.text, "Automation is off")
        XCTAssertFalse(headline.text.contains("failing"), headline.text)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(freshness: [], canCollect: true),
                       .openAutomation)
    }

    func testSingularAndPluralAgree() throws {
        let one = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("security", .stale)], automation: []
        ))
        XCTAssertTrue(one.text.hasPrefix("1 data source is"), one.text)

        let two = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [freshness("a", .stale), freshness("b", .stale)], automation: []
        ))
        XCTAssertTrue(two.text.hasPrefix("2 data sources are"), two.text)
    }

    /// A fleet with every kind broken must not push the banner into a wall of
    /// text. Asserts the WHOLE detail string, not just that "+2 more" appears
    /// somewhere in it: a mutation that listed all five names while still
    /// appending "+2 more" passed the substring version of this test.
    func testLongKindListNamesAtMostTheCapThenCollapses() throws {
        let many = ["a", "b", "c", "d", "e"].map { freshness($0, .stale) }
        let headline = try XCTUnwrap(
            GlobalHealthBanner.headline(freshness: many, automation: [])
        )
        XCTAssertEqual(try XCTUnwrap(headline.detail), "a, b, c +2 more — a re-scan is needed")
    }

    func testAtTheCapNothingIsCollapsed() throws {
        let exactly = ["a", "b", "c"].map { freshness($0, .stale) }
        let headline = try XCTUnwrap(
            GlobalHealthBanner.headline(freshness: exactly, automation: [])
        )
        XCTAssertEqual(try XCTUnwrap(headline.detail), "a, b, c — a re-scan is needed")
    }

    func testCapIsThree() {
        XCTAssertEqual(GlobalHealthBanner.maxNamedKinds, 3)
    }

    // MARK: - Primary action

    /// The field defect: a red strip whose only button opened a screen with no
    /// re-collect control. Anything collectable now offers the collect.
    func testFreshnessIssuesOfferCollectNow() {
        XCTAssertEqual(
            GlobalHealthBanner.primaryAction(
                freshness: [freshness("security", .failing, failures: 6)], canCollect: true
            ),
            .collectNow
        )
        XCTAssertEqual(GlobalHealthBanner.PrimaryAction.collectNow.label, "Collect now")
    }

    /// A schedule that has not fired is not fixed by collecting — that button
    /// still has to go to Automation.
    func testScheduleOnlyIssuesKeepOpenAutomation() {
        XCTAssertEqual(
            GlobalHealthBanner.primaryAction(
                freshness: [], canCollect: true
            ),
            .openAutomation
        )
    }

    /// A caller that wires no collect handler must not be offered a button
    /// that does nothing.
    func testCollectNowIsNotOfferedWithoutAHandler() {
        XCTAssertEqual(
            GlobalHealthBanner.primaryAction(
                freshness: [freshness("security", .stale)], canCollect: false
            ),
            .openAutomation
        )
    }

    // MARK: - Cause in the detail line (2.8.1)

    private func failing(_ kind: String, _ cause: FailureCause?) -> DataFreshnessIssue {
        DataFreshnessIssue(
            snapshotKind: kind, tier: .inventory, kind: .failing,
            lastSuccess: nil, consecutiveFailures: 2, lastFailure: nil, cause: cause
        )
    }

    private func permission(_ names: [String]) -> FailureCause {
        FailureCause(kind: .missingPermission, names: names, hint: nil, exitCode: 5)
    }

    func testASharedMissingPermissionIsNamed() throws {
        let grant = "Compliance > Compliance Benchmarks: Read (compliance-benchmarks:read)"
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [failing("compliance-rules", permission([grant])),
                        failing("compliance-devices", permission([grant]))],
            automation: []))
        XCTAssertEqual(headline.detail,
                       "compliance-rules, compliance-devices — missing permission: " + grant)
    }

    func testASharedRejectedEnvironmentIDIsNamed() throws {
        let unknown = FailureCause(kind: .unknownEnvironment, names: [], hint: nil, exitCode: 4)
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [failing("security", unknown), failing("computers", unknown)],
            automation: []))
        XCTAssertEqual(headline.detail,
                       "security, computers — the gateway does not recognise the environment ID")
    }

    func testASharedSnapshotWriteFailureIsNamed() throws {
        let cause = FailureCause.snapshotNotWritten(exitCode: 0)
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [failing("security", cause), failing("computers", cause)],
            automation: []))
        XCTAssertEqual(headline.detail, "security, computers — the snapshot could not be written")
    }

    func testAPlainExitCodeAndAMixedSnapshotWriteKeepTheGeneralWording() throws {
        let plain = FailureCause(kind: .other, names: [], hint: nil, exitCode: 1)
        let written = FailureCause.snapshotNotWritten(exitCode: 0)
        for causes in [[plain, plain], [written, plain], [written, permission([])]] {
            let headline = try XCTUnwrap(GlobalHealthBanner.headline(
                freshness: [failing("security", causes[0]), failing("computers", causes[1])],
                automation: []))
            XCTAssertEqual(headline.detail,
                           "security, computers — data on screens using them is out of date")
        }
    }

    func testMixedOrMissingCausesKeepTheGeneralWording() throws {
        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [failing("security", permission([])), failing("computers", nil)],
            automation: []))
        XCTAssertEqual(headline.detail,
                       "security, computers — data on screens using them is out of date")
    }

    func testManyPermissionNamesCollapse() {
        let reason = GlobalHealthBanner.failingReason(
            [failing("a", permission(["P1", "P2"])), failing("b", permission(["P2", "P3", "P4"]))])
        XCTAssertEqual(reason, "missing permission: P1; P2; P3 +1 more")
    }

    func testARefusedAutomationFolderIsAWarnEntryBelowFailingKindsAndSharedConfig() {
        let refused = GlobalHealthBanner.headline(
            freshness: [freshness("security", .stale)], automation: [],
            automationFolderRefused: true)
        XCTAssertEqual(refused?.text, "The automation folder is a link")
        XCTAssertEqual(refused?.tone, .warn)

        XCTAssertEqual(GlobalHealthBanner.headline(
            freshness: [freshness("security", .failing, failures: 3)], automation: [],
            automationFolderRefused: true)?.tone, .danger)
        XCTAssertEqual(GlobalHealthBanner.headline(
            freshness: [], automation: [], sharedConfig: ["output.output_dir"],
            automationFolderRefused: true)?.text, "Shared config needs confirming on this Mac")
        XCTAssertNil(GlobalHealthBanner.headline(freshness: [], automation: []))
    }

    func testTheRefusedFolderEntryOffersConfigDoctor() {
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [], canCollect: true, automationFolderRefused: true), .openConfigDoctor)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [freshness("security", .failing, failures: 3)], canCollect: true,
            automationFolderRefused: true), .collectNow)
    }

    // MARK: - First-sight review

    private func attentionItem() -> AttentionItem {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        return AttentionItem(
            code: .webhookRejected, message: "webhook rejected (HTTP 404)", firstSeen: date,
            lastSeen: date, count: 1, profile: "p", runLog: nil)
    }

    func testAReviewWaitingForAnswerIsAnInfoEntryThatOpensConfigDoctor() throws {
        let keys = ["notify.url", "branding.logo_path"]
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], firstSightReview: keys))
        XCTAssertEqual(shown.tone, .info)
        XCTAssertEqual(shown.text, "Shared config values to review on this Mac")
        XCTAssertEqual(
            shown.detail,
            "notify.url, branding.logo_path — in use now; review them in Config Doctor")
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [], canCollect: true, firstSightReview: keys), .openConfigDoctor)
    }

    /// The review is an info entry about values that already work, so it ranks last: a source
    /// never collected, a background item that is off and a schedule that is overdue all
    /// outrank it, each with its own button.
    func testAReviewRanksBelowNeverCollectedAndEveryScheduleIssue() throws {
        let keys = ["notify.url"]
        let never = [freshness("security", .stale, neverCollected: true)]
        let neverShown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: never, automation: [], firstSightReview: keys))
        XCTAssertTrue(neverShown.text.contains("not collected yet"), neverShown.text)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: never, canCollect: true, firstSightReview: keys), .collectNow)

        let disabled = AutomationHealthIssue(
            label: "ticker", displayName: "Background item", kind: .tickerDisabled, isMulti: true,
            profile: "", expectedFire: nil, lastRunFinishedAt: nil)
        for issues in [[disabled], [schedule("a")]] {
            let shown = try XCTUnwrap(GlobalHealthBanner.headline(
                freshness: [], automation: issues, firstSightReview: keys))
            XCTAssertNotEqual(shown.text, "Shared config values to review on this Mac")
            XCTAssertFalse(GlobalHealthBanner.reviewLeads(
                freshness: [], sharedConfig: [], firstSightReview: keys,
                automationFolderRefused: false, attention: [], automation: issues))
            XCTAssertEqual(GlobalHealthBanner.primaryAction(
                freshness: [], canCollect: true, firstSightReview: keys, automation: issues),
                .openAutomation, "the button follows the schedule entry, not the review")
        }
    }

    func testHeldKeysKeepTheirTextAndCountTheReviewsBesideThem() throws {
        let base = "output.output_dir — background runs use safe values until you confirm"
        for (reviews, suffix) in [
            (["notify.url"], " · 1 value to review"),
            (["notify.url", "notify.detail"], " · 2 values to review"),
            ([], ""),
        ] {
            let shown = try XCTUnwrap(GlobalHealthBanner.headline(
                freshness: [], automation: [], sharedConfig: ["output.output_dir"],
                firstSightReview: reviews))
            XCTAssertEqual(shown.tone, .warn)
            XCTAssertEqual(shown.text, "Shared config needs confirming on this Mac")
            XCTAssertEqual(shown.detail, base + suffix)
        }
    }

    func testAFailingCollectOutranksAReviewAndKeepsItsButton() throws {
        let failing = [freshness("computers", .failing, failures: 3)]
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: failing, automation: [], firstSightReview: ["notify.url"]))
        XCTAssertTrue(shown.text.contains("failing to collect"), shown.text)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: failing, canCollect: true, firstSightReview: ["notify.url"]), .collectNow)
    }

    func testAReviewRanksBelowAttentionAndStaleDataAndKeepsTheirButtons() throws {
        let review = ["a", "b", "c", "d", "e"]
        let stale = [freshness("security", .stale)]
        let staleShown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: stale, automation: [], firstSightReview: review))
        XCTAssertTrue(staleShown.text.contains("behind schedule"), staleShown.text)
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: stale, canCollect: true, firstSightReview: review), .collectNow)

        let attention = [attentionItem()]
        let attentionShown = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], firstSightReview: review, attention: attention))
        XCTAssertTrue(attentionShown.text.contains("needs attention"), attentionShown.text)
        XCTAssertTrue(GlobalHealthBanner.attentionLeads(
            freshness: [], sharedConfig: [], automationFolderRefused: false,
            attention: attention))
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [], canCollect: true, firstSightReview: review, attention: attention),
            .openAutomation)
        XCTAssertFalse(GlobalHealthBanner.reviewLeads(
            freshness: [], sharedConfig: [], firstSightReview: review,
            automationFolderRefused: false, attention: attention))

        let alone = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [], firstSightReview: review))
        XCTAssertTrue(try XCTUnwrap(alone.detail).hasPrefix("a, b, c +2 more"))
    }

    func testNothingToReviewLeavesTheBannerAlone() {
        XCTAssertNil(GlobalHealthBanner.headline(
            freshness: [], automation: [], firstSightReview: []))
    }

    func testRunsNotStartingOutranksALoggedWarningAndOpensAutomation() throws {
        let silent = try XCTUnwrap(AutomationHealth.silentTicker(.silent))
        let attention = [AttentionItem(
            code: .backupStale, message: "m", firstSeen: Date(), lastSeen: Date(),
            count: 1, profile: "a", runLog: nil)]

        let headline = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [silent], attention: attention))

        XCTAssertEqual(headline.text, "Scheduled runs are not starting")
        XCTAssertTrue(try XCTUnwrap(headline.detail).contains("Restart this Mac"))
        XCTAssertEqual(GlobalHealthBanner.primaryAction(
            freshness: [], canCollect: true, attention: attention, automation: [silent]),
            .openAutomation)
        XCTAssertFalse(GlobalHealthBanner.attentionLeads(
            freshness: [], sharedConfig: [], automationFolderRefused: false,
            attention: attention, automation: [silent]), "no Dismiss on a headline it is not")
    }

    func testAnUnreadableRecordIsItsOwnHeadlineAndAnUnreadableStoreStillNamesBoth() throws {
        let unreadable = try XCTUnwrap(AutomationHealth.silentTicker(.unreadable))
        let cannot = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [unreadable]))
        XCTAssertEqual(cannot.text, "Scheduled runs cannot be checked")
        XCTAssertFalse(
            try XCTUnwrap(cannot.detail).localizedCaseInsensitiveContains("restart"),
            cannot.detail ?? "")

        let silent = try XCTUnwrap(AutomationHealth.silentTicker(.silent))
        let store = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: [silent], scheduleStoreUnreadable: "why."))
        XCTAssertEqual(store.text, "schedules.json could not be read")
        XCTAssertTrue(try XCTUnwrap(store.detail).contains("restart this Mac"), store.detail ?? "")
    }

    func testAnItemThatIsNotRegisteredIsHeadlinedAsNotSetUp() throws {
        let off = AutomationHealth.evaluate(
            inputs: [], tickerStatus: .notRegistered, wantsTicker: true)
        let shown = try XCTUnwrap(GlobalHealthBanner.headline(freshness: [], automation: off))
        XCTAssertTrue(shown.text.contains("not set up"), shown.text)
        XCTAssertTrue(try XCTUnwrap(shown.detail).hasPrefix("Open "), shown.detail ?? "")

        let store = try XCTUnwrap(GlobalHealthBanner.headline(
            freshness: [], automation: off, scheduleStoreUnreadable: "why."))
        XCTAssertTrue(try XCTUnwrap(store.detail).contains("not set up"), store.detail ?? "")
        XCTAssertFalse(try XCTUnwrap(store.detail).contains("not allowed"), store.detail ?? "")
    }

    /// The headlines that outrank the item's own keep its sentence, so nothing hides that
    /// nothing is starting.
    func testAHeadlineAboutSomethingElseStillSaysTheItemIsStopped() throws {
        let silent = try XCTUnwrap(AutomationHealth.silentTicker(.silent))
        let off = AutomationHealth.evaluate(
            inputs: [], tickerStatus: .requiresApproval, wantsTicker: true)
        for (issues, sentence) in [
            ([silent], "Scheduled runs are not starting."), (off, "paused until"),
        ] {
            let headlines = [
                GlobalHealthBanner.headline(
                    freshness: [freshness("security", .failing)], automation: issues),
                GlobalHealthBanner.headline(
                    freshness: [], automation: issues, sharedConfig: ["notify.url"]),
                GlobalHealthBanner.headline(
                    freshness: [], automation: issues, sharedConfig: ["notify.url"],
                    sharedConfigUnreadable: "why."),
                GlobalHealthBanner.headline(
                    freshness: [], automation: issues, automationFolderRefused: true),
            ]
            for headline in headlines {
                let detail = try XCTUnwrap(headline?.detail)
                XCTAssertTrue(
                    detail.split(separator: "\n").last?.contains(sentence) == true,
                    "\(headline?.text ?? ""): \(detail)")
                XCTAssertTrue(detail.contains("\n"), "on its own line: \(detail)")
            }
        }
    }
}
