import Foundation

/// The one rule for "the background item has stopped running scheduled work", shared by every
/// reader. `SMAppService.status` can say enabled while launchd never starts the agent, so the
/// evidence is the tick's own stamps (`TickState.lastWake`, `lastTick`), not the status.
enum TickerWakeCheck {
    /// Two `StartInterval`s (300 s each): a working agent has woken inside this.
    static let staleAfter: TimeInterval = 600
    static let registeredKey = "tickerRegisteredAt"

    /// When the item was last made enabled on this Mac, or nil.
    static func registeredAt(_ defaults: UserDefaults = AppSupport.defaults) -> Date? {
        defaults.object(forKey: registeredKey) as? Date
    }

    /// `noEvidence` is no stamp and no schedule file to date: only the window, which has
    /// watched, may warn on it. `notAllowed` is silence that Login Items explains.
    enum Verdict: Equatable, Sendable { case quiet, noEvidence, silent, notAllowed, unreadable }

    /// Silence is counted from the latest of: the last wake (`lastTick` while none is recorded,
    /// as after an upgrade or when a 2.x run saved the file), the last wake a run holding the
    /// lock turned away, and the item's last new registration. A stamp in the future is a clock
    /// set back and counts as absent. A schedule file newer than `staleAfter` has had no chance
    /// to be woken for.
    static func verdict(
        status: TickerStatus, state: TickState?, storeModified: Date?, now: Date,
        blocked: Date? = nil, wantsTicker: Bool = true, registered: Date? = nil,
        lockHeld: Bool = false, bundled: Bool = true
    ) -> Verdict {
        guard wantsTicker else { return .quiet }
        guard let state else { return .unreadable }
        // launchd skips a firing while the job runs, so a long run stamps nothing after its start.
        guard !lockHeld, status != .unavailable || bundled else { return .quiet }
        let allowed = status == .enabled || status == .unavailable
        let stored = past(storeModified, now)
        if let stored, now.timeIntervalSince(stored) <= staleAfter { return .quiet }
        if let since = newest(state: state, blocked: blocked, registered: registered, now: now) {
            guard now.timeIntervalSince(since) > staleAfter else { return .quiet }
        } else if stored == nil {
            return allowed ? .noEvidence : .quiet
        }
        return allowed ? .silent : .notAllowed
    }

    /// The latest sign that the item works.
    static func newest(state: TickState?, blocked: Date?, registered: Date?, now: Date) -> Date? {
        guard let state else { return nil }
        let wake = past(state.lastWake, now) ?? past(state.lastTick, now)
        return [wake, past(blocked, now), past(registered, now)].compactMap { $0 }.max()
    }

    private static func past(_ stamp: Date?, _ now: Date) -> Date? {
        stamp.flatMap { $0 <= now ? $0 : nil }
    }

    /// The tick's stamps, or nil when a file is there and cannot be read or decoded.
    /// `TickState.load` reads both as empty, which here would read as "never woke".
    static func readState(at url: URL = TickState.defaultURL) -> TickState? {
        do {
            return try TickState.decode(BoundedFile.read(url, limit: stateLimit))
        } catch BoundedFile.Failure.unreadable(let code) where code == ENOENT {
            return TickState()
        } catch {
            return nil
        }
    }

    /// Far past what the tick writes: a few stamps for each schedule.
    private static let stateLimit = 4 * 1024 * 1024

    /// The one `ticker:` line, without a newline; `[warn]` where `verdict` finds something.
    static func line(
        status: TickerStatus, state: TickState?, storeModified: Date?, now: Date,
        blocked: Date? = nil, wantsTicker: Bool = true, registered: Date? = nil,
        lockHeld: Bool = false, bundled: Bool = true
    ) -> String {
        let prefix = "ticker: \(status.rawValue)"
        guard wantsTicker else { return prefix }
        // Only what the item itself stamped is called a wake.
        let recorded = [state?.lastWake, blocked].compactMap { past($0, now) }.max()
        let wake = recorded.map { "last wake \($0.formatted(.iso8601))" }
        let none = wake ?? "no wake recorded"
        let said = verdict(
            status: status, state: state, storeModified: storeModified, now: now,
            blocked: blocked, wantsTicker: wantsTicker, registered: registered,
            lockHeld: lockHeld, bundled: bundled)
        switch said {
        case .quiet, .noEvidence:
            return "\(prefix), \(wake ?? "no wake recorded yet")"
        case .unreadable:
            return "[warn] \(prefix); the record of the last background run cannot be read"
        case .silent:
            return "[warn] \(prefix), \(none); restart this Mac, then open \(ProductName.display)"
        case .notAllowed:
            return "[warn] \(prefix), \(none); turn on \(ProductName.display) under Login Items "
                + "› Allow in the Background"
        }
    }

    /// Prints the line to stderr, so `schedules list`'s stdout stays what scripts read.
    static func report() {
        CLIRun.write(reading().line + "\n", to: .standardError)
    }

    /// The rule over this Mac's files and Login Items, for the command line: the verdict and the
    /// line to print. A status read that does not answer within `seconds` warns whatever is
    /// wanted: the stamps say nothing about a Login Items service that is not answering.
    static func reading(
        registrar: any TickerRegistrar = SMAppServiceRegistrar(),
        waitingUpTo seconds: TimeInterval = LoginItemsCall.limit,
        state: TickState? = readState(),
        storeURL: URL = ScheduleStore.defaultURL,
        blocked: Date? = TickLock.latestBlocked(),
        now: Date = Date(),
        policy: AutomationPolicy = AutomationPolicy.current(),
        registered: Date? = registeredAt(),
        // Not `CLIBridge.tickLock`, which is main-actor state: `report` runs from a `defer`.
        lockHeld: Bool = TickLock(url: TickLock.defaultURL).isHeldByAnotherLiveProcess(),
        bundled: Bool = SMAppServiceRegistrar.isBundled()
    ) -> (verdict: Verdict, line: String) {
        // `schedules list` prints this line after its table: a Login Items call that never
        // answers must not hold the command (`LoginItemsCall`).
        guard let status = LoginItemsCall.run(within: seconds, { registrar.status }) else {
            return (.quiet, "[warn] ticker: Login Items did not answer in \(Int(seconds)) s")
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: storeURL.path))?[
            .modificationDate] as? Date
        let stored: [ScheduleRecord]
        do {
            stored = try ScheduleStore(url: storeURL).read()
        } catch {
            return (.quiet, "[warn] ticker: \(status.rawValue); \(error.englishDescription)")
        }
        let wants = WorkspaceStore.wantsTicker(policy: policy, hasHandBuilt: !stored.isEmpty)
        return (
            verdict(
                status: status, state: state, storeModified: modified, now: now,
                blocked: blocked, wantsTicker: wants, registered: registered,
                lockHeld: lockHeld, bundled: bundled),
            line(
                status: status, state: state, storeModified: modified, now: now,
                blocked: blocked, wantsTicker: wants, registered: registered,
                lockHeld: lockHeld, bundled: bundled))
    }
}
