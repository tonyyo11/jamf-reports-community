import Foundation
import Synchronization

/// Asks macOS not to idle-sleep while a collect, report, backup, scheduled run or command is
/// going, so a Mac that is awake when an overnight run starts does not doze partway through.
/// It asks for nothing else: the display may sleep, and it neither wakes a sleeping Mac nor
/// stops a lid-close sleep (a wake is the admin's `pmset repeat`, outside the app).
///
/// Runs nest (a report run holds it and the collect inside asks again), so the system is asked
/// once, by the first `begin`, and released once, by the last `end`. A site pairs its `begin`
/// with an `end` in a `defer`, so a throw, a cancel and a timeout all release it; a process that
/// exits releases it too. Each process asks for its own, so the app and the background item
/// can each hold the Mac awake.
enum RunActivity {
    /// What macOS is asked; a test swaps it to count the calls.
    struct Backend: Sendable {
        let begin: @Sendable (_ reason: String) -> Void
        let end: @Sendable () -> Void

        /// `ProcessInfo.beginActivity(options:reason:)` (macOS 10.9 and later) with
        /// `.idleSystemSleepDisabled` alone: not `.userInitiated`, nothing that keeps the display
        /// on, and no sudden or automatic termination change. The reason shows in
        /// `pmset -g assertions`.
        static let system: Backend = {
            let token = Mutex<(any NSObjectProtocol)?>(nil)
            return Backend(
                begin: { reason in
                    // The token never leaves the lock, so nothing non-Sendable crosses it. A
                    // begin over a live token ends that one first rather than leak it.
                    token.withLock {
                        if let live = $0 { ProcessInfo.processInfo.endActivity(live) }
                        $0 = ProcessInfo.processInfo.beginActivity(
                            options: .idleSystemSleepDisabled, reason: reason)
                    }
                },
                end: {
                    token.withLock {
                        guard let live = $0 else { return }
                        ProcessInfo.processInfo.endActivity(live)
                        $0 = nil
                    }
                })
        }()
    }

    private struct State {
        var depth = 0
        var backend = Backend.system
    }

    private static let state = Mutex(State())

    /// Injectable so a test counts the calls; restore it at teardown.
    static var backend: Backend {
        get { state.withLock { $0.backend } }
        set { state.withLock { $0.backend = newValue } }
    }

    /// Starts one run. `run` names its kind in plain English ("Collect"); the reason carries
    /// nothing else, since it shows in `pmset -g assertions`: no workspace, login or path.
    static func begin(_ run: String) {
        state.withLock { state in
            state.depth += 1
            if state.depth == 1 { state.backend.begin("\(run) in progress") }
        }
    }

    /// Ends the run `begin` started; the last one releases the system.
    static func end() {
        state.withLock { state in
            guard state.depth > 0 else {
                assertionFailure("RunActivity.end without a matching begin")
                return
            }
            state.depth -= 1
            if state.depth == 0 { state.backend.end() }
        }
    }
}
