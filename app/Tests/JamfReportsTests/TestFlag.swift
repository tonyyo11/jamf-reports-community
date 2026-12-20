import Foundation

/// A flag one task raises and another waits for. `wait` is bounded: a child that ended before it
/// raised the flag fails the test with `TimedOut` instead of hanging the run, so a hold a test
/// keeps open until the flag is raised never polls for ever. Tests that need this share it
/// rather than declare their own.
final class TestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isSet: Bool { lock.withLock { raised } }
    func set() { lock.withLock { raised = true } }

    struct TimedOut: Error {}

    /// Waits for the flag, and throws at `limit` instead of polling for ever: a child that ended
    /// before it raised the flag fails the test rather than hanging it.
    func wait(limit: Duration = .seconds(60)) async throws {
        let end = ContinuousClock.now + limit
        while !isSet {
            guard ContinuousClock.now < end else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
