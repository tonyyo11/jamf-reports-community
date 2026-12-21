import Foundation

/// The CLI's read on whether the background item has woken lately. `SMAppService.status` can
/// say enabled while launchd never starts the agent, so the evidence is the tick's own stamps
/// (`TickState.lastWake`, `lastTick`), not the status.
enum TickerWakeCheck {
    /// Two `StartInterval`s (300 s each): a working agent has woken inside this.
    static let staleAfter: TimeInterval = 600

    /// The one `ticker:` line, without a newline. `[warn]` only when a ticker is wanted, no wake
    /// came within `staleAfter`, and the evidence below says the item is silent. A wake is the
    /// later of `TickState.lastWake` and `blocked`.
    ///
    /// | `schedules.json` | silent when |
    /// |---|---|
    /// | present | older than `staleAfter`, and a wake is recorded or `lastTick` is nil or stale |
    /// | absent | a wake and a `lastTick` are both recorded (`lastTick`'s age is not read) |
    ///
    /// `lastTick` stands in for a wake only while none is recorded, since an upgrade leaves
    /// `lastWake` nil on a working agent and a Run now stamps `lastTick` without the agent. A
    /// Mac with managed schedules only has no store to date, so with no wake recorded it never
    /// warns.
    /// `blocked` is the latest wake a run holding the lock turned away (`.tick.blocked`), which
    /// stamps neither: during a long collect it is the wake. With `wantsTicker` false (no managed
    /// policy and no hand-built schedule, as `WorkspaceStore.wantsTicker`) a silent ticker is no
    /// fault, so there is no warning; removing the last schedule does not unregister it.
    static func line(
        status: TickerStatus, state: TickState, storeModified: Date?, now: Date,
        blocked: Date? = nil, wantsTicker: Bool = true
    ) -> String {
        func stale(_ stamp: Date?) -> Bool {
            stamp.map { now.timeIntervalSince($0) > staleAfter } ?? true
        }
        let prefix = "ticker: \(status.rawValue)"
        guard wantsTicker else { return prefix }
        let lastWake = [state.lastWake, blocked].compactMap { $0 }.max()
        let wake = lastWake.map { "last wake \($0.formatted(.iso8601))" }
        if let wake, !stale(lastWake) { return "\(prefix), \(wake)" }
        let silent: Bool
        if let storeModified {
            silent = (lastWake != nil || stale(state.lastTick))
                && now.timeIntervalSince(storeModified) > staleAfter
        } else {
            silent = lastWake != nil && state.lastTick != nil
        }
        guard silent else { return "\(prefix), \(wake ?? "no wake recorded yet")" }
        return "[warn] \(prefix), \(wake ?? "no wake recorded"); log out and in, or restart, "
            + "so macOS starts the background item"
    }

    /// Prints `text` to stderr, so `schedules list`'s stdout stays what scripts read.
    static func report() {
        CLIRun.write(text() + "\n", to: .standardError)
    }

    /// The line for the stored schedules and the policy: it warns only where a ticker is wanted.
    /// A status read that does not answer within `seconds` warns whatever is wanted: the stamps
    /// say nothing about a Login Items service that is not answering.
    static func text(
        registrar: any TickerRegistrar = SMAppServiceRegistrar(),
        waitingUpTo seconds: TimeInterval = LoginItemsCall.limit,
        state: TickState = TickState.load(),
        storeURL: URL = ScheduleStore.defaultURL,
        blocked: Date? = TickLock.latestBlocked(),
        now: Date = Date(),
        policy: AutomationPolicy = AutomationPolicy.current()
    ) -> String {
        // `schedules list` prints this line after its table: a Login Items call that never
        // answers must not hold the command (`LoginItemsCall`).
        guard let status = LoginItemsCall.run(within: seconds, { registrar.status }) else {
            return "[warn] ticker: Login Items did not answer in \(Int(seconds)) s"
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: storeURL.path))?[
            .modificationDate] as? Date
        let stored: [ScheduleRecord]
        do {
            stored = try ScheduleStore(url: storeURL).read()
        } catch {
            return "[warn] ticker: \(status.rawValue); \(error.englishDescription)"
        }
        let wants = WorkspaceStore.wantsTicker(
            policy: policy, hasHandBuilt: !stored.isEmpty)
        return line(
            status: status, state: state, storeModified: modified, now: now,
            blocked: blocked, wantsTicker: wants)
    }
}
