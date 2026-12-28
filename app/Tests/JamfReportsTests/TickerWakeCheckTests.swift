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
        registered: TimeInterval? = nil, lockHeld: Bool = false, bundled: Bool = true
    ) -> TickerWakeCheck.Verdict {
        TickerWakeCheck.verdict(
            status: status, state: state, storeModified: store.map(ago), now: now,
            blocked: blocked.map(ago), wantsTicker: wanted, registered: registered.map(ago),
            lockHeld: lockHeld, bundled: bundled)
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

    func testWhatTheItemMayDoDecidesTheAnswer() {
        for status in [TickerStatus.requiresApproval, .notRegistered] {
            XCTAssertEqual(verdict(state(wake: 3_600), status: status), .notAllowed)
            XCTAssertEqual(verdict(state(wake: 100), status: status), .quiet)
            XCTAssertEqual(verdict(status: status, store: nil), .quiet)
        }
        XCTAssertEqual(verdict(state(wake: 3_600), status: .unavailable), .silent)
        XCTAssertEqual(
            verdict(state(wake: 3_600), status: .unavailable, bundled: false), .quiet)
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

    /// Silence counts from the day the item was last made enabled. A call that changes nothing
    /// must note nothing: an item stuck unavailable is registered again by every command.
    func testARegistrationIsNotedOnlyWhenTheItemBecomesEnabled() throws {
        func noted(_ before: TickerStatus, _ after: TickerStatus) throws -> Date? {
            let defaults = try XCTUnwrap(
                InMemoryDefaults(suiteName: "wake-check-\(UUID().uuidString)"))
            try StubTickerRegistrar(status: before, registers: after)
                .registerNoting(in: defaults, now: now)
            return TickerWakeCheck.registeredAt(defaults)
        }
        XCTAssertEqual(try noted(.notRegistered, .enabled), now)
        XCTAssertNil(try noted(.enabled, .enabled))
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
