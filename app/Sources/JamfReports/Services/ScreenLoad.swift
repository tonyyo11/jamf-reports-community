import Foundation

/// The off-main read the snapshot screens share, in `OverviewLiveDataLoader`'s shape: the
/// read runs in the view's `.task(id:)`, and a result that task no longer wants is dropped.
enum ScreenLoad {
    /// True when the lists on screen were read for another profile or demo mode and must go
    /// before the next read lands; a reload of the same source keeps them.
    static func mustClear(loadedSource: String?, current: String) -> Bool {
        loadedSource != current
    }

    /// Runs `read` off the main actor, in the caller's task. nil when that task was cancelled
    /// (the id changed: profile, demo mode or a reload) or `stillCurrent` is false once the
    /// read returns, because the refresh paths and a profile switch can outrun the
    /// cancellation. The only error `read` can end with is `CancellationError`.
    @MainActor
    static func paint<T: Sendable>(
        stillCurrent: @MainActor () -> Bool,
        read: @escaping @Sendable () -> T
    ) async -> T? {
        let value: T
        do { value = try await offMain(read) } catch { return nil }
        guard !Task.isCancelled, stillCurrent() else { return nil }
        return value
    }

    /// The saved fleet scope a screen counts and captions under, read off the main actor. nil
    /// when the screen's task was cancelled or `stillCurrent` is false once the read returns:
    /// the profile or demo mode moved on while the file was read, and another workspace's
    /// scope must not become this screen's note. The scope is the one read every screen makes
    /// (`WorkspaceStore.fleetScopeForDevices`).
    @MainActor
    static func scope(
        of workspace: WorkspaceStore, stillCurrent: @MainActor () -> Bool
    ) async -> FleetScope? {
        let scope = await workspace.fleetScopeForDevices()
        guard !Task.isCancelled, stillCurrent() else { return nil }
        return scope
    }

    private nonisolated static func offMain<T: Sendable>(
        _ read: @Sendable () -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let value = AppLogger.signpost("Screen load") { read() }
        try Task.checkCancellation()
        return value
    }
}

/// Latest-started wins, for a screen whose reads of one source can overlap: its `.task(id:)` and
/// a reload started from an `onChange`, a notification or a callback. Each read takes a ticket
/// before it starts and paints only while no later read has started, so an older read that
/// finishes last never replaces a newer one. A class, so taking a ticket does not redraw.
@MainActor
final class ReadSequence {
    private var latest = 0

    func begin() -> Int {
        latest += 1
        return latest
    }

    func isLatest(_ ticket: Int) -> Bool { ticket == latest }
}

/// A reload asked for while the screen's own load runs. The load may have read the source before
/// the change that asked, so the ask is kept and run once the load lands, not dropped.
struct PendingReload {
    private var isPending = false

    /// True when the reload runs now; false when it was kept for `take`.
    mutating func request(whileLoading: Bool) -> Bool {
        if whileLoading { isPending = true }
        return !whileLoading
    }

    /// Whether a reload was kept; clears it.
    mutating func take() -> Bool {
        defer { isPending = false }
        return isPending
    }
}
