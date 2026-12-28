import XCTest
@testable import JamfReports

/// The one rule every reader of the background item's silence shares.
final class TickerWakeCheckTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

    private func state(wake: TimeInterval? = nil, tick: TimeInterval? = nil) -> TickState {
        var state = TickState()
        state.lastWake = wake.map(ago)
        state.lastTick = tick.map(ago)
        return state
    }

    private func verdict(
        _ state: TickState? = TickState(), status: TickerStatus = .enabled,
        store: TimeInterval? = 3_600, blocked: TimeInterval? = nil, wanted: Bool = true,
        registered: TimeInterval? = nil, lockHeld: Bool = false, bundled: Bool = true,
        unwritable: String? = nil
    ) -> TickerWakeCheck.Verdict {
        TickerWakeCheck.verdict(
            status: status, state: state, storeModified: store.map(ago), now: now,
            blocked: blocked.map(ago), wantsTicker: wanted, registered: registered.map(ago),
            lockHeld: lockHeld, bundled: bundled, unwritable: unwritable)
    }

    /// Updated, then stuck before the first wake that records `lastWake`.
    func testAnUpgradedMacThatNeverWokeSinceIsSilentWithAndWithoutAStore() {
        XCTAssertEqual(verdict(state(tick: 3_600), store: nil), .silent)
        XCTAssertEqual(verdict(state(tick: 3_600)), .silent)
    }

    /// 2.12.0 beside the app drops `lastWake` when it saves and keeps `lastTick` fresh.
    func testTheOldAppTickingBesideIsQuiet() {
        XCTAssertEqual(verdict(state(tick: 120)), .quiet)
        XCTAssertEqual(verdict(state(tick: 120), store: nil), .quiet)
    }

    func testWakesArrivingAndALongRunAreQuiet() {
        XCTAssertEqual(verdict(state(wake: 100)), .quiet)
        XCTAssertEqual(verdict(state(wake: 3_600), blocked: 100), .quiet)
        XCTAssertEqual(verdict(state(wake: 3_600), lockHeld: true), .quiet)
        XCTAssertEqual(verdict(state(wake: 3_600)), .silent)
    }

    func testSilenceCountsFromANewRegistration() {
        XCTAssertEqual(verdict(state(wake: 3_600), registered: 100), .quiet)
        XCTAssertEqual(verdict(state(wake: 3_600), registered: 700), .silent)
    }

    /// A clock set back: a stamp in the future reads as never written.
    func testStampsInTheFutureAreAbsent() {
        XCTAssertEqual(verdict(state(wake: -3_600, tick: 3_600)), .silent)
        XCTAssertEqual(verdict(state(wake: 3_600), blocked: -3_600), .silent)
        XCTAssertEqual(verdict(state(wake: 3_600), registered: -3_600), .silent)
        XCTAssertEqual(verdict(state(wake: -3_600, tick: -3_600)), .silent)
        XCTAssertEqual(verdict(state(wake: -3_600, tick: -3_600), store: -3_600), .noEvidence)
    }

    func testWithNoStampAStoreDecidesAndWithoutOneOnlyTheWindowMayJudge() {
        XCTAssertEqual(verdict(), .silent)
        XCTAssertEqual(verdict(store: 60), .quiet)
        XCTAssertEqual(verdict(store: nil), .noEvidence)
    }

    func testNothingWantedIsQuietAndAnUnreadableRecordIsSaid() {
        XCTAssertEqual(verdict(state(wake: 3_600), wanted: false), .quiet)
        XCTAssertEqual(verdict(nil), .unreadable)
        XCTAssertEqual(verdict(nil, wanted: false), .quiet)
    }

    /// An item that is off is said before any stamp is read: managed automation that never ran,
    /// a wake a minute old and a schedule just saved are all the same to it.
    func testAnItemThatIsOffIsSaidWhateverTheStampsSay() {
        for (status, said) in [
            (TickerStatus.requiresApproval, TickerWakeCheck.Verdict.notAllowed),
            (.notRegistered, .notRegistered),
        ] {
            XCTAssertEqual(verdict(state(wake: 3_600), status: status), said)
            XCTAssertEqual(verdict(state(wake: 100), status: status), said)
            XCTAssertEqual(verdict(status: status, store: nil), said, "managed only, never woke")
            XCTAssertEqual(verdict(status: status, store: 60), said)
            XCTAssertEqual(verdict(nil, status: status), said)
            XCTAssertEqual(verdict(status: status, wanted: false), .quiet)
        }
        // A registration under way holds the lock and reads as not registered for a moment.
        XCTAssertEqual(verdict(status: .notRegistered, lockHeld: true), .quiet)
        XCTAssertEqual(verdict(status: .requiresApproval, lockHeld: true), .notAllowed)
    }

    /// Login Items' "not found" on a bundled app: judged by the stamps, and called not set up.
    func testAnItemLoginItemsCannotFindIsJudgedByTheStamps() {
        XCTAssertEqual(verdict(state(wake: 3_600), status: .unavailable), .notRegistered)
        XCTAssertEqual(verdict(status: .unavailable, store: nil), .notRegistered)
        XCTAssertEqual(verdict(state(wake: 100), status: .unavailable), .quiet)
        XCTAssertEqual(verdict(status: .unavailable, registered: 100), .quiet)
        XCTAssertEqual(verdict(nil, status: .unavailable), .unreadable)
        XCTAssertEqual(
            verdict(state(wake: 3_600), status: .unavailable, bundled: false), .quiet)
    }

    /// "Restart this Mac" is not said while the record of a wake could not have been written.
    func testAnUnwritableRecordReplacesOnlyTheStoppedAnswers() {
        let said = TickerWakeCheck.Verdict.notWritable(".tick.lock")
        XCTAssertEqual(verdict(state(wake: 3_600), unwritable: ".tick.lock"), said)
        XCTAssertEqual(verdict(store: nil, unwritable: ".tick.lock"), said, "never woke")
        XCTAssertEqual(
            verdict(state(wake: 3_600), status: .unavailable, unwritable: ".tick.lock"), said)
        XCTAssertEqual(verdict(state(wake: 100), unwritable: ".tick.lock"), .quiet)
        XCTAssertEqual(verdict(state(wake: 3_600), lockHeld: true, unwritable: "x"), .quiet)
        XCTAssertNil(said.fix)
        XCTAssertEqual(said.detail?.contains(".tick.lock"), true)
    }

    func testTheProbeNamesTheFileTheTickCannotWrite() throws {
        let manager = FileManager.default
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("writable-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = folder.appendingPathComponent("tick-state.json")
        let lock = folder.appendingPathComponent(".tick.lock")
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        func probe() -> String? { TickerWakeCheck.unwritableFile(state: record, lock: lock) }
        XCTAssertNil(probe(), "neither file is there yet")
        try Data("{}".utf8).write(to: record)
        try Data("1".utf8).write(to: lock)
        XCTAssertNil(probe())
        for file in [record, lock] {
            try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
            XCTAssertEqual(probe(), file.lastPathComponent)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        XCTAssertEqual(probe(), "tick-state.json", "an atomic save needs the folder")
    }

    /// `check --json`'s words, which a fleet acts on: stable, one per finding.
    func testEachFindingHasItsOwnReason() {
        let findings: [TickerWakeCheck.Verdict] = [
            .silent, .notAllowed, .notRegistered, .unreadable, .notWritable("x"),
            .schedulesUnreadable, .noAnswer,
        ]
        XCTAssertEqual(findings.compactMap(\.reason), [
            "not_starting", "not_allowed", "not_registered", "record_unreadable",
            "record_not_writable", "schedules_unreadable", "login_items_no_answer",
        ])
        XCTAssertEqual(findings.compactMap(\.detail).count, findings.count)
        for quiet in [TickerWakeCheck.Verdict.quiet, .noEvidence] {
            XCTAssertNil(quiet.reason)
            XCTAssertNil(quiet.detail)
        }
        // Only these may tell the reader to restart.
        XCTAssertEqual(
            findings.filter { $0.fix?.localizedCaseInsensitiveContains("restart") == true },
            [.silent, .notRegistered])
    }

    /// A `schedules.json` nobody can read is "cannot be checked" wherever the rule would
    /// otherwise say nothing, and never hides an item the rule finds stopped.
    func testAnUnreadableScheduleListIsNeverQuiet() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("unreadable-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var managed = AutomationPolicy()
        managed.isManaged = true
        func reading(
            _ policy: AutomationPolicy, wake: TimeInterval, status: TickerStatus = .enabled
        ) -> (verdict: TickerWakeCheck.Verdict, line: String) {
            // A folder at the file's name: it is there and cannot be read.
            TickerWakeCheck.reading(
                registrar: StubTickerRegistrar(status: status), state: state(wake: wake),
                storeURL: folder, blocked: nil, now: now, policy: policy, registered: nil,
                lockHeld: false, bundled: true, unwritable: nil)
        }
        for said in [reading(AutomationPolicy(), wake: 3_600), reading(managed, wake: 100)] {
            XCTAssertEqual(said.verdict, .schedulesUnreadable)
            XCTAssertTrue(said.line.hasPrefix("[warn] ticker: enabled; schedules.json"), said.line)
        }
        XCTAssertEqual(reading(managed, wake: 3_600).verdict, .silent)
        XCTAssertEqual(
            reading(managed, wake: 100, status: .requiresApproval).verdict, .notAllowed)
    }

    /// No answer from Login Items says something only where an item is wanted, or may be.
    func testAnUnansweredStatusIsSaidOnlyWhereSomethingIsWanted() {
        var managed = AutomationPolicy()
        managed.isManaged = true
        for (policy, said) in [
            (managed, TickerWakeCheck.Verdict.noAnswer), (AutomationPolicy(), .quiet),
        ] {
            let registrar = NeverAnsweringRegistrar(holdsStatus: true)
            addTeardownBlock { registrar.release() }
            let read = TickerWakeCheck.reading(
                registrar: registrar, waitingUpTo: 0.2,
                storeURL: URL(fileURLWithPath: "/nonexistent/schedules.json"), policy: policy)
            XCTAssertEqual(read.verdict, said)
            XCTAssertEqual(read.line.hasPrefix("[warn] "), said == .noAnswer, read.line)
        }
    }

    func testTheLineAdvisesByWhatTheItemMayDo() {
        func line(_ status: TickerStatus, _ state: TickState?) -> String {
            TickerWakeCheck.line(status: status, state: state, storeModified: ago(7_200), now: now)
        }
        let stuck = line(.enabled, state(wake: 3_600))
        XCTAssertTrue(stuck.hasPrefix("[warn] ticker: enabled, last wake "), stuck)
        XCTAssertTrue(
            stuck.hasSuffix("; restart this Mac, then open \(ProductName.display)"), stuck)
        let off = line(.requiresApproval, state(wake: 3_600))
        XCTAssertTrue(off.hasPrefix("[warn] ticker: requiresApproval"), off)
        XCTAssertTrue(off.contains("Login Items"), off)
        XCTAssertFalse(off.contains("restart"), off)
        let unreadable = line(.enabled, nil)
        XCTAssertTrue(unreadable.hasPrefix("[warn] ticker: enabled"), unreadable)
        XCTAssertTrue(unreadable.contains("cannot be read"), unreadable)
        XCTAssertFalse(unreadable.contains("restart"), unreadable)
    }

    /// A missing file is a Mac that has not run yet; anything else there cannot be read.
    func testOnlyAMissingStateFileReadsAsEmpty() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("wake-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNotNil(TickerWakeCheck.readState(at: folder.appendingPathComponent("none")))
        XCTAssertNil(TickerWakeCheck.readState(at: folder), "a folder at the file's name")
        let file = folder.appendingPathComponent("tick-state.json")
        try Data("not json".utf8).write(to: file)
        XCTAssertNil(TickerWakeCheck.readState(at: file))
        try state(wake: 100).save(url: file)
        XCTAssertEqual(TickerWakeCheck.readState(at: file)?.lastWake, ago(100))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        XCTAssertNil(TickerWakeCheck.readState(at: file))
    }

    /// Silence counts from a time that a command, and a move of the item's record, must not
    /// move forward: every command registers, and the app unregisters and registers to move it.
    func testARegistrationTimeIsWrittenOnceAndKept() throws {
        let earlier = ago(3_600)
        func noted(
            _ before: TickerStatus, _ after: TickerStatus, recorded: Date? = nil,
            moving: Bool = false
        ) throws -> Date? {
            let defaults = try XCTUnwrap(
                InMemoryDefaults(suiteName: "wake-check-\(UUID().uuidString)"))
            if let recorded { defaults.set(recorded, forKey: TickerWakeCheck.registeredKey) }
            if moving { defaults.set(true, forKey: RenameUpgrade.pendingKey) }
            try StubTickerRegistrar(status: before, registers: after)
                .registerNoting(in: defaults, now: now)
            return TickerWakeCheck.registeredAt(defaults)
        }
        XCTAssertEqual(try noted(.notRegistered, .enabled), now)
        XCTAssertEqual(try noted(.enabled, .enabled), now, "none recorded yet")
        XCTAssertEqual(try noted(.enabled, .enabled, recorded: earlier), earlier)
        XCTAssertEqual(
            try noted(.notRegistered, .enabled, recorded: earlier), now, "turned on again")
        XCTAssertEqual(
            try noted(.notRegistered, .enabled, recorded: earlier, moving: true), earlier,
            "the pair, or a register retried after one that failed")
        XCTAssertEqual(try noted(.notRegistered, .enabled, moving: true), now)
        XCTAssertEqual(
            try noted(.enabled, .enabled, recorded: now.addingTimeInterval(3_600)), now,
            "a clock set back")
        XCTAssertNil(try noted(.unavailable, .unavailable))
        XCTAssertNil(try noted(.notRegistered, .requiresApproval))
    }

    func testTheReadingCountsFromTheNotedRegistration() {
        let defaults = AppSupport.defaults
        let saved = defaults.object(forKey: TickerWakeCheck.registeredKey)
        defer { defaults.set(saved, forKey: TickerWakeCheck.registeredKey) }
        var state = TickState()
        state.lastWake = now.addingTimeInterval(-3_600)
        var policy = AutomationPolicy()
        policy.isManaged = true
        func verdict() -> TickerWakeCheck.Verdict {
            TickerWakeCheck.reading(
                registrar: StubTickerRegistrar(status: .enabled), state: state,
                storeURL: URL(fileURLWithPath: "/nonexistent/schedules.json"), blocked: nil,
                now: now, policy: policy, lockHeld: false).verdict
        }
        defaults.removeObject(forKey: TickerWakeCheck.registeredKey)
        XCTAssertEqual(verdict(), .silent)
        defaults.set(now.addingTimeInterval(-60), forKey: TickerWakeCheck.registeredKey)
        XCTAssertEqual(verdict(), .quiet)
    }
}
