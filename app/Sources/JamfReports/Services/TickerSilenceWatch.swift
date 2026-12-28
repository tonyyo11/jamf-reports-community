import Foundation

/// The window's own watch over a silent background item. The stamps alone cannot tell a stuck
/// item from a Mac that just woke or just started, so a window acts on silence only after it has
/// seen it for `TickerWakeCheck.staleAfter` while the Mac was awake.
struct TickerSilenceWatch: Sendable {
    private var start: (awake: SuspendingClock.Instant, wall: ContinuousClock.Instant)?
    private var newest: Date?

    /// The verdict to act on, and whether this call began a watch, so the caller can look again
    /// when it ends. `newest` is the latest sign of life; a newer one starts over, as a sleep
    /// does: the wall clock runs on through it and the awake one does not.
    mutating func observe(
        _ verdict: TickerWakeCheck.Verdict, newest: Date?,
        awake: SuspendingClock.Instant = SuspendingClock().now,
        wall: ContinuousClock.Instant = ContinuousClock().now
    ) -> (verdict: TickerWakeCheck.Verdict, began: Bool) {
        guard verdict == .silent || verdict == .noEvidence else {
            start = nil
            // Not being allowed is said at once by the "disabled" issue, and an unreadable
            // record does not get better by waiting.
            return (verdict == .unreadable ? .unreadable : .quiet, false)
        }
        if let start, self.newest == newest {
            let watched = awake - start.awake
            if wall - start.wall - watched < .seconds(60) {
                let long = watched >= .seconds(TickerWakeCheck.staleAfter)
                return (long ? verdict : .quiet, false)
            }
        }
        start = (awake, wall)
        self.newest = newest
        return (.quiet, true)
    }
}
