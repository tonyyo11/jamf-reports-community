import XCTest
import os
@testable import JamfReports

/// The Jamf Pro half of a backup as an informed choice on synced storage
/// (`backup.pro_on_synced_storage`): the plan, the grace runs, the skip's honesty chain, the
/// manifest, retention and the config key. A shell script stands in for jamf-cli, under a name
/// that is not `jamf-cli` (`CLIBridge.codesignGate` keys on that filename).
@MainActor
final class ProBackupTests: XCTestCase {
    private let shared = "shared_workspace:\n  enabled: true\n"
    private let optIn = "backup:\n  pro_on_synced_storage: true\n"
    private let protectConfig = "protect:\n  enabled: true\n  profile: \"protect-login\"\n"

    // MARK: - Plan

    func test_plan_localStorageIsAsBeforeWhateverTheKeySays() {
        for setting in [ProBackup.Setting.notChosen, .allowed, .declined, .awaitingConfirmation] {
            XCTAssertEqual(
                ProBackup.plan(setting: setting, place: nil,
                               hasScheduledHistory: { true }, graceRunsUsed: { 3 }),
                .run)
        }
    }

    func test_plan_optInRunsAndNoRunsOnSyncedStorage() {
        XCTAssertEqual(
            ProBackup.plan(setting: .allowed, place: "on OneDrive",
                           hasScheduledHistory: { false }, graceRunsUsed: { 3 }),
            .runOnSyncedStorage(place: "on OneDrive"))
        guard case .skip(let reason, let kind) = ProBackup.plan(
            setting: .declined, place: "on OneDrive",
            hasScheduledHistory: { true }, graceRunsUsed: { 0 })
        else { return XCTFail("false is a no, whatever the history") }
        XCTAssertEqual(kind, .declined)
        XCTAssertFalse(kind.makesRunPartial, "the operator's no is a decision, not a gap")
        XCTAssertTrue(reason.contains("on OneDrive"), reason)
        XCTAssertTrue(reason.contains("backup.pro_on_synced_storage"), reason)
        XCTAssertTrue(reason.contains("storage policy"), reason)
    }

    func test_plan_absentKeyAsksAndGivesGraceOnlyToAWorkspaceWithHistory() {
        XCTAssertEqual(
            ProBackup.plan(setting: .notChosen, place: "on OneDrive",
                           hasScheduledHistory: { true }, graceRunsUsed: { 0 }),
            .runWhileAsking(place: "on OneDrive", runsLeft: 3))
        XCTAssertEqual(
            ProBackup.plan(setting: .notChosen, place: "on OneDrive",
                           hasScheduledHistory: { true }, graceRunsUsed: { 2 }),
            .runWhileAsking(place: "on OneDrive", runsLeft: 1))
        for (history, used) in [(true, 3), (false, 0)] {
            guard case .skip(_, let kind) = ProBackup.plan(
                setting: .notChosen, place: "on OneDrive",
                hasScheduledHistory: { history }, graceRunsUsed: { used })
            else { return XCTFail("history \(history), used \(used)") }
            XCTAssertEqual(kind, .asking)
            XCTAssertTrue(kind.makesRunPartial)
        }
    }

    func test_plan_aTrueWaitingForConfirmationHasItsOwnReasonAndStaysPartial() {
        guard case .skip(let reason, let kind) = ProBackup.plan(
            setting: .awaitingConfirmation, place: "on OneDrive",
            hasScheduledHistory: { true }, graceRunsUsed: { 0 })
        else { return XCTFail("a drifted true must not run") }
        XCTAssertEqual(kind, .awaitingConfirmation)
        XCTAssertTrue(kind.makesRunPartial, "the operator wants Jamf Pro backed up")
        XCTAssertTrue(reason.contains("waiting for confirmation on this Mac (Config Doctor)"),
                      reason)
    }

    func test_plan_anUndecodableConfigSkipsOnSyncedStorageAndNeverStartsTheGrace() {
        var read = 0
        guard case .skip(let reason, let kind) = ProBackup.plan(
            setting: .notChosen, place: "on OneDrive", decodeFailure: "thresholds: wrong type",
            hasScheduledHistory: { read += 1; return true }, graceRunsUsed: { read += 1; return 0 })
        else { return XCTFail("unknown must not back up") }
        XCTAssertEqual(kind, .unreadable, "an unreadable choice is not a decision")
        XCTAssertTrue(kind.makesRunPartial)
        XCTAssertTrue(reason.contains("config.yaml could not be read"), reason)
        XCTAssertFalse(reason.contains("thresholds: wrong type"),
                       "the error text goes in the log line, not the reason")
        XCTAssertEqual(read, 0)
        XCTAssertEqual(
            ProBackup.plan(setting: .notChosen, place: nil, decodeFailure: "x",
                           hasScheduledHistory: { true }, graceRunsUsed: { 0 }),
            .run, "local storage never depends on config.yaml")
    }

    func test_plan_aNewWorkspaceNeverReadsTheGraceCount() {
        var read = 0
        _ = ProBackup.plan(setting: .allowed, place: "on OneDrive",
                           hasScheduledHistory: { read += 1; return true },
                           graceRunsUsed: { read += 1; return 0 })
        _ = ProBackup.plan(setting: .notChosen, place: nil,
                           hasScheduledHistory: { read += 1; return true },
                           graceRunsUsed: { read += 1; return 0 })
        XCTAssertEqual(read, 0)
    }

    // MARK: - Grace count

    func test_graceCountsPerProfileInTheGivenFolderAndFailsTowardSkipping() throws {
        let support = try tempDir()
        XCTAssertEqual(ProBackupGrace.used(profile: "a", appSupport: support), 0)
        try ProBackupGrace.record(profile: "a", appSupport: support)
        try ProBackupGrace.record(profile: "a", appSupport: support)
        XCTAssertEqual(ProBackupGrace.used(profile: "a", appSupport: support), 2)
        XCTAssertEqual(ProBackupGrace.used(profile: "b", appSupport: support), 0)
        let mode = try FileManager.default.attributesOfItem(
            atPath: try XCTUnwrap(ProBackupGrace.url(profile: "a", appSupport: support)).path
        )[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)

        try "not json".write(
            to: try XCTUnwrap(ProBackupGrace.url(profile: "b", appSupport: support)),
            atomically: true, encoding: .utf8)
        XCTAssertEqual(ProBackupGrace.used(profile: "b", appSupport: support),
                       BackupMaintenance.graceRunsBeforeAsking,
                       "an unreadable count reads as used up")

        ProBackupGrace.exhaust(profile: "c", appSupport: support)
        XCTAssertEqual(ProBackupGrace.used(profile: "c", appSupport: support),
                       BackupMaintenance.graceRunsBeforeAsking)
    }

    func test_giveBack_takesBackOnlyTheRunCountedLast() throws {
        let support = try tempDir()
        let all = BackupMaintenance.graceRunsBeforeAsking
        func used() -> Int { ProBackupGrace.used(profile: "a", appSupport: support) }
        @discardableResult func count() throws -> String {
            try ProBackupGrace.record(profile: "a", appSupport: support)
        }
        func giveBack(_ run: String) throws -> Bool {
            try ProBackupGrace.giveBack(run, profile: "a", appSupport: support)
        }
        let first = try count()
        let second = try count()
        XCTAssertFalse(try giveBack(first), "another run counted since")
        XCTAssertEqual(used(), 2)
        XCTAssertTrue(try giveBack(second))
        XCTAssertFalse(try giveBack(second), "once only")
        XCTAssertFalse(try giveBack(first), "nor the run before it")
        XCTAssertEqual(used(), 1)

        let url = try XCTUnwrap(ProBackupGrace.url(profile: "a", appSupport: support))
        let lost = try count()
        for text in ["not json", "{}", "{\"runs\": -1, \"run\": \"\(lost)\"}"] {
            try text.write(to: url, atomically: true, encoding: .utf8)
            XCTAssertFalse(try giveBack(lost), text)
            XCTAssertEqual(used(), all, text)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text, "left as it is")
        }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(
            at: url, withDestinationURL: support.appendingPathComponent("gone.json"))
        XCTAssertEqual(used(), all, "a link to nothing cannot be read either")
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(try giveBack(lost), "no record")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        for _ in 1..<all { try count() }
        let last = try count()
        XCTAssertEqual(used(), all)
        ProBackupGrace.exhaust(profile: "a", appSupport: support)
        XCTAssertFalse(try giveBack(last), "a choice closed the count")
        XCTAssertEqual(used(), all)
    }

    /// 2.12.0 wrote only the count, and reads only the count.
    func test_graceRecord_readsTheSameHereAndIn2_12() throws {
        let support = try tempDir()
        let url = try XCTUnwrap(ProBackupGrace.url(profile: "a", appSupport: support))
        func countInTheFile() throws -> Int? {
            try (JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?[
                "runs"] as? Int
        }
        try #"{"runs":2}"#.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(ProBackupGrace.used(profile: "a", appSupport: support), 2)
        XCTAssertFalse(try ProBackupGrace.giveBack("", profile: "a", appSupport: support))
        XCTAssertEqual(try countInTheFile(), 2)

        let run = try ProBackupGrace.record(profile: "a", appSupport: support)
        XCTAssertEqual(try countInTheFile(), 3)
        XCTAssertTrue(try ProBackupGrace.giveBack(run, profile: "a", appSupport: support))
        XCTAssertEqual(try countInTheFile(), 2)
        ProBackupGrace.exhaust(profile: "a", appSupport: support)
        XCTAssertEqual(try countInTheFile(), BackupMaintenance.graceRunsBeforeAsking)
    }

    /// A run that was killed keeps its count, and the next run's name takes the place of its own.
    func test_graceRecord_holdsOneNameHoweverManyRunsNeverFinish() throws {
        let support = try tempDir()
        let url = try XCTUnwrap(ProBackupGrace.url(profile: "a", appSupport: support))
        var killed: [String] = []
        for count in 1...BackupMaintenance.graceRunsBeforeAsking {
            killed.append(try ProBackupGrace.record(profile: "a", appSupport: support))
            XCTAssertEqual(ProBackupGrace.used(profile: "a", appSupport: support), count)
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(killed.filter(text.contains), killed.suffix(1), text)
        }
    }

    // MARK: - backup()

    /// A `pro backup` that could not read its stored sign-in says the keychain is locked, not
    /// that the network failed.
    func test_backup_namesALockedKeychain() async throws {
        let ctx = try makeContext(
            config: nil, proError: "Error: reading keychain item jamf-cli/x: exit status 36")

        let run = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(run.exit, 1)
        XCTAssertTrue(
            run.lines.contains { $0.hasPrefix("[error] Backup") && $0.contains("keychain") },
            "\(run.lines)")
        let recorded = try await CLIBridge().backupRun(
            profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub) { _ in }
        XCTAssertEqual(recorded.cause, .keychainLocked, "what the run record is given")
    }

    func test_backup_localStorageNeedsNoKey() async throws {
        let ctx = try makeContext(config: nil)
        let run = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(run.exit, 0)
        XCTAssertEqual(try ctx.calls().count, 1)
        XCTAssertFalse(run.lines.contains { $0.contains("Jamf Pro not backed up") })
        let products = try ctx.manifest(of: try ctx.onlyBackup())["products"] as? [String: Any]
        XCTAssertEqual(products.map { Array($0.keys) }, ["pro"], "Jamf Pro's result alone")
        XCTAssertEqual(run.changes[.proBackupChoiceNeeded], .cleared)
    }

    func test_backup_newWorkspaceOnSyncedStorageAsksBeforeTheFirstBackup() async throws {
        let ctx = try makeContext(config: shared)
        let run = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(run.exit, 0, "a skip is not a failure")
        XCTAssertEqual(try ctx.calls().count, 0, "pro backup must not run")
        let warns = run.lines.filter { $0.hasPrefix("[warn] Jamf Pro not backed up") }
        XCTAssertEqual(warns.count, 1, "\(run.lines)")
        XCTAssertTrue(warns[0].contains("in a shared workspace"), warns[0])
        XCTAssertTrue(warns[0].contains("backup.pro_on_synced_storage"), warns[0])
        XCTAssertEqual(run.lines.filter { $0.hasPrefix("[partial]") }.count, 1, "\(run.lines)")
        XCTAssertFalse(run.lines.contains { $0.hasPrefix("[error]") }, "\(run.lines)")

        try assertNoBackupFolder(ctx, run)
        guard case .raised(let message)? = run.changes[.proBackupChoiceNeeded]
        else { return XCTFail("\(run.changes)") }
        XCTAssertTrue(message.contains("need a choice"), message)
    }

    func test_backup_theSkippedRunReadsAsPartialAndNeverRetries() async throws {
        let ctx = try makeContext(config: shared)
        let run = try await backup(ctx, label: "scheduled-t")
        let watcher = CollectHonestyWatcher()
        run.lines.forEach(watcher.observe)
        XCTAssertTrue(watcher.incomplete)
        let schedule = Schedule(
            name: "backup", profile: ctx.profile, schedule: "Mon 07:00", cadence: "custom",
            mode: .backup, next: "—", last: "—", lastStatus: .partial, artifacts: [],
            enabled: true, launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.x.backup")
        var state = TickState()
        let fire = Date(timeIntervalSince1970: 1_788_000_000)
        state.lastStarted[schedule.launchAgentLabel!] = fire
        for hours in [1.0, 3.0, 9.0] {
            XCTAssertTrue(TickScheduler.due(
                schedules: [schedule], state: state, runNowLabels: [],
                now: fire.addingTimeInterval(hours * 3600)).isEmpty, "retry after \(hours) h")
        }
    }

    func test_backup_existingScheduledWorkspaceKeepsBackingUpForThreeRunsThenSkips() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")

        for left in [3, 2, 1] {
            let run = try await backup(ctx, label: "scheduled-t")
            XCTAssertEqual(run.exit, 0)
            let warn = try XCTUnwrap(run.lines.first { $0.contains("need a choice") })
            XCTAssertTrue(warn.hasPrefix("[warn]"), warn)
            // The run that uses the last turn says what comes next, not "0 more backups run first".
            XCTAssertTrue(warn.hasSuffix(
                ["; Jamf Pro backups are stopped until it is made",
                 "; 1 more backup runs first (scheduled or by command)",
                 "; 2 more backups run first (scheduled or by command)"][left - 1]), warn)
            XCTAssertFalse(run.lines.contains { $0.hasPrefix("[partial]") },
                           "grace runs back up fully: \(run.lines)")
            guard case .raised? = run.changes[.proBackupChoiceNeeded]
            else { return XCTFail("attention while asking: \(run.changes)") }
        }
        XCTAssertEqual(try ctx.calls().count, 3)

        let fourth = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 3, "the fourth scheduled run skips")
        XCTAssertTrue(fourth.lines.contains { $0.hasPrefix("[warn] Jamf Pro not backed up") })
        XCTAssertTrue(fourth.lines.contains { $0.hasPrefix("[partial]") })
        let folders = try backupFolders(ctx)
        XCTAssertEqual(folders.count, 4, "the history folder and the three grace runs: \(folders)")
    }

    /// While nobody has chosen, a run that puts nothing on the shared storage uses none of the few
    /// runs left: one refused for room, and one that ends with no file written. One that wrote a
    /// file used its turn, kept or not, since another Mac's sync may have taken it.
    func test_backup_onlyARunThatWroteToTheStorageUsesAGraceRun() async throws {
        let all = BackupMaintenance.graceRunsBeforeAsking
        func asks(_ left: Int, _ changes: [AttentionCode: AttentionChange], _ why: String) {
            guard case .raised(let message)? = changes[.proBackupChoiceNeeded]
            else { return XCTFail("\(why): \(changes)") }
            XCTAssertTrue(message.contains("; \(left) more backup"), "\(why): \(message)")
            XCTAssertLessThanOrEqual(message.count, AttentionItem.maxMessageLength, "cut short")
        }
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        for _ in 0...all {
            let log = AttentionLog(profile: ctx.profile, usesAppRecord: false)
            do {
                _ = try await AttentionLog.$current.withValue(log) {
                    try await CLIBridge().backupRun(
                        profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub,
                        freeSpace: { _ in 1_000 }) { _ in }
                }
                XCTFail("the backup ran")
            } catch {
                guard case .notEnoughSpace? = error as? CLIBridgeError
                else { return XCTFail("\(error)") }
            }
            asks(all, log.changes, "refused for room")
        }
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 0)
        XCTAssertEqual(try ctx.calls().count, 0)
        let kept = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(kept.exit, 0)
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 1)

        for wrote in [false, true] {
            let failing = try makeContext(
                config: shared, proError: "connection refused", writesBeforeProError: wrote)
            try addHistory(failing, "20260101T010101")
            let failed = try await backup(failing, label: "scheduled-t")
            XCTAssertNotEqual(failed.exit, 0)
            XCTAssertEqual(ProBackupGrace.used(profile: failing.profile), wrote ? 1 : 0)
            asks(wrote ? all - 1 : all, failed.changes, "wrote a file: \(wrote)")
            XCTAssertEqual(
                failed.lines.contains { $0.contains("does not count") }, !wrote, "\(failed.lines)")
        }
    }

    func testNoRunLeftSaysThatBackupsAreStopped() {
        for left in [nil, 0, -1] as [Int?] {
            XCTAssertEqual(
                ProBackup.choiceNeededMessage(place: "p", runsLeft: left),
                "Jamf Pro backups on this workspace (p) need a choice in Backups; "
                    + "Jamf Pro backups are stopped until it is made")
        }
    }

    /// A run stopped part way has used its turn: jamf-cli had already written into the shared
    /// folder. The time limit stops it here, as a quit or a lost lock would.
    func test_backup_aRunStoppedAfterItWroteAFileUsesItsGraceRun() async throws {
        let ctx = try makeContext(
            config: shared, proError: "stopped", writesBeforeProError: true, hangs: true)
        try addHistory(ctx, "20260101T010101")
        let ran = try await CLIBridge().backupRun(
            profile: ctx.profile, label: "scheduled-t", timeout: 5, _testExecutable: ctx.stub
        ) { _ in }
        XCTAssertEqual(ran.exit, CLIBridge.exitCodeTimedOut)
        XCTAssertNil(ran.folder)
        XCTAssertEqual(try ctx.calls().count, 1)
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 1)
    }

    /// The count changed under a run that wrote nothing: its turn is not given back, whatever
    /// the count became.
    func test_backup_aRefundNeverChangesACountThatIsNoLongerThisRuns() async throws {
        let all = BackupMaintenance.graceRunsBeforeAsking
        let declined = shared + "backup:\n  pro_on_synced_storage: false\n"
        let cases: [(
            what: String, before: Int, after: Int, change: @Sendable (String, URL) -> Void
        )] = [
            ("unreadable", 0, all, { profile, _ in
                guard let url = ProBackupGrace.url(
                    profile: profile, appSupport: AppSupport.directory()) else { return }
                try? "not json".write(to: url, atomically: true, encoding: .utf8)
            }),
            ("another run", 0, 2, { profile, _ in
                _ = try? ProBackupGrace.record(profile: profile)
            }),
            ("a choice during the last run", all - 1, all, { profile, _ in
                ProBackupGrace.exhaust(profile: profile)
            }),
            ("a record that cannot be written", 0, 1, { profile, _ in
                guard let url = ProBackupGrace.url(
                    profile: profile, appSupport: AppSupport.directory()) else { return }
                try? FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
            }),
            ("another run, then a choice", 0, all, { profile, config in
                _ = try? ProBackupGrace.record(profile: profile)
                try? declined.write(to: config, atomically: true, encoding: .utf8)
            }),
        ]
        for (what, before, after, change) in cases {
            let ctx = try makeContext(config: shared)
            try addHistory(ctx, "20260101T010101")
            for _ in 0..<before { _ = try ProBackupGrace.record(profile: ctx.profile) }
            let profile = ctx.profile
            let config = ctx.workspace.appendingPathComponent("config.yaml")
            let record = try XCTUnwrap(
                ProBackupGrace.url(profile: profile, appSupport: AppSupport.directory()))
            defer {
                try? FileManager.default.setAttributes(
                    [.immutable: false], ofItemAtPath: record.path)
            }
            let lines = Lines()
            do {
                _ = try await CLIBridge().backupRun(
                    profile: profile, label: "scheduled-t", _testExecutable: ctx.stub,
                    freeSpace: { _ in
                        change(profile, config)
                        return 1_000
                    }) { lines.append($0) }
                XCTFail("\(what): the backup ran")
            } catch {
                guard case .notEnoughSpace? = error as? CLIBridgeError
                else { return XCTFail("\(what): \(error)") }
            }
            XCTAssertEqual(ProBackupGrace.used(profile: profile), after, what)
            XCTAssertTrue(lines.texts.contains { $0.contains("still counts") }, what)
            XCTAssertFalse(lines.texts.contains { $0.contains("does not count") }, what)
        }
    }

    /// A folder in the staging that cannot be listed may hold what the run wrote: its turn counts.
    func test_backup_aStagingFolderThatCannotBeListedKeepsTheRunsTurn() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        let backups = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
        let lines = Lines()
        do {
            _ = try await CLIBridge().backupRun(
                profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub,
                freeSpace: { _ in
                    let names = (try? FileManager.default.contentsOfDirectory(
                        atPath: backups.path)) ?? []
                    for name in names where name.hasPrefix(".tmp-") {
                        try? FileManager.default.createDirectory(
                            at: backups.appendingPathComponent("\(name)/closed"),
                            withIntermediateDirectories: false,
                            attributes: [.posixPermissions: 0o000])
                    }
                    return 1_000
                }) { lines.append($0) }
            XCTFail("the backup ran")
        } catch {
            guard case .notEnoughSpace? = error as? CLIBridgeError
            else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 1)
        XCTAssertFalse(lines.texts.contains { $0.contains("does not count") }, "\(lines.texts)")
        for name in try FileManager.default.contentsOfDirectory(atPath: backups.path)
        where name.hasPrefix(".tmp-") {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: backups.appendingPathComponent("\(name)/closed").path)
        }
    }

    /// A person chose while the run went on: giving its turn back must not open the question again.
    func test_backup_aChoiceMadeDuringARunThatWroteNothingEndsTheCount() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        let config = ctx.workspace.appendingPathComponent("config.yaml")
        let chosen = shared + "backup:\n  pro_on_synced_storage: false\n"
        let log = AttentionLog(profile: ctx.profile, usesAppRecord: false)
        do {
            _ = try await AttentionLog.$current.withValue(log) {
                try await CLIBridge().backupRun(
                    profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub,
                    freeSpace: { _ in
                        try? chosen.write(to: config, atomically: true, encoding: .utf8)
                        return 1_000
                    }) { _ in }
            }
            XCTFail("the backup ran")
        } catch {
            guard case .notEnoughSpace? = error as? CLIBridgeError
            else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(
            ProBackupGrace.used(profile: ctx.profile), BackupMaintenance.graceRunsBeforeAsking)
    }

    /// Back up now and Delete change which backups are kept, which is what the missing-backup item
    /// is read from.
    func testBackUpNowAndDeleteReadTheMissingBackupItemAgain() throws {
        let view = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/BackupsView.swift"),
            encoding: .utf8)
        for start in ["private func runBackup() {", "private func deleteBackup("] {
            let body = try XCTUnwrap(view.components(separatedBy: start).last?
                .components(separatedBy: "\n    }\n").first)
            XCTAssertTrue(body.contains("await reloadAfterChange()"), start)
            XCTAssertFalse(body.contains("await reload()"), start)
            if start.contains("runBackup") {
                XCTAssertTrue(body.contains("run.folder != nil"), "a partial backup is kept too")
            }
        }
        let shared = try XCTUnwrap(view.components(separatedBy: "func reloadAfterChange() async {")
            .last?.components(separatedBy: "\n    }\n").first)
        XCTAssertTrue(shared.contains("await workspace.refreshDataFreshness()"), shared)
    }

    /// What `backup` exits with on shared storage: 7 while nobody has chosen whether Jamf Pro may
    /// be kept there (at once for a new workspace, after the grace runs for one that was backed
    /// up before), 0 during the grace runs and once the answer is no.
    func test_backup_theExitCodeSaysWhetherAJamfProChoiceIsMissing() async throws {
        func exitCode(_ ctx: Context, keepsNothing: Bool) async throws -> Int32 {
            // No backups folder yet in a workspace that never made one.
            let kept = (try? backupFolders(ctx).count) ?? 0
            let run = try await backup(ctx, label: "scheduled-t")
            XCTAssertEqual(try backupFolders(ctx).count, keepsNothing ? kept : kept + 1)
            let watcher = CollectHonestyWatcher()
            run.lines.forEach(watcher.observe)
            return RunOutcome.backup(
                code: run.exit, keptNothing: keepsNothing, incomplete: watcher.incomplete
            ).exitCode(passthrough: run.exit)
        }
        let new = try makeContext(config: shared)
        let first = try await exitCode(new, keepsNothing: true)
        XCTAssertEqual(first, 7, "nothing was backed up here before")

        let backedUp = try makeContext(config: shared)
        try addHistory(backedUp, "20260101T010101")
        for run in 1...BackupMaintenance.graceRunsBeforeAsking {
            let code = try await exitCode(backedUp, keepsNothing: false)
            XCTAssertEqual(code, 0, "grace run \(run)")
        }
        let after = try await exitCode(backedUp, keepsNothing: true)
        XCTAssertEqual(after, 7, "the grace runs are used up")

        let declined = try makeContext(
            config: shared + "\nbackup:\n  pro_on_synced_storage: false\n")
        let no = try await exitCode(declined, keepsNothing: true)
        XCTAssertEqual(no, 0, "no is an answer")
    }

    func test_backup_aManualBackupDuringGraceDoesNotUseItUp() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        for label in [nil, "Scheduled-by hand"] { _ = try await backup(ctx, label: label) }
        XCTAssertEqual(try ctx.calls().count, 2)
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 0)
    }

    /// A peer can read this Mac's host ID and stamp a folder with it; it cannot write this Mac's
    /// own record of the schedule.
    func test_aFolderStampedWithThisMacsIDIsNoHistoryWithoutThisMacsRecord() throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        XCTAssertFalse(BackupMaintenance.hasScheduledJamfProBackup(
            profile: ctx.profile, backupRanHere: { _ in false }))
        try FileManager.default.removeItem(at: AppSupport.directory())
        XCTAssertFalse(BackupMaintenance.hasScheduledJamfProBackup(profile: ctx.profile))
    }

    /// Whether backups go on while nobody has chosen hangs on this: a schedule that leaves the
    /// workspace out, or is another one's, is no sign that this one relied on backups.
    func test_onlyAScheduleThatCoversTheWorkspaceIsItsHistory() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        let me = ctx.profile
        for (all, owner, leavingOut, enabled, counts) in [
            (false, me, [], true, true), (false, me, [], false, true),
            (false, "other-workspace", [], true, false),
            (true, me, [], true, true), (true, me, [], false, true),
            (true, me, ["other-workspace"], true, true), (true, me, [me], true, false),
        ] as [(Bool, String, [String], Bool, Bool)] {
            try recordBackupScheduleRanHere(
                ctx, of: owner, all: all, leavingOut: leavingOut, enabled: enabled)
            XCTAssertEqual(
                BackupMaintenance.hasScheduledJamfProBackup(profile: me), counts,
                "all \(all), of \(owner), without \(leavingOut), on \(enabled)")
        }

        let run = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "nothing goes to shared storage: \(run.lines)")
        XCTAssertEqual(ProBackupGrace.used(profile: me), 0)
    }

    /// Also the scopes only an older launchd file has.
    func testAScheduleCoversWhatItsScopeHolds() {
        func schedule(_ scope: MultiTarget.Scope?, leavingOut: [String]? = nil) -> Schedule {
            Schedule(
                name: "weekly", profile: "me", schedule: "Mon 07:00", cadence: "custom",
                mode: .backup, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true, launchAgentLabel: "x",
                multiTarget: scope.map { MultiTarget(scope: $0) }, excludedProfiles: leavingOut)
        }
        for (made, covers) in [
            (schedule(nil), true), (schedule(nil, leavingOut: ["me"]), true),
            (schedule(.all), true), (schedule(.all, leavingOut: ["me"]), false),
            (schedule(.list(["other", "me"])), true), (schedule(.list(["other"])), false),
            (schedule(.list(["me"]), leavingOut: ["me"]), false),
            (schedule(.filter("a group")), false),  // its members are not known here
            (schedule(.filter("a group"), leavingOut: ["me"]), false),
        ] as [(Schedule, Bool)] {
            XCTAssertEqual(made.covers("me"), covers, "\(made)")
            XCTAssertEqual(made.runs(for: "me"), covers, "\(made)")
            var off = made
            off.enabled = false
            XCTAssertEqual(off.covers("me"), covers, "turned off: \(made)")
            XCTAssertFalse(off.runs(for: "me"), "turned off: \(made)")
            var unlabelled = made
            unlabelled.launchAgentLabel = nil
            XCTAssertFalse(unlabelled.runs(for: "me"), "no label: \(made)")
        }
        XCTAssertEqual(schedule(nil).covers("other"), false)
    }

    /// A skipped backup schedule is stamped in `lastSucceeded`, which ends its retries; it leaves
    /// no folder with a Jamf Pro part, so it is still no history (D5).
    func test_aSkippedBackupScheduleOnRecordIsNoHistory() throws {
        let ctx = try makeContext(config: shared)
        XCTAssertFalse(BackupMaintenance.hasScheduledJamfProBackup(
            profile: ctx.profile, backupRanHere: { _ in true }))
        try addHistory(ctx, "20260101T010101", pro: "skipped")
        XCTAssertFalse(BackupMaintenance.hasScheduledJamfProBackup(
            profile: ctx.profile, backupRanHere: { _ in true }))
    }

    func test_aFailedBackupLaunchLeavesNoStagingFolder() async throws {
        let ctx = try makeContext(config: nil)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: ctx.stub.path)
        do {
            _ = try await backup(ctx, label: nil)
            XCTFail("a jamf-cli that cannot launch throws")
        } catch {}
        let backups = ctx.workspace.appendingPathComponent("backups")
        let left = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        XCTAssertEqual(left.filter { $0.hasPrefix(".tmp-") }, [])
    }

    func test_backup_aSkippedOrFailedEarlierBackupIsNotHistory() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101", pro: "skipped")
        try addHistory(ctx, "20260102T010101", pro: "failed")
        XCTAssertFalse(BackupMaintenance.hasScheduledJamfProBackup(profile: ctx.profile))
        let run = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "\(run.lines)")
    }

    func test_backup_optInWaitsForAConfirmOnThisMacThenRunsAndLogsIt() async throws {
        let ctx = try makeContext(config: shared + optIn)
        let first = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "an opt-in found at first sight is unconfirmed")
        let warn = try XCTUnwrap(first.lines.first { $0.hasPrefix("[warn] Jamf Pro not backed up") })
        XCTAssertTrue(warn.contains("waiting for confirmation on this Mac (Config Doctor)"), warn)
        XCTAssertTrue(first.lines.contains { $0.hasPrefix("[partial]") },
                      "the operator wants Jamf Pro backed up, so the gap shows")
        XCTAssertEqual(first.changes[.proBackupChoiceNeeded], .cleared,
                       "a written choice is not an open question")

        try SharedConfigPin.confirm(profile: ctx.profile, keys: [.proBackupOnSyncedStorage])
        let second = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(second.exit, 0)
        XCTAssertEqual(try ctx.calls().count, 1)
        let audit = second.lines.filter { $0.hasPrefix("[info] backing up Jamf Pro to synced") }
        XCTAssertEqual(audit.count, 1, "\(second.lines)")
        XCTAssertTrue(audit[0].contains("backup.pro_on_synced_storage allows it"), audit[0])
        XCTAssertFalse(second.lines.contains { $0.hasPrefix("[partial]") })
        let products = try ctx.manifest(of: try newestBackup(ctx))["products"] as? [String: Any]
        XCTAssertEqual(products.map { Array($0.keys) }, ["pro"], "Jamf Pro's result alone")
    }

    func test_backup_explicitFalseIsTheOperatorsDecisionNotAPartialRun() async throws {
        let ctx = try makeContext(config: shared + "backup:\n  pro_on_synced_storage: false\n")
        try addHistory(ctx, "20260101T010101")
        let run = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(run.exit, 0)
        XCTAssertEqual(try ctx.calls().count, 0, "nothing is sent after an explicit no")
        XCTAssertEqual(run.lines.filter { $0.hasPrefix("[warn] Jamf Pro not backed up") }.count, 1)
        XCTAssertFalse(run.lines.contains { $0.hasPrefix("[partial]") }, "\(run.lines)")
        let watcher = CollectHonestyWatcher()
        run.lines.forEach(watcher.observe)
        XCTAssertFalse(watcher.incomplete)
        XCTAssertTrue(run.lines.contains { $0.hasPrefix("[info] no backup written") },
                      "\(run.lines)")
        XCTAssertEqual(run.changes[.proBackupChoiceNeeded], .cleared)
        XCTAssertEqual(try backupFolders(ctx), ["20260101T010101"], "an explicit no writes none")
    }

    func test_backup_aNonBooleanIsAnExplicitNoNotAGrace() async throws {
        for typed in ["\"maybe\"", "no", "yes please", "1"] {
            let ctx = try makeContext(
                config: shared + "backup:\n  pro_on_synced_storage: \(typed)\n")
            try addHistory(ctx, "20260101T010101")
            let run = try await backup(ctx, label: "scheduled-t")
            XCTAssertEqual(try ctx.calls().count, 0, "\(typed): \(run.lines)")
            XCTAssertEqual(run.changes[.proBackupChoiceNeeded], .cleared, typed)
            XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile),
                           BackupMaintenance.graceRunsBeforeAsking, "\(typed) uses the grace up")
        }
    }

    func test_backup_aBackupBlockThatIsNotAMappingCostsThatBlockOnly() async throws {
        let ctx = try makeContext(config: shared + "backup: true\n")
        let config = try ConfigLoader.load(
            from: ctx.workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(config.backup?.proOnSyncedStorage, false)
        XCTAssertEqual(config.sharedWorkspace?.enabled, true, "the rest of the file still decodes")
        try addHistory(ctx, "20260101T010101")
        _ = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0)
    }

    func test_backup_anUndecodableConfigOnSyncedStorageSkipsAndStartsNoGrace() async throws {
        let ctx = try makeContext(config: shared)
        _ = SharedConfigPin.check(profile: ctx.profile)  // the pin says this workspace is shared
        try addHistory(ctx, "20260101T010101")
        try "thresholds: not-a-mapping\n".write(
            to: ctx.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)

        let run = try await backup(ctx, label: "scheduled-t", resolved: Self.resolvedAsPro)
        XCTAssertEqual(try ctx.calls().count, 0, "\(run.lines)")
        let warn = try XCTUnwrap(run.lines.first { $0.hasPrefix("[warn] Jamf Pro not backed up") })
        XCTAssertTrue(warn.contains("config.yaml could not be read"), warn)
        XCTAssertTrue(warn.contains("thresholds"), "the log line keeps the detail: \(warn)")
        XCTAssertEqual(try backupFolders(ctx), ["20260101T010101"], "no manifest to carry a reason")
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 0)
        guard case .raised(let message)? = run.changes[.proBackupChoiceNeeded]
        else { return XCTFail("\(run.changes)") }
        XCTAssertEqual(message, ProBackup.unreadableChoiceMessage)
    }

    /// With no pin, `shared_workspace.enabled: true` in a file that does not decode marks the
    /// share, and so does a file that marks nothing or says false: the app cannot read it, so
    /// the folder's sharing is unknown (`test_backup_aConfigTheAppCannotReadHolds...`).
    func test_backup_anUndecodableConfigMarkedSharedSkipsWithNoPin() async throws {
        let broken = "thresholds: not-a-mapping\n"
        for config in [shared + broken, broken, "shared_workspace:\n  enabled: false\n" + broken] {
            let ctx = try makeContext(config: config)
            let run = try await backup(ctx, label: "scheduled-t", resolved: Self.resolvedAsPro)
            XCTAssertEqual(try ctx.calls().count, 0, "\(run.lines)")
            let warn = try XCTUnwrap(
                run.lines.first { $0.hasPrefix("[warn] Jamf Pro not backed up") })
            XCTAssertTrue(warn.contains("config.yaml could not be read"), warn)
        }
    }

    func test_backup_aPeerWritingSharedFalseOrBreakingTheFileDoesNotMakeItLocal() async throws {
        let ctx = try makeContext(config: shared)
        _ = SharedConfigPin.check(profile: ctx.profile)
        try "shared_workspace:\n  enabled: false\n".write(
            to: ctx.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        _ = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "this Mac's pin says the workspace was shared")

        let local = try makeContext(config: "shared_workspace:\n  enabled: false\n")
        _ = try await backup(local, label: "scheduled-t")
        XCTAssertEqual(try local.calls().count, 1, "no pin, no shared signal: local as before")
    }

    func test_backup_anExplicitChoiceUsesUpTheGraceSoDeletingTheKeyBuysNothing() async throws {
        let ctx = try makeContext(config: shared + "backup:\n  pro_on_synced_storage: false\n")
        try addHistory(ctx, "20260101T010101")
        _ = try await backup(ctx, label: "scheduled-t")
        try shared.write(to: ctx.workspace.appendingPathComponent("config.yaml"),
                         atomically: true, encoding: .utf8)
        let run = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "\(run.lines)")
        XCTAssertTrue(run.lines.contains { $0.hasPrefix("[partial]") }, "absent asks again")
    }

    func test_backup_onlyThisMacsStampedBackupsAreHistory() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101", stamped: false)
        let planted = ctx.workspace.appendingPathComponent("backups/20260102T010101")
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try Data("some-other-mac".utf8).write(
            to: planted.appendingPathComponent(BackupMaintenance.ownerStampName))
        try JSONSerialization.data(withJSONObject: ["label": "scheduled-x", "file_count": 3])
            .write(to: planted.appendingPathComponent("manifest.json"))
        XCTAssertFalse(BackupMaintenance.hasScheduledJamfProBackup(profile: ctx.profile))

        let run = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "a planted folder buys no grace: \(run.lines)")

        try addHistory(ctx, "20260103T010101")
        XCTAssertTrue(BackupMaintenance.hasScheduledJamfProBackup(profile: ctx.profile))
    }

    /// A schedule list that cannot be read is not "no backup ever ran here": the workspace's
    /// earlier scheduled backups buy their grace runs only while the list reads. Jamf Pro is held
    /// back (the safe side: nothing goes to shared storage on a guess) and the line says why;
    /// once the list reads again the grace applies as before.
    func test_backup_anUnreadableScheduleListHoldsJamfProAndSaysWhy() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        let store = ScheduleStore().url
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: store.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: store.path)
        }

        let held = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(try ctx.calls().count, 0, "\(held.lines)")
        let warn = try XCTUnwrap(held.lines.first { $0.hasPrefix("[warn] Jamf Pro not backed up") })
        XCTAssertTrue(warn.contains("schedules.json could not be read"), warn)
        XCTAssertFalse(warn.contains(store.path), "no path")
        XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 0, "a held run uses no grace")

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.path)
        _ = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 1, "readable again: the earlier grace applies")
    }

    func test_plan_anUnreadableScheduleListNamesItOnlyWhereHistoryCouldHaveDecided() {
        func reason(used: Int, unreadable: Bool) -> String? {
            guard case .skip(let reason, .asking) = ProBackup.plan(
                setting: .notChosen, place: "on OneDrive", hasScheduledHistory: { false },
                scheduleListUnreadable: { unreadable }, graceRunsUsed: { used })
            else { return nil }
            return reason
        }
        let plain = ProBackup.syncedStorageReason(place: "on OneDrive")
        let named = reason(used: 0, unreadable: true)
        XCTAssertEqual(named?.hasPrefix("schedules.json could not be read"), true)
        XCTAssertEqual(named?.hasSuffix(plain), true)
        XCTAssertEqual(reason(used: 0, unreadable: false), plain)
        XCTAssertEqual(reason(used: 3, unreadable: true), plain, "no grace left: history is moot")
    }

    func test_backup_aGraceCountThatCannotBeSavedSkipsWithAFixedManifestReason() async throws {
        let ctx = try makeContext(config: shared)
        try addHistory(ctx, "20260101T010101")
        // A count file nothing can replace: it reads as zero runs, and the save fails.
        var count = try XCTUnwrap(
            ProBackupGrace.url(profile: ctx.profile, appSupport: AppSupport.directory()))
        try Data("{\"runs\": 0}".utf8).write(to: count)
        var immutable = URLResourceValues()
        immutable.isUserImmutable = true
        try count.setResourceValues(immutable)
        defer {
            immutable.isUserImmutable = false
            try? count.setResourceValues(immutable)
        }
        let run = try await backup(ctx, label: "scheduled-t")
        XCTAssertEqual(try ctx.calls().count, 0, "\(run.lines)")
        let warn = try XCTUnwrap(run.lines.first { $0.hasPrefix("[warn] Jamf Pro not backed up") })
        XCTAssertTrue(warn.contains("could not be saved on this Mac: "), warn)
        XCTAssertEqual(try backupFolders(ctx), ["20260101T010101"])
    }

    /// The manifest reason of a skipped Jamf Pro part, which only a run that kept Jamf Protect
    /// objects writes.
    func test_backup_aGraceCountThatCannotBeSavedLeavesAFixedManifestReason() async throws {
        let ctx = try protectContext()
        try addHistory(ctx, "20260101T010101")
        var count = try XCTUnwrap(
            ProBackupGrace.url(profile: ctx.profile, appSupport: AppSupport.directory()))
        try Data("{\"runs\": 0}".utf8).write(to: count)
        var immutable = URLResourceValues()
        immutable.isUserImmutable = true
        try count.setResourceValues(immutable)
        defer {
            immutable.isUserImmutable = false
            try? count.setResourceValues(immutable)
        }
        _ = try await backup(ctx, label: "scheduled-t")
        let reason = try XCTUnwrap(
            BackupProductResult.pro(inBackup: try newestBackup(ctx))?.reason)
        XCTAssertTrue(reason.hasSuffix("could not be saved on this Mac"), reason)
        XCTAssertFalse(reason.contains(":"), "the error text stays out of the manifest")
    }

    func test_backup_protectStillBacksUpWhenJamfProIsSkipped() async throws {
        let ctx = try protectContext()
        let run = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(run.exit, 0)
        let calls = try ctx.calls()
        XCTAssertEqual(calls.count, 1, "\(calls)")
        XCTAssertTrue(calls[0].contains("protect backup"), calls[0])
        let final = try ctx.onlyBackup()
        XCTAssertEqual(BackupProductResult.pro(inBackup: final)?.state, .skipped)
        XCTAssertEqual(BackupProductResult.protect(inBackup: final)?.state, .ok)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: final.appendingPathComponent("protect/plans/a.yaml").path))
        XCTAssertTrue(run.lines.contains { $0.hasPrefix("[warn] Jamf Pro not backed up") })
    }

    /// The Protect warning points at protect/_failures.yaml in the backup folder; a run that
    /// keeps no folder says the list went with the staging folder.
    func test_backup_aDiscardedFolderSaysItTookTheProtectFailureListWithIt() async throws {
        let ctx = try makeContext(
            config: shared + "protect:\n  enabled: true\n  profile: \"protect-login\"\n"
                + "  backup_on_synced_storage: true\n",
            protectFailuresOnly: true)
        _ = SharedConfigPin.check(profile: ctx.profile)
        try SharedConfigPin.confirm(profile: ctx.profile, keys: [.protectBackupOnSyncedStorage])
        let run = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(try backupFolders(ctx), [], "\(run.lines)")
        let notes = run.lines.filter { $0.contains("failure list") && $0.contains("discarded") }
        XCTAssertEqual(notes.count, 1, "\(run.lines)")
    }

    /// The run names the folder it finished, so housekeeping stamps that one and no other.
    func test_backupRun_namesTheFolderOnlyWhenOneWasWritten() async throws {
        let none = try makeContext(config: shared)
        let skipped = try await CLIBridge().backupRun(
            profile: none.profile, label: "scheduled-t", _testExecutable: none.stub) { _ in }
        XCTAssertEqual(skipped.exit, 0)
        XCTAssertNil(skipped.folder)
        XCTAssertEqual(try backupFolders(none), [])

        let kept = try protectContext()
        let run = try await CLIBridge().backupRun(
            profile: kept.profile, label: "scheduled-t", _testExecutable: kept.stub) { _ in }
        XCTAssertEqual(run.folder?.lastPathComponent, try kept.onlyBackup().lastPathComponent)
    }

    /// A run that keeps nothing because a part waits for an answer exits 0, so nothing else tells
    /// the webhook; the card names the part. A part the operator turned off is an answer, and a
    /// run that keeps a folder is told by its Partial line.
    func test_backupRun_saysWhichPartWasHeldBackWhenNothingWasKept() async throws {
        let asking = try makeContext(config: shared)
        let held = try await CLIBridge().backupRun(
            profile: asking.profile, label: "scheduled-t", _testExecutable: asking.stub) { _ in }
        let reason = try XCTUnwrap(held.missing?.reason)
        XCTAssertTrue(reason.hasPrefix("the backup kept nothing. Jamf Pro: "), reason)
        XCTAssertTrue(reason.contains("backup.pro_on_synced_storage"), reason)

        let local = try makeContext(config: nil)
        let kept = try await CLIBridge().backupRun(
            profile: local.profile, label: "scheduled-t", _testExecutable: local.stub) { _ in }
        XCTAssertNotNil(kept.folder)
        XCTAssertNil(kept.missing)
    }

    /// Too little room: refused before jamf-cli runs and before anything is written.
    func test_backupRun_doesNotStartWithoutRoomForIt() async throws {
        let ctx = try makeContext(config: nil)
        do {
            _ = try await CLIBridge().backupRun(
                profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub,
                freeSpace: { _ in 1_000 }) { _ in }
            XCTFail("the backup ran")
        } catch {
            XCTAssertEqual(
                error as? CLIBridgeError,
                .notEnoughSpace(free: 1_000, need: BackupSpace.margin))
        }
        XCTAssertEqual(try ctx.calls().count, 0)
        XCTAssertEqual(try backupFolders(ctx), [])

        // Free space nobody can read refuses nothing, and the run's log says it was not checked.
        let unmeasured = try makeContext(config: nil)
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let ran = try await CLIBridge().backupRun(
            profile: unmeasured.profile, label: "scheduled-t", _testExecutable: unmeasured.stub,
            freeSpace: { _ in nil }) { line in lines.withLock { $0.append(line.text) } }
        XCTAssertNotNil(ran.folder)
        XCTAssertEqual(
            lines.withLock { $0 }.filter { $0.contains("without that check") }.count, 1)

        // With the Jamf Pro part left out there is nothing to size: its own line says why.
        let asking = try makeContext(config: shared)
        let held = try await CLIBridge().backupRun(
            profile: asking.profile, label: "scheduled-t", _testExecutable: asking.stub,
            freeSpace: { _ in 1_000 }) { _ in }
        XCTAssertNotNil(held.missing?.reason)
    }

    /// There is room, and the backups folder cannot be written: the run ends on the folder, and
    /// nothing it says blames the disk.
    func test_backupRun_aFolderItCannotWriteIsNotAFullDisk() async throws {
        let ctx = try makeContext(config: nil)
        let backups = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        chmod(backups.path, 0o500)
        addTeardownBlock { chmod(backups.path, 0o700) }
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: backups.path), "the folder stayed writable")
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        do {
            _ = try await CLIBridge().backupRun(
                profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub,
                freeSpace: { _ in .max }) { line in lines.withLock { $0.append(line.text) } }
            XCTFail("the backup ran")
        } catch {
            XCTAssertEqual(RunFailureCause(error: error), .folderRefused, "\(error)")
        }
        let said = lines.withLock { $0 }.joined(separator: "\n")
        XCTAssertTrue(said.contains("could not create backup temp dir"), said)
        XCTAssertFalse(said.contains("free") || said.contains("full"), said)
        XCTAssertEqual(try ctx.calls().count, 0)
    }

    /// With Jamf Pro turned off and Protect not allowed for this storage, or allowed and not
    /// confirmed on this Mac, every backup keeps nothing: told, and once.
    func test_backupRun_saysThatNothingIsKeptWithJamfProOffAndProtectHeldBack() async throws {
        for (allowed, reason) in [
            (true, "protect.backup_on_synced_storage in the shared config.yaml is not confirmed"),
            (false, "turn on Protect backups for this folder in Backups"),
        ] {
            let ctx = try makeContext(
                config: shared + "backup:\n  pro_on_synced_storage: false\n"
                    + "protect:\n  enabled: true\n  profile: \"protect-login\"\n"
                    + "  backup_on_synced_storage: \(allowed)\n")
            let run = try await CLIBridge().backupRun(
                profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub) { _ in }
            XCTAssertEqual(run.exit, 0)
            XCTAssertNil(run.folder)
            let missing = try XCTUnwrap(run.missing)
            XCTAssertTrue(
                missing.reason.hasPrefix("the backup kept nothing. Jamf Protect: "), missing.reason)
            XCTAssertTrue(missing.reason.contains(reason), missing.reason)
            XCTAssertTrue(missing.isStanding)
            XCTAssertFalse(run.hasNoHeldPart)
        }
    }

    /// Without Jamf Protect the Jamf Pro part is all there is: turned off for the folder, or a
    /// value that is not true or false, which reads as off, every backup keeps nothing.
    func test_backupRun_saysThatNothingIsKeptWithJamfProOffAndNoProtect() async throws {
        for value in ["false", "yes please"] {
            let ctx = try makeContext(
                config: shared + "backup:\n  pro_on_synced_storage: \(value)\n")
            let lines = OSAllocatedUnfairLock(initialState: [String]())
            let run = try await CLIBridge().backupRun(
                profile: ctx.profile, label: "scheduled-t", _testExecutable: ctx.stub
            ) { line in lines.withLock { $0.append(line.text) } }
            XCTAssertEqual(run.exit, 0)
            XCTAssertNil(run.folder)
            let missing = try XCTUnwrap(run.missing, value)
            let whole = "Jamf Pro backups are off for this folder and Jamf Protect is not connected"
            XCTAssertTrue(missing.reason.contains(whole), missing.reason)
            let place = "turn on Jamf Pro backups for this folder in Backups"
            XCTAssertTrue(missing.reason.contains(place), missing.reason)
            XCTAssertTrue(missing.isStanding)
            let said = lines.withLock { $0 }.joined(separator: "\n")
            XCTAssertTrue(said.contains(place), said)
            XCTAssertTrue(
                said.contains("Jamf Pro was skipped and Jamf Protect is not connected"), said)
        }
    }

    func test_missingPart_countsOnlyPartsThatWaitForAnAnswerWhenNothingWasKept() {
        func reason(_ pro: CLIBridge.ProSkip?, _ protect: BackupProductResult?) -> String? {
            CLIBridge.missingPart(pro: pro, protect: protect, keptFolder: false)?.reason
        }
        let declined = CLIBridge.ProSkip(reason: "turned off", isPartial: false)
        let asking = CLIBridge.ProSkip(reason: "needs a choice", isPartial: true)
        let skipped = BackupProductResult(state: .skipped, reason: "not allowed here")
        XCTAssertEqual(
            reason(declined, nil), "the backup kept nothing. Jamf Pro backups are off for this "
                + "folder and Jamf Protect is not connected: turned off")
        XCTAssertNil(reason(declined, BackupProductResult(state: .partial, exitCode: 0)))
        XCTAssertEqual(
            reason(asking, nil), "the backup kept nothing. Jamf Pro: needs a choice")
        XCTAssertEqual(
            reason(asking, skipped),
            "the backup kept nothing. Jamf Pro: needs a choice. Jamf Protect: not allowed here")
        XCTAssertEqual(
            reason(declined, skipped), "the backup kept nothing. Jamf Protect: not allowed here")
        let school = CLIBridge.ProSkip(
            reason: BackupProductResult.noJamfProReason, isPartial: false)
        XCTAssertEqual(
            reason(school, skipped), "the backup kept nothing. Jamf Protect: not allowed here")
        // Turned off is the operator's word on Jamf Pro, not on a Protect backup that failed.
        XCTAssertEqual(
            reason(declined, BackupProductResult(
                state: .failed, exitCode: CLIBridge.exitCodeTimedOut)),
            "the backup kept nothing. Jamf Protect: its backup timed out")
    }

    /// A part held back by a setting or an open choice is told once; a failed one, and a backup
    /// that kept nothing while Jamf Pro waits for a choice, are told each day.
    func test_missingPart_isStandingForAHeldPartUnlessAnAnswerIsAwaitedAndNothingWasKept() {
        let declined = CLIBridge.ProSkip(reason: "turned off", isPartial: false)
        let asking = CLIBridge.ProSkip(reason: "needs a choice", isPartial: true)
        let skipped = BackupProductResult(state: .skipped, reason: "not allowed here")
        let saved = BackupProductResult(state: .ok, exitCode: 0, objectCounts: ["plans": 2])
        let failed = BackupProductResult(state: .failed, exitCode: 3)
        for (pro, protect, kept, standing) in [
            (nil, skipped, true, true), (asking, saved, true, true),
            (nil, failed, true, false), (asking, skipped, false, false),
            (declined, skipped, false, true), (declined, failed, false, false),
            (declined, nil, false, true),
        ] as [(CLIBridge.ProSkip?, BackupProductResult?, Bool, Bool)] {
            let part = CLIBridge.missingPart(pro: pro, protect: protect, keptFolder: kept)
            XCTAssertEqual(part?.isStanding, standing, "\(String(describing: part))")
            XCTAssertEqual(part?.keptFolder, kept)
        }
    }

    /// A backup that was kept and lacks a product's part names it, whatever the cause; a part the
    /// operator turned off, and one with nothing to export, are not missing.
    func test_missingPart_namesThePartAKeptBackupLacks() {
        func reason(_ pro: CLIBridge.ProSkip?, _ protect: BackupProductResult?) -> String? {
            CLIBridge.missingPart(pro: pro, protect: protect, keptFolder: true)?.reason
        }
        let declined = CLIBridge.ProSkip(reason: "turned off", isPartial: false)
        let asking = CLIBridge.ProSkip(reason: "needs a choice", isPartial: true)
        let saved = BackupProductResult(state: .ok, exitCode: 0, objectCounts: ["plans": 2])
        let lead = "the backup is missing a part. "
        XCTAssertNil(reason(nil, nil))
        XCTAssertNil(reason(nil, saved))
        XCTAssertNil(reason(declined, saved), "no card at every run for a decision")
        XCTAssertNil(reason(nil, BackupProductResult(state: .partial, exitCode: 0)), "no objects")
        XCTAssertEqual(
            reason(nil, BackupProductResult(state: .skipped, reason: "not confirmed")),
            lead + "Jamf Protect: not confirmed")
        XCTAssertEqual(reason(asking, saved), lead + "Jamf Pro: needs a choice")
        XCTAssertEqual(
            reason(nil, BackupProductResult(state: .failed, exitCode: 3)),
            lead + "Jamf Protect: its backup failed (exit 3)")
        let short = BackupProductResult(
            state: .partial, exitCode: 7, objectCounts: ["plans": 1], hasFailuresFile: true)
        XCTAssertEqual(reason(nil, short), lead + "Jamf Protect: its backup is incomplete")
        XCTAssertEqual(
            reason(declined, short), lead + "Jamf Protect: its backup is incomplete")
    }

    /// A workspace on a local volume with no pin: the app cannot tell from config.yaml whether
    /// the folder is shared, so a file it cannot read holds the Jamf Pro part back, as it does on
    /// storage it recognizes. Reaches the backup and the Backups card, which both call
    /// `ProBackup.plan` / `syncedStorageChoice` with the same answer.
    private func configPlants() -> [(what: String, plant: (URL) throws -> Void)] {
        func text(_ yaml: String) -> (URL) throws -> Void {
            { try yaml.write(to: $0, atomically: true, encoding: .utf8) }
        }
        return [
            ("a symbolic link", { file in
                let real = file.deletingLastPathComponent().appendingPathComponent("real.yaml")
                try "thresholds:\n  stale_device_days: 30\n"
                    .write(to: real, atomically: true, encoding: .utf8)
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
            }),
            ("not UTF-8", { try Data([0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28]).write(to: $0) }),
            ("not a mapping", text("- one\n- two\n")),
            ("an unreadable shared_workspace.enabled",
             text("shared_workspace:\n  enabled: maybe\n")),
            ("a mapping the full decode rejects", text("thresholds: not-a-mapping\n")),
            ("over the size limit", {
                try Data(repeating: 0x23, count: ConfigLoader.maxConfigBytes + 1).write(to: $0)
            }),
        ]
    }

    func test_backup_aConfigTheAppCannotReadHoldsBackJamfProOnLocalStorageToo() async throws {
        for (what, plant) in configPlants() {
            let ctx = try makeContext(config: nil)
            try plant(ctx.workspace.appendingPathComponent("config.yaml"))
            let run = try await backup(ctx, label: "scheduled-t", resolved: Self.resolvedAsPro)
            XCTAssertEqual(try ctx.calls().count, 0, "\(what): \(run.lines)")
            XCTAssertTrue(
                run.lines.contains { $0.hasPrefix("[warn] Jamf Pro not backed up") },
                "\(what): \(run.lines)")
            XCTAssertTrue(
                run.lines.contains { $0.hasPrefix("[partial] Jamf Pro configuration is not") },
                "an unreadable choice is not a decision, so the run is Partial: \(run.lines)")
            guard case .raised(let message)? = run.changes[.proBackupChoiceNeeded]
            else { return XCTFail("\(what): no Needs-attention item: \(run.changes)") }
            XCTAssertTrue(message.contains("config.yaml") && message.contains("Config Doctor"),
                          message)
            XCTAssertFalse(message.contains(ctx.workspace.path), "no path in the item: \(message)")
            XCTAssertEqual(ProBackupGrace.used(profile: ctx.profile), 0, "\(what): no grace")

            // The run's outcome and process exit, as the scheduled backup and the CLI read them.
            let watcher = CollectHonestyWatcher()
            run.lines.forEach(watcher.observe)
            XCTAssertTrue(watcher.incomplete, what)
            let outcome = RunOutcome.backup(
                code: run.exit, keptNothing: true, incomplete: watcher.incomplete)
            XCTAssertEqual(outcome, .partial, what)
            XCTAssertEqual(outcome.exitCode(passthrough: run.exit), 7, what)

            let read = ProBackup.readConfig(profile: ctx.profile)
            let choice = ProBackup.syncedStorageChoice(
                profile: ctx.profile, config: read.config, decodeFailure: read.failure)
            XCTAssertNotNil(choice, "\(what): the Backups card says the choice is held back")
            XCTAssertEqual(
                choice?.place, BackupMaintenance.unreadableConfigPlace,
                "\(what): a local disk is treated as shared, not called a shared workspace")
        }
    }

    /// The held-back run raises the item, and a run that can read the file again clears it.
    func test_backup_theHeldBackItemClearsOnceConfigYamlReadsAgain() async throws {
        let ctx = try makeContext(config: "thresholds: not-a-mapping\n")
        let held = try await backup(ctx, label: "scheduled-t", resolved: Self.resolvedAsPro)
        guard case .raised? = held.changes[.proBackupChoiceNeeded]
        else { return XCTFail("\(held.changes)") }
        XCTAssertEqual(try ctx.calls().count, 0)

        try "thresholds:\n  stale_device_days: 30\n".write(
            to: ctx.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let repaired = try await backup(ctx, label: "scheduled-t", resolved: Self.resolvedAsPro)
        XCTAssertEqual(repaired.changes[.proBackupChoiceNeeded], .cleared)
        XCTAssertEqual(try ctx.calls().count, 1, "\(repaired.lines)")
        XCTAssertFalse(repaired.lines.contains { $0.contains("Jamf Pro not backed up") })
    }

    /// The two cases that stay local: no config.yaml at all, and one the app reads that says
    /// the folder is not shared.
    func test_backup_noConfigOrAReadableFalseStillBacksUpJamfProOnLocalStorage() async throws {
        for config in [nil, "shared_workspace:\n  enabled: false\n"] {
            let ctx = try makeContext(config: config)
            let run = try await backup(ctx, label: "scheduled-t", resolved: Self.resolvedAsPro)
            XCTAssertEqual(try ctx.calls().count, 1, "\(config ?? "no config"): \(run.lines)")
            XCTAssertFalse(run.lines.contains { $0.contains("Jamf Pro not backed up") })
            XCTAssertNil(ProBackup.syncedStorageChoice(
                profile: ctx.profile, config: ProBackup.readConfig(profile: ctx.profile).config))
        }
    }

    /// With no answer from jamf-cli the product is unknown, so an undecodable config.yaml keeps
    /// the refusal and nothing runs.
    func test_backup_aConfigThatDoesNotDecodeWithNoProductAnswerBacksUpNothing() async throws {
        let ctx = try makeContext(config: "thresholds: not-a-mapping\n")
        do {
            _ = try await backup(ctx, label: "scheduled-t", resolved: { _ in nil })
            XCTFail("an undecodable config.yaml with no product answer must not back up")
        } catch CLIBridgeError.wrongProduct {}
        XCTAssertEqual(try ctx.calls().count, 0)
    }

    func test_backup_theClosingLineKeepsTheProtectGapWhenJamfProIsDeclined() async throws {
        let ctx = try makeContext(
            config: shared + "backup:\n  pro_on_synced_storage: false\n" + protectConfig
                + "  backup_on_synced_storage: true\n", protectPartial: true)
        _ = SharedConfigPin.check(profile: ctx.profile)
        try SharedConfigPin.confirm(profile: ctx.profile, keys: [.protectBackupOnSyncedStorage])
        let run = try await backup(ctx, label: "scheduled-t")

        XCTAssertEqual(run.exit, 0)
        let closing = try XCTUnwrap(run.lines.last { $0.contains("backup written") }, "\(run.lines)")
        XCTAssertTrue(closing.hasPrefix("[warn] backup written without a complete Jamf Protect part"),
                      closing)
        XCTAssertTrue(run.lines.contains { $0.hasPrefix("[partial]") }, "Protect's gap shows")
    }

    func test_backup_protectIsSkippedTooWhenAPeerMakesASharedWorkspaceLookLocal() async throws {
        let ctx = try makeContext(config: shared + optIn + protectConfig)
        _ = SharedConfigPin.check(profile: ctx.profile)
        try SharedConfigPin.confirm(profile: ctx.profile, keys: [.proBackupOnSyncedStorage])
        try ("shared_workspace:\n  enabled: false\n" + optIn + protectConfig).write(
            to: ctx.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)

        let run = try await backup(ctx, label: "scheduled-t")
        let calls = try ctx.calls()
        XCTAssertEqual(calls.count, 1, "only Jamf Pro (opted in) runs: \(calls)")
        XCTAssertFalse(calls[0].contains("protect backup"), calls[0])
        XCTAssertTrue(run.lines.contains { $0.hasPrefix("[warn] Jamf Protect not backed up") },
                      "\(run.lines)")
    }

    // MARK: - Records, retention, diff

    func test_backupRecordMarksTheSkippedPartAndRefusesToDiffIt() async throws {
        let ctx = try protectContext()
        _ = try await backup(ctx, label: "scheduled-t")
        let record = try XCTUnwrap(BackupLibrary().list(profile: ctx.profile).first)
        XCTAssertTrue(record.proSkipped)
        XCTAssertFalse(record.proFailed)
        XCTAssertTrue(record.lacksJamfPro)
        XCTAssertTrue(record.accessibilityLabel.contains("Jamf Pro part skipped"))
        let other = BackupRecord(
            name: "other", label: "", created: Date(), sizeBytes: 1, fileCount: 3, url: record.url)
        XCTAssertFalse(BackupRecord.canDiff(other, against: record))
        XCTAssertFalse(BackupRecord.canDiff(record, against: other))
    }

    func test_prune_aSkippedPartIsHeldThenKeptInAPlaceOfItsOwn() throws {
        let ctx = try makeContext(config: nil)
        let backups = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
        func make(_ name: String, pro: String) throws {
            let pro: [String: Any] = pro == "ok"
                ? ["state": "ok", "exit_code": 0]
                : BackupProductResult(state: .skipped, reason: "x").manifestValue
            let ok = BackupProductResult(state: .ok, exitCode: 0, objectCounts: ["plans": 1])
            let manifest: [String: Any] = [
                "label": "scheduled-x", "file_count": 3, "products": ["pro": pro, "protect": ok.manifestValue]]
            let dir = backups.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(
                at: dir.appendingPathComponent("protect"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: dir.appendingPathComponent("protect/plans.yaml"))
            try JSONSerialization.data(withJSONObject: manifest)
                .write(to: dir.appendingPathComponent("manifest.json"))
        }
        func make(_ name: String, jamfPro: Bool) throws {
            try make(name, pro: jamfPro ? "ok" : "skipped")
            if jamfPro {
                try Data("{}".utf8).write(
                    to: backups.appendingPathComponent(name)
                        .appendingPathComponent("computers.json"))
            }
        }
        try make("20260501T010101", jamfPro: true)
        try make("20260502T010101", jamfPro: true)
        try make("20260503T010101", jamfPro: false)
        try make("20260504T010101", jamfPro: false)
        try make("20260505T010101", jamfPro: false)

        BackupMaintenance.pruneScheduledBackups(profile: ctx.profile, keep: 2)

        let left = try FileManager.default.contentsOfDirectory(atPath: backups.path).sorted()
        XCTAssertEqual(
            left, ["20260501T010101", "20260502T010101", "20260504T010101", "20260505T010101"],
            "the newest two skipped ones are kept and the third goes; none takes a place from "
                + "the Jamf Pro backups")
    }

    func test_prune_aSkippedManifestOverAFolderHoldingJamfProFilesIsKept() throws {
        let ctx = try makeContext(config: nil)
        let backups = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
        func make(_ name: String, files: Bool) throws {
            let dir = backups.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let pro = BackupProductResult(state: .skipped, reason: "x").manifestValue
            let protect = BackupProductResult(state: .ok, exitCode: 0).manifestValue
            try JSONSerialization.data(withJSONObject: [
                "label": "scheduled-x", "file_count": 3, "products": ["pro": pro, "protect": protect]])
                .write(to: dir.appendingPathComponent("manifest.json"))
            if files { try Data("{}".utf8).write(to: dir.appendingPathComponent("computers.json")) }
        }
        try make("20260501T010101", files: true)
        try make("20260502T010101", files: false)
        BackupMaintenance.pruneScheduledBackups(profile: ctx.profile, keep: 1)
        let left = try FileManager.default.contentsOfDirectory(atPath: backups.path).sorted()
        XCTAssertEqual(left, ["20260501T010101", "20260502T010101"])
    }

    // MARK: - The key

    func test_theKeyIsReadAndKnown() throws {
        XCTAssertEqual(
            try loadConfig("backup:\n  pro_on_synced_storage: true\n").backup?.proOnSyncedStorage,
            true)
        XCTAssertNil(try loadConfig("output:\n  output_dir: x\n").backup)
        XCTAssertEqual(
            try loadConfig("backup:\n  pro_on_synced_storage: sometimes\n")
                .backup?.proOnSyncedStorage, false, "a non-boolean reads as false")
        XCTAssertEqual(try loadConfig("backup: true\n").backup?.proOnSyncedStorage, false)
        XCTAssertNil(try loadConfig("backup:\n  pro_on_synced_storage:\n")
            .backup?.proOnSyncedStorage, "an empty value is not chosen")
        XCTAssertTrue(ConfigSchema.knownKeys(at: ["backup"])?.contains("pro_on_synced_storage")
                      ?? false)
        XCTAssertTrue(ConfigEditedKeys.paths.contains(["backup", "pro_on_synced_storage"]))
    }

    func test_doctorNamesANonBooleanAndSuggestsTheSettingWhileBackupsSkipJamfPro() throws {
        let root = try ConfigLoader.rawMapping(
            fromYAML: "backup:\n  pro_on_synced_storage: yes please\n")
        let rows = ConfigDoctorService.fileReadBooleanRows(root)
        XCTAssertEqual(rows.map(\.id), ["config.value.backup.pro_on_synced_storage"])

        XCTAssertEqual(ConfigDoctorService.proSyncedBackupRows(nil), [])
        XCTAssertEqual(ConfigDoctorService.proSyncedBackupRows(
            .init(place: "on OneDrive", setting: .allowed)), [])
        for setting in [ProBackup.Setting.notChosen, .declined, .awaitingConfirmation] {
            let found = ConfigDoctorService.proSyncedBackupRows(
                .init(place: "on OneDrive", setting: setting))
            XCTAssertEqual(found.map(\.id), ["backup.pro_synced_storage"])
            XCTAssertEqual(found.first?.severity, .suggest)
            let text = (found.first?.detail ?? "") + (found.first?.hint ?? "")
            XCTAssertTrue(text.contains("backup.pro_on_synced_storage"), text)
            XCTAssertEqual(text.contains("Partial"), setting != .declined,
                           "an explicit no is not Partial: \(text)")
        }
    }

    func test_theBackupsSwitchWritesEitherKeyAndKeepsTheOtherBlock() throws {
        let ctx = try makeContext(
            config: shared + "protect:\n  enabled: true\n  profile: \"protect-login\"\n")
        _ = SharedConfigPin.check(profile: ctx.profile)
        XCTAssertEqual(try currentSetting(ctx), .notChosen)

        try BackupChoiceConfigWriter.save(.pro, on: true, profile: ctx.profile)
        XCTAssertEqual(try currentSetting(ctx), .allowed, "the switch confirms what it wrote")
        let config = try ConfigLoader.load(
            from: ctx.workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(config.backup?.proOnSyncedStorage, true)
        XCTAssertEqual(config.protect?.resolvedProfile, "protect-login", "other blocks stay")
        XCTAssertNil(config.protect?.backupOnSyncedStorage, "the Protect key is not touched")

        try BackupChoiceConfigWriter.save(.pro, on: false, profile: ctx.profile)
        XCTAssertEqual(try currentSetting(ctx), .declined)
        XCTAssertTrue(SharedConfigPin.check(profile: ctx.profile).drifts.isEmpty)
    }

    /// Making the choice ends the "needs a choice" item at once, not at the next backup run.
    func test_savingAChoiceClearsTheItemItSettles() throws {
        let ctx = try makeContext(config: shared)
        try FileManager.default.createDirectory(
            at: ctx.workspace.appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        func open(_ codes: AttentionCode...) {
            let log = AttentionLog(profile: ctx.profile, usesAppRecord: true)
            AttentionLog.$current.withValue(log) {
                for code in codes { AttentionLog.raise(code, "needs a choice") }
            }
            log.commit()
        }
        let openCodes = { Set(AttentionLog.openItems(profile: ctx.profile).map(\.code)) }

        open(.proBackupChoiceNeeded, .protectBackupSkipped)
        try BackupChoiceConfigWriter.save(.pro, on: false, profile: ctx.profile)
        XCTAssertEqual(openCodes(), [.protectBackupSkipped], "a declined Pro choice is a choice")

        try BackupChoiceConfigWriter.save(.protect, on: false, profile: ctx.profile)
        XCTAssertEqual(openCodes(), [.protectBackupSkipped], "Protect declined is still skipped")
        try BackupChoiceConfigWriter.save(.protect, on: true, profile: ctx.profile)
        XCTAssertEqual(openCodes(), [])

        open(.proBackupChoiceNeeded)
        try BackupChoiceConfigWriter.save(.pro, on: true, profile: ctx.profile)
        XCTAssertEqual(openCodes(), [])
    }

    func test_aPeersOptInIsDriftAndAFalseAppliesAtOnce() throws {
        let ctx = try makeContext(config: shared)
        _ = SharedConfigPin.check(profile: ctx.profile)
        XCTAssertEqual(try currentSetting(ctx), .notChosen, "absent is not chosen")
        func write(_ block: String) throws {
            try (shared + block).write(
                to: ctx.workspace.appendingPathComponent("config.yaml"),
                atomically: true, encoding: .utf8)
        }
        try write(optIn)
        XCTAssertEqual(try currentSetting(ctx), .awaitingConfirmation,
                       "a peer's true waits for a confirm")
        XCTAssertEqual(SharedConfigPin.check(profile: ctx.profile).drifts.map(\.key),
                       [.proBackupOnSyncedStorage])
        try SharedConfigPin.confirm(profile: ctx.profile, keys: [.proBackupOnSyncedStorage])
        XCTAssertEqual(try currentSetting(ctx), .allowed)
        try write("backup:\n  pro_on_synced_storage: false\n")
        XCTAssertEqual(try currentSetting(ctx), .declined, "a change to false applies at once")
        XCTAssertTrue(SharedConfigPin.check(profile: ctx.profile).drifts.isEmpty)
        try write(optIn)
        XCTAssertEqual(try currentSetting(ctx), .awaitingConfirmation,
                       "a later true is drift again")
    }

    func test_theBackupsCardReadsAnUndecodableConfigAsTheEngineDoes() throws {
        let ctx = try makeContext(config: shared)
        _ = SharedConfigPin.check(profile: ctx.profile)
        try "thresholds: not-a-mapping\n".write(
            to: ctx.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let read = ProBackup.readConfig(profile: ctx.profile)
        XCTAssertNil(read.config)
        XCTAssertNotNil(read.failure)
        let choice = try XCTUnwrap(ProBackup.syncedStorageChoice(
            profile: ctx.profile, config: read.config, decodeFailure: read.failure))
        XCTAssertEqual(choice.setting, .configUnreadable)
        XCTAssertEqual(ConfigDoctorService.proSyncedBackupRows(choice), [],
                       "Doctor has its own decode rows")
    }

    /// The Backups card and Doctor say the place in the reader's language: the choice carries the
    /// screen text beside the English log text, so a build that drops `screenPlace` shows English.
    func test_theChoiceCarriesTheScreenTextOfItsPlace() throws {
        let ctx = try makeContext(config: shared)
        _ = SharedConfigPin.check(profile: ctx.profile)
        try "thresholds: not-a-mapping\n".write(
            to: ctx.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let read = ProBackup.readConfig(profile: ctx.profile)
        let choice = try XCTUnwrap(Localization.$isPseudo.withValue(true) {
            ProBackup.syncedStorageChoice(
                profile: ctx.profile, config: read.config, decodeFailure: read.failure)
        })
        XCTAssertFalse(choice.place.contains("\u{27E6}"), choice.place)
        XCTAssertTrue(choice.screenPlace.contains("\u{27E6}"), choice.screenPlace)
    }

    func test_doctorNamesABackupBlockThatIsNotAMapping() throws {
        for yaml in ["backup: true\n", "backup: \"on\"\n", "backup:\n  - a\n"] {
            let rows = ConfigDoctorService.fileReadBooleanRows(
                try ConfigLoader.rawMapping(fromYAML: yaml))
            XCTAssertEqual(rows.map(\.id), ["config.value.backup"], yaml)
        }
        for yaml in ["backup:\n  pro_on_synced_storage: true\n", "backup:\n", "output: {}\n"] {
            XCTAssertEqual(ConfigDoctorService.fileReadBooleanRows(
                try ConfigLoader.rawMapping(fromYAML: yaml)), [], yaml)
        }
    }

    func test_theSyncedStorageChoiceFollowsTheStorageAndTheProduct() throws {
        let ctx = try makeContext(config: shared)
        let url = ctx.workspace.appendingPathComponent("config.yaml")
        XCTAssertEqual(
            ProBackup.syncedStorageChoice(
                profile: ctx.profile, config: try ConfigLoader.load(from: url)),
            .init(place: "in a shared workspace", setting: .notChosen))
        try "shared_workspace:\n  enabled: false\n"
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(ProBackup.syncedStorageChoice(
            profile: ctx.profile, config: try ConfigLoader.load(from: url)), "local storage")
        try (shared + "school_cli:\n  enabled: true\n").write(
            to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(ProBackup.syncedStorageChoice(
            profile: ctx.profile, config: try ConfigLoader.load(from: url)),
            "a School workspace has no Jamf Pro backup")
    }

    /// A true the caller loaded before a peer flipped the file back to false is not a confirmed
    /// true, so the Jamf Pro backup waits instead of writing to shared storage.
    func testAStaleTrueFromTheCallerWaitsForAConfirm() throws {
        let ctx = try makeContext(config: shared + "backup:\n  pro_on_synced_storage: false\n")
        _ = SharedConfigPin.check(profile: ctx.profile)
        XCTAssertEqual(try currentSetting(ctx), .declined)
        XCTAssertEqual(SharedConfigPin.proBackupSetting(true, profile: ctx.profile),
                       .awaitingConfirmation)
    }

    // MARK: - Helpers

    private func currentSetting(_ ctx: Context) throws -> ProBackup.Setting {
        let config = try ConfigLoader.load(
            from: ctx.workspace.appendingPathComponent("config.yaml"))
        return SharedConfigPin.proBackupSetting(
            config.backup?.proOnSyncedStorage, profile: ctx.profile)
    }

    /// Shared storage with Jamf Protect connected and allowed there, so a skipped Jamf Pro part
    /// still leaves a folder holding the Protect objects.
    private func protectContext() throws -> Context {
        let ctx = try makeContext(
            config: shared + "protect:\n  enabled: true\n  profile: \"protect-login\"\n"
                + "  backup_on_synced_storage: true\n")
        _ = SharedConfigPin.check(profile: ctx.profile)
        try SharedConfigPin.confirm(profile: ctx.profile, keys: [.protectBackupOnSyncedStorage])
        return ctx
    }

    private func backupFolders(_ ctx: Context) throws -> [String] {
        let backups = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(atPath: backups.path).sorted()
    }

    /// A skipped Jamf Pro part with no Jamf Protect objects writes no folder, and no staging
    /// folder stays behind. The skip is still said, and still not a failure.
    private func assertNoBackupFolder(
        _ ctx: Context, _ run: Run, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(try backupFolders(ctx), [], file: file, line: line)
        XCTAssertEqual(run.exit, 0, file: file, line: line)
        XCTAssertTrue(run.lines.contains { $0.hasPrefix("[warn] no backup written") },
                      "\(run.lines)", file: file, line: line)
        XCTAssertFalse(run.lines.contains { $0.hasPrefix("[error]") },
                       "\(run.lines)", file: file, line: line)
    }

    private struct Run {
        let exit: Int32
        let lines: [String]
        let changes: [AttentionCode: AttentionChange]
    }

    private static let resolvedAsPro: @Sendable (String) -> ProfileAuthMethod.Resolved? = { _ in
        var resolved = ProfileAuthMethod.Resolved(authMethod: "oauth2", isTenantLevel: false)
        resolved.product = .pro
        return resolved
    }

    private func backup(
        _ ctx: Context, label: String?,
        resolved: @escaping @Sendable (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        }
    ) async throws -> Run {
        let lines = Lines()
        let log = AttentionLog(profile: ctx.profile, usesAppRecord: false)
        let exit = try await AttentionLog.$current.withValue(log) {
            try await CLIBridge().backup(
                profile: ctx.profile, label: label, _testExecutable: ctx.stub, resolved: resolved
            ) { lines.append($0) }
        }
        return Run(exit: exit, lines: lines.texts, changes: log.changes)
    }

    /// A scheduled backup made before the choice existed, stamped as this Mac's unless
    /// `stamped` is false (a folder a peer planted, or another Mac's).
    private func addHistory(
        _ ctx: Context, _ name: String, pro: String? = nil, stamped: Bool = true
    ) throws {
        let dir = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var manifest: [String: Any] = ["label": "scheduled-old", "file_count": 3]
        if let pro { manifest["products"] = ["pro": ["state": pro]] }
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: dir.appendingPathComponent("manifest.json"))
        if stamped { BackupMaintenance.stampOwnership(of: dir) }
        try recordBackupScheduleRanHere(ctx)
    }

    /// What this Mac's own state holds after a backup schedule succeeded here. A second call for
    /// the same workspace changes that schedule.
    private func recordBackupScheduleRanHere(
        _ ctx: Context, of owner: String? = nil, all: Bool = false, leavingOut: [String] = [],
        enabled: Bool = true
    ) throws {
        let label = "\(LaunchAgentWriter.labelPrefix).\(ctx.profile).weekly"
        let schedule = Schedule(
            name: "weekly", profile: owner ?? ctx.profile, schedule: "Mon 07:00",
            cadence: "custom", mode: .backup, next: "—", last: "—", lastStatus: .ok,
            artifacts: [], enabled: enabled, launchAgentLabel: label,
            multiTarget: all ? MultiTarget(scope: .all) : nil, excludedProfiles: leavingOut)
        _ = try ScheduleStore().upsert(try XCTUnwrap(ScheduleRecord(schedule: schedule)))
        var state = TickState.load()
        state.lastSucceeded[label] = Date()
        try state.save()
    }

    private func newestBackup(_ ctx: Context) throws -> URL {
        let backups = ctx.workspace.appendingPathComponent("backups", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
            .filter { !$0.hasPrefix(".") }.sorted()
        return backups.appendingPathComponent(try XCTUnwrap(names.last), isDirectory: true)
    }

    private struct Context {
        let profile: String
        let workspace: URL
        let stub: URL
        let log: URL

        func calls() throws -> [String] {
            guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").map(String.init)
        }

        func onlyBackup() throws -> URL {
            let backups = workspace.appendingPathComponent("backups", isDirectory: true)
            let names = try FileManager.default.contentsOfDirectory(atPath: backups.path)
            XCTAssertEqual(names.count, 1, "\(names)")
            return backups.appendingPathComponent(try XCTUnwrap(names.first), isDirectory: true)
        }

        func manifest(of backup: URL) throws -> [String: Any] {
            let data = try Data(contentsOf: backup.appendingPathComponent("manifest.json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    private func makeContext(
        config: String?, protectPartial: Bool = false, protectFailuresOnly: Bool = false,
        proError: String? = nil, writesBeforeProError: Bool = false,
        hangs: Bool = false
    ) throws -> Context {
        let root = try tempDir()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let profile = "pro-\(UUID().uuidString.prefix(8).lowercased())"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        if let config {
            try config.write(to: workspace.appendingPathComponent("config.yaml"),
                             atomically: true, encoding: .utf8)
        }
        let scripts = try tempDir()
        let log = scripts.appendingPathComponent("calls.log")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(log.path)'
        prev=""; out=""
        for a in "$@"; do
          if [ "$prev" = "--output" ]; then out="$a"; fi
          prev="$a"
        done
        mkdir -p "$out"
        case " $* " in
        *" protect backup "*)
        \(protectFailuresOnly
            ? "echo 'plans: boom' > \"$out/_failures.yaml\""
            : "mkdir -p \"$out/plans\"; echo 'name: a' > \"$out/plans/a.yaml\"")
        \(protectPartial ? "echo 'plans: boom' > \"$out/_failures.yaml\"; exit 7" : "")
        ;;
        *)
        \(writesBeforeProError ? "echo '{}' > \"$out/computers.json\"" : "")
        \(hangs ? "exec sleep 60" : "")
        \(proError.map { "echo '\($0)' >&2; exit 1" }
            ?? "echo '{\"a\":1}' > \"$out/computers.json\"")
        ;;
        esac
        exit 0
        """
        let stub = scripts.appendingPathComponent("stub-cli-\(UUID().uuidString)")
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return Context(profile: profile, workspace: workspace, stub: stub, log: log)
    }

    private func loadConfig(_ yaml: String) throws -> ReportConfig {
        let url = try tempDir().appendingPathComponent("config.yaml")
        try yaml.write(to: url, atomically: true, encoding: .utf8)
        return try ConfigLoader.load(from: url)
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CLIBridge.LogLine] = []

    func append(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line) } }
    var texts: [String] { lock.withLock { stored.map(\.text) } }
}
