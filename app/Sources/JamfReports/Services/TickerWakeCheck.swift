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

    /// What is wrong, if anything. `noEvidence` is no stamp and no schedule file to date: only
    /// the window, which has watched, may warn on it. The rule is a table in
    /// docs/architecture/app-architecture.md, "Background item".
    enum Verdict: Hashable, Sendable {
        case quiet, noEvidence, silent, notAllowed, notRegistered, unreadable
        /// The named file of the tick's record cannot be written.
        case notWritable(String)
        case schedulesUnreadable, noAnswer

        /// `check --json`'s `reason`: stable and English, nil where there is no finding.
        var reason: String? {
            switch self {
            case .quiet, .noEvidence: nil
            case .silent: "not_starting"
            case .notAllowed: "not_allowed"
            case .notRegistered: "not_registered"
            case .unreadable: "record_unreadable"
            case .notWritable: "record_not_writable"
            case .schedulesUnreadable: "schedules_unreadable"
            case .noAnswer: "login_items_no_answer"
            }
        }

        /// What is wrong, as Config Doctor, `check` and the window say it.
        var detail: String? {
            switch self {
            case .quiet, .noEvidence: nil
            case .silent: L("Scheduled runs are not starting.")
            case .notAllowed: L("""
                Scheduled runs are not starting, and \(ProductName.display) is not allowed to \
                run in the background.
                """)
            case .notRegistered:
                L("Scheduled runs are not starting: the background item is not set up.")
            case .unreadable: L("The record of the last background run cannot be read.")
            case .notWritable(let file):
                L("\(file) cannot be written, so background runs are not recorded.")
            case .schedulesUnreadable:
                L("schedules.json could not be read, so scheduled runs cannot be checked.")
            case .noAnswer:
                L("Login Items did not answer, so the background item cannot be checked.")
            }
        }

        /// What to do about it; nil where the app has nothing to advise, so never "restart"
        /// for an item that may be running.
        var fix: String? {
            switch self {
            case .silent: L("Restart this Mac, then open \(ProductName.display).")
            case .notAllowed: L("""
                Turn it on under Login Items › Allow in the Background (Login Items may list \
                it as \(ProductName.listedName)).
                """)
            case .notRegistered: L("""
                Open \(ProductName.display). If this stays, check that \(ProductName.display) is \
                on under Login Items › Allow in the Background, then restart this Mac.
                """)
            default: nil
            }
        }

        /// `detail` and `fix` in one line, for the window.
        var sentence: String { [detail, fix].compactMap { $0 }.joined(separator: " ") }

        /// Said by the window only after it has watched it (`TickerSilenceWatch`). An item
        /// that is not registered or not allowed by status is said at once, by its own issue.
        var isWatched: Bool {
            switch self {
            case .noEvidence, .silent, .notRegistered, .notWritable: true
            default: false
            }
        }
    }

    /// Silence is counted from the latest of: the last wake (`lastTick` while none is recorded,
    /// as after an upgrade or when a 2.x run saved the file), the last wake a run holding the
    /// lock turned away, and the item's registration time. A stamp in the future is a clock
    /// set back and counts as absent. A schedule file newer than `staleAfter` has had no chance
    /// to be woken for.
    /// An item that is off is decided before any stamp: nothing that ran before it was turned
    /// off says it runs now.
    static func verdict(
        status: TickerStatus, state: TickState?, storeModified: Date?, now: Date,
        blocked: Date? = nil, wantsTicker: Bool = true, registered: Date? = nil,
        lockHeld: Bool = false, bundled: Bool = true, unwritable: String? = nil
    ) -> Verdict {
        guard wantsTicker, status != .unavailable || bundled else { return .quiet }
        if status == .requiresApproval { return .notAllowed }
        // A registration under way holds the lock and reads as not registered for a moment.
        if status == .notRegistered { return lockHeld ? .quiet : .notRegistered }
        guard let state else { return .unreadable }
        // launchd skips a firing while the job runs, so a long run stamps nothing after its start.
        guard !lockHeld else { return .quiet }
        let stored = past(storeModified, now)
        if let stored, now.timeIntervalSince(stored) <= staleAfter { return .quiet }
        let since = newest(state: state, blocked: blocked, registered: registered, now: now)
        if let since, now.timeIntervalSince(since) <= staleAfter { return .quiet }
        if let unwritable { return .notWritable(unwritable) }
        // `unavailable` here is Login Items' "not found": bundled, and not set up as far as
        // it knows. It is judged by the stamps as an enabled item is.
        guard status == .enabled else { return .notRegistered }
        return since == nil && stored == nil ? .noEvidence : .silent
    }

    /// The name of the file of the tick's record that cannot be written, or nil. It only asks.
    /// shortcut: a full disk or a failed atomic replace is not seen; telling those apart needs
    /// a record the tick writes elsewhere.
    static func unwritableFile(
        state: URL = TickState.defaultURL, lock: URL = TickLock.defaultURL
    ) -> String? {
        let manager = FileManager.default
        let folder = state.deletingLastPathComponent()
        for (url, named) in [(state, state), (lock, lock), (folder, state)]
        where manager.fileExists(atPath: url.path) && !manager.isWritableFile(atPath: url.path) {
            return named.lastPathComponent
        }
        return nil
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
        lockHeld: Bool = false, bundled: Bool = true, unwritable: String? = nil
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
            lockHeld: lockHeld, bundled: bundled, unwritable: unwritable)
        switch said {
        case .quiet, .noEvidence:
            return "\(prefix), \(wake ?? "no wake recorded yet")"
        case .unreadable:
            return "[warn] \(prefix); the record of the last background run cannot be read"
        case .notWritable(let file):
            return "[warn] \(prefix); \(file) cannot be written, so background runs are not "
                + "recorded"
        case .notRegistered:
            return "[warn] \(prefix), \(none); open \(ProductName.display); if this stays, check "
                + "that \(ProductName.display) is on under Login Items › Allow in the Background, "
                + "then restart this Mac"
        case .schedulesUnreadable, .noAnswer:
            // `reading` writes these two: they are about what it could not read.
            return prefix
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
    /// line to print. A status read that does not answer within `seconds` is "cannot be
    /// checked" wherever something is wanted, or may be.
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
        bundled: Bool = SMAppServiceRegistrar.isBundled(),
        unwritable: String? = unwritableFile()
    ) -> (verdict: Verdict, line: String) {
        let stored: [ScheduleRecord]
        let storeError: Error?
        do {
            stored = try ScheduleStore(url: storeURL).read()
            storeError = nil
        } catch {
            stored = []
            storeError = error
        }
        let wants = WorkspaceStore.wantsTicker(policy: policy, hasHandBuilt: !stored.isEmpty)
        // `schedules list` prints this line after its table: a Login Items call that never
        // answers must not hold the command (`LoginItemsCall`).
        guard let status = LoginItemsCall.run(within: seconds, { registrar.status }) else {
            let said = "ticker: Login Items did not answer in \(Int(seconds)) s"
            return wants || storeError != nil
                ? (.noAnswer, "[warn] \(said)") : (.quiet, said)
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: storeURL.path))?[
            .modificationDate] as? Date
        let judged = verdict(
            status: status, state: state, storeModified: modified, now: now,
            blocked: blocked, wantsTicker: wants, registered: registered,
            lockHeld: lockHeld, bundled: bundled, unwritable: unwritable)
        if let storeError {
            let cannot = "[warn] ticker: \(status.rawValue); \(storeError.englishDescription)"
            // With no bundled item there is nothing to check; the line still names the file.
            guard status != .unavailable || bundled else { return (.quiet, cannot) }
            // Whether anything is wanted is unknown, or the rule would have said nothing.
            if !wants || judged == .quiet { return (.schedulesUnreadable, cannot) }
        }
        return (
            judged,
            line(
                status: status, state: state, storeModified: modified, now: now,
                blocked: blocked, wantsTicker: wants, registered: registered,
                lockHeld: lockHeld, bundled: bundled, unwritable: unwritable))
    }
}
