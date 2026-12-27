import XCTest
import os
@testable import JamfReports

/// The background item says by webhook, once for each stale spell, that a workspace's scheduled
/// backup stopped arriving: the Needs attention item is seen only with the app open.
final class StaleBackupCardTests: XCTestCase {

    nonisolated(unsafe) private var root: URL!
    private let workspaceName = "stalecard"
    private let day: TimeInterval = 86_400
    private let start = Date.testNoon

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stale-card-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Jamf-Reports/\(workspaceName)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.deletingLastPathComponent().path, 1)
        WebhookCapture.start()
        try write()
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        chmod(cards.appendingPathComponent(workspaceName).path, 0o700)
        try? FileManager.default.removeItem(at: root)
    }

    private var cards: URL { root.appendingPathComponent("cards", isDirectory: true) }
    private var mark: URL { cards.appendingPathComponent("\(workspaceName)/mark") }

    private func write(detail: String = "full", enabled: Bool = true, extra: String = "") throws {
        try """
        notify:
          enabled: \(enabled)
          provider: teams
          url: "\(WebhookCapture.webhookURL)"
          detail: \(detail)
        \(extra)
        """.write(
            to: try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
                .appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func stale(newest: Date?, _ text: String = "The newest backup is 20 days old")
        -> (item: AttentionItem, newestKept: Date?) {
        (AttentionItem(
            code: .backupStale, message: text, firstSeen: start, lastSeen: start, count: 1,
            profile: workspaceName, runLog: nil), newest)
    }

    /// One wake of the background item, `days` after the first; returns whether it looked.
    @discardableResult
    private func wake(
        _ days: Double, finds found: (item: AttentionItem, newestKept: Date?)?,
        excluding: Set<String> = []
    ) async -> Bool {
        nonisolated(unsafe) var looked = false
        await ScheduledRunSignals.notifyStaleBackups(
            profiles: [workspaceName], excluding: excluding, stateRoot: cards,
            now: start.addingTimeInterval(days * day)
        ) { _, _ in
            looked = true
            return found.map { .stale(item: $0.item, newestKept: $0.newestKept) } ?? .nothing
        }
        return looked
    }

    /// Where each day's first wake is the run itself, the first looks fall inside the wait after
    /// it. None of them is that day's look, or the card would never go out.
    func testALookThatIsTooEarlyIsNotTheDaysLook() async {
        let missing = stale(newest: nil)
        for (hours, look) in [
            (0.0, BackupFreshness.Look.tooEarly), (2, .tooEarly),
            (4, .stale(item: missing.item, newestKept: nil)),
        ] {
            await ScheduledRunSignals.notifyStaleBackups(
                profiles: [workspaceName], stateRoot: cards,
                now: start.addingTimeInterval(hours * 3600)
            ) { _, _ in look }
            XCTAssertEqual(WebhookCapture.posted.count, hours < 4 ? 0 : 1, "after \(hours) h")
        }
        let looked = await wake(4.5 / 24, finds: missing)
        XCTAssertFalse(looked, "that one was the day's look")
    }

    // MARK: - Once for each stale spell

    func testOneCardForAStaleSpellAndAnotherOnlyAfterANewerBackup() async {
        let old = start.addingTimeInterval(-20 * day)
        for days in [0, 0.01, 1, 2, 9] { await wake(days, finds: stale(newest: old)) }
        XCTAssertEqual(WebhookCapture.posted.count, 1)

        let newer = start.addingTimeInterval(10 * day)
        await wake(11, finds: nil)
        await wake(30, finds: stale(newest: newer))
        await wake(31, finds: stale(newest: newer))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    /// The card of a schedule whose time cannot be read says so and claims no missing backup. One
    /// is sent, also while another Mac's backups arrive; a schedule that works again ends it.
    func testAScheduleWhoseTimeCannotBeReadSendsOneCardOfItsOwn() async throws {
        var state = TickState()
        state.lastStarted = ["com.example.backup": start]
        let login = JamfCLIProfile(name: workspaceName, url: "", schedules: 1, status: .ok)
        /// What `days` after the first wake shows, with a backup of that day kept.
        func look(_ days: Double) throws -> BackupFreshness.Look {
            let folder = root.appendingPathComponent(
                "Jamf-Reports/\(workspaceName)/backups/day-\(days)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let made = ISO8601Time.string(start.addingTimeInterval(days * day))
            try #"{"label":"scheduled-x","created_at":"\#(made)","file_count":3}"#.write(
                to: folder.appendingPathComponent("manifest.json"), atomically: true,
                encoding: .utf8)
            let schedule = Schedule(
                name: "backup", profile: workspaceName, schedule: "3× weekly · Mon 08:00",
                cadence: "custom",
                mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true, launchAgentLabel: "com.example.backup")
            return BackupFreshness.check(
                profile: workspaceName, logins: .init([login]),
                now: start.addingTimeInterval(days * day),
                schedules: [schedule], tickState: state)
        }
        for days in [0.0, 1, 2] { await wake(days, sees: try look(days)) }
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("Backup schedule not running"), card)
        XCTAssertTrue(card.contains("Schedule time unreadable"), card)
        XCTAssertFalse(card.contains("No recent backup"), card)

        await wake(3, sees: .healthy(newestKept: start.addingTimeInterval(2.5 * day)))
        await wake(4, sees: try look(4))
        XCTAssertEqual(WebhookCapture.posted.count, 2)

        // Put right, but its first run kept nothing: the next thing to repair, and news. So is a
        // time that cannot be read after a card for a missing backup.
        await wake(5, finds: stale(newest: nil))
        await wake(6, finds: stale(newest: nil))
        XCTAssertEqual(WebhookCapture.posted.count, 3)
        await wake(7, sees: try look(7))
        XCTAssertEqual(WebhookCapture.posted.count, 4)
    }

    /// A time that reads again ends the unreadable spell also where no backup is judged: a
    /// monthly one, and one that has kept nothing and not run. A check that cannot read its inputs
    /// ends nothing, so a folder that comes and goes sends no new card.
    func testATimeThatReadsAgainEndsTheUnreadableSpellAndAFailedCheckDoesNot() async throws {
        let login = JamfCLIProfile(name: workspaceName, url: "", schedules: 1, status: .ok)
        let folder = root.appendingPathComponent("Jamf-Reports/\(workspaceName)")
        let parked = root.appendingPathComponent("parked")
        func look(_ time: String, _ days: Double) -> BackupFreshness.Look {
            BackupFreshness.check(
                profile: workspaceName, logins: .init([login]),
                now: start.addingTimeInterval(days * day),
                schedules: [Schedule(
                    name: "backup", profile: workspaceName, schedule: time, cadence: "custom",
                    mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                    enabled: true, launchAgentLabel: "com.example.backup")],
                tickState: TickState())
        }
        let unread = "3× weekly · Mon 08:00"

        await wake(0, sees: look(unread, 0))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        try FileManager.default.moveItem(at: folder, to: parked)
        let unseen = look(unread, 1)
        try FileManager.default.moveItem(at: parked, to: folder)
        if case .nothing = unseen {} else { XCTFail("\(unseen)") }
        await wake(1, sees: unseen)
        await wake(2, sees: look(unread, 2))
        XCTAssertEqual(WebhookCapture.posted.count, 1, "a day it could not look sends no new card")

        await wake(3, sees: look("1st 07:00", 3))
        await wake(4, sees: look(unread, 4))
        XCTAssertEqual(WebhookCapture.posted.count, 2, "after a monthly time")
        await wake(5, sees: look("Mon 08:00", 5))
        await wake(6, sees: look(unread, 6))
        XCTAssertEqual(WebhookCapture.posted.count, 3, "after one that has not run")
    }

    /// A time that reads again ends the unreadable spell, not the one of a missing backup.
    func testAReadableTimeDoesNotEndAMissingBackupSpell() async {
        await wake(0, finds: stale(newest: nil))
        await wake(1, sees: .readable)
        await wake(2, finds: stale(newest: nil))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// A missing backup is judged by the time, so the time reads again, whether or not that card
    /// goes out.
    func testAMissingBackupLookEndsTheUnreadableSpell() async {
        let item = AttentionItem(
            code: .backupTimeUnread, message: "The time cannot be read", firstSeen: start,
            lastSeen: start, count: 1, profile: workspaceName, runLog: nil)
        await wake(0, sees: .stale(item: item, newestKept: nil))
        WebhookCapture.respond(with: 500)
        await wake(1, finds: stale(newest: nil))
        WebhookCapture.respond(with: 200)
        let sent = WebhookCapture.posted.count
        await wake(2, sees: .stale(item: item, newestKept: nil))
        XCTAssertEqual(WebhookCapture.posted.count, sent + 1)
    }

    /// A backups folder that cannot be used has a card of its own too, one until it is put right.
    /// Another thing that keeps backups from being made is another card.
    func testABackupsFolderThatCannotBeUsedSendsOneCardOfItsOwn() async throws {
        func look(_ code: AttentionCode) -> BackupFreshness.Look {
            .stale(
                item: AttentionItem(
                    code: code, message: "said", firstSeen: start, lastSeen: start, count: 1,
                    profile: workspaceName), newestKept: nil)
        }
        WebhookCapture.respond(with: 500)
        await wake(-1, sees: look(.backupsFolderUnread))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        WebhookCapture.start()
        for days in [0.0, 1, 2] { await wake(days, sees: look(.backupsFolderUnread)) }
        XCTAssertEqual(WebhookCapture.posted.count, 1, "one that did not go is tried again")
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("Backups folder cannot be read"), card)
        XCTAssertTrue(card.contains("Backups folder unreadable"), card)
        XCTAssertFalse(card.contains("No recent backup"), card)
        await wake(3, sees: look(.backupTimeUnread))
        await wake(4, sees: look(.backupTimeUnread))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
        await wake(5, sees: look(.backupStale))
        XCTAssertEqual(WebhookCapture.posted.count, 3, "put right, and nothing is kept")
        await wake(6, sees: look(.backupsFolderUnread))
        await wake(7, sees: look(.backupStale))
        XCTAssertEqual(WebhookCapture.posted.count, 4, "the same missing backup, said already")
        for (days, sees) in [(8.0, look(.backupsFolderUnread)), (9, .healthy(newestKept: start)),
                             (10, look(.backupsFolderUnread)), (11, .readable),
                             (12, look(.backupsFolderUnread))] { await wake(days, sees: sees) }
        XCTAssertEqual(WebhookCapture.posted.count, 7, "put right in between, so said again")
        await wake(13, sees: .nothing)
        await wake(14, sees: look(.backupsFolderUnread))
        XCTAssertEqual(WebhookCapture.posted.count, 7, "a day it could not tell ends nothing")
        for (days, code) in [(15.0, AttentionCode.backupTimeUnread), (16, .backupsFolderUnread),
                             (17, .backupTimeUnread)] { await wake(days, sees: look(code)) }
        XCTAssertEqual(WebhookCapture.posted.count, 9, "the time was unread all along")
    }

    private func wake(_ days: Double, sees look: BackupFreshness.Look) async {
        await ScheduledRunSignals.notifyStaleBackups(
            profiles: [workspaceName], stateRoot: cards,
            now: start.addingTimeInterval(days * day)) { _, _ in look }
    }

    /// A newer backup ends the spell also when it is gone by the next card: the workspace is back
    /// to the backup a card was sent for, or to none, and nobody has been told of that.
    func testANewerBackupThatIsDeletedLaterLeavesANewSpell() async {
        for old in [start.addingTimeInterval(-20 * day), nil] {
            WebhookCapture.start()
            try? FileManager.default.removeItem(at: cards)
            await wake(0, finds: stale(newest: old))
            XCTAssertEqual(WebhookCapture.posted.count, 1)
            await wake(1, sees: .healthy(newestKept: start))
            await wake(2, finds: stale(newest: old))
            await wake(3, finds: stale(newest: old))
            XCTAssertEqual(WebhookCapture.posted.count, 2, "\(String(describing: old))")
        }
        // The backup the card was sent for reads healthy under a schedule that runs less often:
        // that is no newer backup.
        WebhookCapture.start()
        let old = start.addingTimeInterval(-40 * day)
        try? FileManager.default.removeItem(at: cards)
        await wake(0, finds: stale(newest: old))
        await wake(1, sees: .healthy(newestKept: old))
        await wake(2, finds: stale(newest: old))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// The mark says a card was sent only after it was: here nothing can be written from the moment
    /// the webhook is asked, and it refuses the card.
    func testACardThatDidNotGoIsTriedAgainWhenTheMarkCannotBeWrittenAfterIt() async throws {
        let folder = mark.deletingLastPathComponent().path
        addTeardownBlock { chmod(folder, 0o700) }
        WebhookCapture.respond(with: 500)
        WebhookCapture.onRequest { chmod(folder, 0o500) }
        await wake(0, finds: stale(newest: start))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        try XCTSkipIf(FileManager.default.isWritableFile(atPath: folder), "root writes anyway")
        WebhookCapture.onRequest {}
        chmod(folder, 0o700)
        WebhookCapture.respond(with: 200)
        await wake(1, finds: stale(newest: start))
        await wake(2, finds: stale(newest: start))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    /// The price of never losing a card: one that went and could not be written down goes again.
    func testACardThatWentAndCouldNotBeWrittenDownGoesOnceMore() async throws {
        let folder = mark.deletingLastPathComponent().path
        addTeardownBlock { chmod(folder, 0o700) }
        WebhookCapture.onRequest { chmod(folder, 0o500) }
        await wake(0, finds: stale(newest: start))
        try XCTSkipIf(FileManager.default.isWritableFile(atPath: folder), "root writes anyway")
        WebhookCapture.onRequest {}
        chmod(folder, 0o700)
        for days in [0.01, 1, 2, 3] { await wake(days, finds: stale(newest: start)) }
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    /// Nothing but a newer backup ends the spell: a look that found nothing to say (an unreadable
    /// config.yaml, a schedule turned off and on), and a backup deleted since.
    func testOnlyANewerBackupEndsTheSpell() async {
        let old = start.addingTimeInterval(-20 * day)
        await wake(0, finds: stale(newest: old))
        await wake(1, finds: nil)
        await wake(2, finds: stale(newest: old))
        await wake(3, finds: stale(newest: old.addingTimeInterval(-7 * day)))
        await wake(4, finds: stale(newest: nil))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    func testAWorkspaceThatNeverKeptOneIsSaidOnce() async {
        for days in [0.0, 1, 2] { await wake(days, finds: stale(newest: nil)) }
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        await wake(3, finds: stale(newest: start))
        XCTAssertEqual(WebhookCapture.posted.count, 2, "one was kept since, and it went stale")
    }

    /// The backups folder can be on a share, and the background item wakes every five minutes.
    func testAWorkspaceIsLookedAtOnceADay() async {
        let looks = [
            await wake(0, finds: nil), await wake(0.01, finds: nil), await wake(1, finds: nil),
        ]
        XCTAssertEqual(looks, [true, false, true])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// A webhook that refuses the card, or takes it and answers too late, is tried once a day and
    /// not at every wake.
    func testACardThatWasNotDeliveredIsTriedAgainTheNextDay() async {
        WebhookCapture.respond(with: 500)
        await wake(0, finds: stale(newest: start))
        let again = await wake(0.01, finds: stale(newest: start))
        XCTAssertFalse(again)
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        WebhookCapture.respond(with: 200)
        await wake(1, finds: stale(newest: start))
        await wake(2, finds: stale(newest: start))
        XCTAssertEqual(WebhookCapture.posted.count, 2, "delivered, so the spell is said")
    }

    /// A card whose names cannot all be hidden still says a backup is missing, and says why it
    /// carries no detail. The screen reads the item itself, which is not redacted.
    func testACardThatCannotHideNamesSaysWhyItHoldsTheDetail() async throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let workspaces = try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
            .deletingLastPathComponent().path
        // Without a record of what this Mac accepted the card is the short one (the test below).
        let shown = try XCTUnwrap(SharedConfigPin.previewTreatAsShared(profile: workspaceName))
        try SharedConfigPin.treatAsShared(profile: workspaceName, shown: shown)
        // Readable by path and not listable: the workspace names in it cannot be hidden.
        chmod(workspaces, 0o300)
        defer { chmod(workspaces, 0o700) }

        await wake(0, finds: stale(newest: nil, "peerteam has no backup"))

        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("Backup missing"), card)
        XCTAssertTrue(card.contains("names in the error could not be hidden"), card)
        XCTAssertFalse(card.contains("peerteam"), card)
    }

    /// A webhook this Mac has not confirmed gets no card, and the log says so once a day. The
    /// card is not counted as sent, so it goes out once the webhook is confirmed.
    func testAHeldWebhookIsSaidInTheLogAndTheCardFollowsTheConfirm() async throws {
        let shown = try XCTUnwrap(SharedConfigPin.previewTreatAsShared(profile: workspaceName))
        try SharedConfigPin.treatAsShared(profile: workspaceName, shown: shown)
        let url = try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
            .appendingPathComponent("config.yaml")
        try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\"\n", with: "/other\"\n")
            .write(to: url, atomically: true, encoding: .utf8)

        let log = root.appendingPathComponent("stderr.txt")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        fflush(stderr)
        let saved = dup(2)
        dup2(handle.fileDescriptor, 2)
        await wake(0, finds: stale(newest: nil))
        await wake(0.1, finds: stale(newest: nil))
        await wake(1, finds: nil)
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
        let said = "[warn] no card about a missing backup is sent for '\(workspaceName)'"
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: said).count - 1, 1, text)

        try SharedConfigPin.confirm(profile: workspaceName, keys: [.notifyURL])
        await wake(2, finds: stale(newest: nil))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    /// With no record and a folder that cannot be listed, the short card says a backup is missing.
    func testAMissingBackupIsToldWhileTheFolderCannotBeListed() async throws {
        try XCTSkipIf(getuid() == 0, "root lists any folder")
        let workspaces = try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
            .deletingLastPathComponent().path
        chmod(workspaces, 0o300)
        await wake(0, finds: stale(newest: nil, "peerteam has no backup"))
        chmod(workspaces, 0o700)
        await wake(1, finds: stale(newest: nil, "peerteam has no backup"))
        XCTAssertEqual(WebhookCapture.posted.count, 1, "said once")
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("Backup missing"), card)
        XCTAssertFalse(card.contains("peerteam"), card)
    }

    /// A card sent while this Mac's clock ran a year ahead does not mute the next year's.
    func testAMarkFromAClockThatRanAheadDoesNotMuteLaterCards() async {
        await wake(400, finds: stale(newest: start.addingTimeInterval(365 * day)))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        await wake(1, finds: stale(newest: start))
        await wake(2, finds: stale(newest: start))
        XCTAssertEqual(WebhookCapture.posted.count, 2)
    }

    /// A look while the clock is set back finds nothing and does not forget the card already sent.
    func testAClockSetBackForADayDoesNotSendTheSameSpellAgain() async {
        await wake(0, finds: stale(newest: start))
        await wake(-100, finds: nil)
        await wake(1, finds: stale(newest: start))
        XCTAssertEqual(WebhookCapture.posted.count, 1)
    }

    // MARK: - The mark

    func testAMarkThatCannotBeReadSendsNothing() async throws {
        try FileManager.default.createDirectory(
            at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["", "junk", "2026-13-40 5", "2026-12-23", "2026-12-23 five"] {
            try text.write(to: mark, atomically: true, encoding: .utf8)
            let looked = await wake(0, finds: stale(newest: start))
            XCTAssertFalse(looked, text)
        }
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    func testAMarkThatCannotBeWrittenSendsNothing() async throws {
        let folder = mark.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        chmod(folder.path, 0o500)
        try XCTSkipIf(FileManager.default.isWritableFile(atPath: folder.path), "root writes anyway")
        await wake(0, finds: stale(newest: start))
        await wake(0.01, finds: stale(newest: start))
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    func testTheMarkReadsBackAsWritten() {
        for sent in [nil, 0, 1_800_000_000] {
            for standing: Set<StaleBackupMark.Standing> in [
                [], [.timeUnread], [.folderUnread], [.timeUnread, .folderUnread],
            ] {
                let mark = StaleBackupMark(
                    lookedOn: "2026-12-23", sentFor: sent, standing: standing)
                XCTAssertEqual(StaleBackupMark(text: mark.text), mark)
            }
        }
        XCTAssertEqual(
            StaleBackupMark(text: "2026-12-23 5"),
            StaleBackupMark(lookedOn: "2026-12-23", sentFor: 5), "as an earlier build wrote it")
        for bad in ["", "2026-12-23", "today 5", "2026-12-23 soon", "2026-12-23 5 other",
                    "2026-12-23 5 ", "2026-12-23 - time other"] {
            XCTAssertNil(StaleBackupMark(text: bad), bad)
        }
    }

    // MARK: - Whether and what it sends

    func testNothingIsLookedAtWithWebhooksOffOrTheWorkspaceExcluded() async throws {
        let excluded = await wake(0, finds: stale(newest: nil), excluding: [workspaceName])
        try write(enabled: false)
        let off = await wake(0, finds: stale(newest: nil))
        XCTAssertEqual([excluded, off], [false, false])
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// A shared workspace's webhook this Mac has not confirmed carries no card, this one included.
    /// It is looked at all the same: the log says that no card goes out.
    func testAWebhookThisMacHasNotConfirmedGetsNoCard() async throws {
        try write(extra: "shared_workspace:\n  enabled: true")
        _ = SharedConfigPin.check(profile: workspaceName, origin: .unattended)
        let looked = await wake(0, finds: stale(newest: nil))
        XCTAssertTrue(looked)
        XCTAssertTrue(WebhookCapture.posted.isEmpty)
    }

    /// The sentence goes through the failure card's redaction and its detail setting.
    func testTheCardIsRedactedAsTheFailureCardIs() async throws {
        await wake(0, finds: stale(newest: nil, "none kept at https://jamf.example.com:8443/x"))
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertTrue(card.contains("Backup missing"), card)
        XCTAssertFalse(card.contains("jamf.example.com"), card)
    }

    func testMinimalDetailLeavesTheSentenceOut() async throws {
        try write(detail: "minimal")
        await wake(0, finds: stale(newest: nil))
        let card = try XCTUnwrap(WebhookCapture.posted.first)
        XCTAssertFalse(card.contains("20 days old"), card)
        XCTAssertTrue(card.contains("Backup missing"), card)
    }

    // MARK: - What a look may do

    /// The real look over a stale workspace on shared storage, the longest way through: it reads
    /// files and never asks for an executable, so it starts no jamf-cli and no collect.
    func testALookAsksForNoExecutable() throws {
        try write(extra: """
            shared_workspace:
              enabled: true
            profiles:
              jamf_pro: \(workspaceName)
            """)
        let kept = try XCTUnwrap(ProfileService.workspaceURL(for: workspaceName))
            .appendingPathComponent("backups/old", isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: start.addingTimeInterval(-30 * day))
        try #"{"label":"scheduled-x","created_at":"\#(stamp)","file_count":3}"#.write(
            to: kept.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        let schedule = Schedule(
            name: "backup", profile: workspaceName, schedule: "Mon 07:00", cadence: "custom",
            mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: "com.example.backup")
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let found = ExecutableLocator.$asked.withValue({ name in
            asked.withLock { $0.append(name) }
        }) {
            _ = ExecutableLocator.locate("control")
            return BackupFreshness.check(
                profile: workspaceName, logins: .init([]), now: start, schedules: [schedule],
                tickState: TickState())
        }
        XCTAssertNotNil(found.item)
        XCTAssertEqual(asked.withLock { $0 }, ["control"], "the watch works, and saw nothing else")
    }
}
