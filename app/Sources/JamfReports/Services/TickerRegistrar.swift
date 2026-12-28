import Foundation
import Synchronization
import ServiceManagement

/// What Login Items › "Allow in the Background" says about our one agent.
enum TickerStatus: String, Sendable, Equatable {
    case enabled, requiresApproval, notRegistered
    /// No bundled plist (a `swift run` / dev binary) — registration cannot apply.
    case unavailable

    var isRunning: Bool { self == .enabled }
}

/// A Login Items call from a command line run. `SMAppService` has no timeout and its calls
/// cannot be cancelled, so the call goes on a thread of its own and the caller stops waiting
/// after `seconds`; a call that never answers is left on its thread, which does not keep the
/// process from exiting.
enum LoginItemsCall {
    static let limit: TimeInterval = 20

    /// `body`'s result, or nil when it had not answered in time.
    static func run<T: Sendable>(
        within seconds: TimeInterval = limit, _ body: @escaping @Sendable () -> T
    ) -> T? {
        let result = Mutex<T?>(nil)
        let answered = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let value = body()
            result.withLock { $0 = value }
            answered.signal()
        }
        guard answered.wait(timeout: .now() + seconds) == .success else { return nil }
        return result.withLock { $0 }
    }
}

/// Seam over `SMAppService` so the tick loop, `WorkspaceStore` and the health
/// inputs run against a stub; the real calls are exercised only by a beta.
protocol TickerRegistrar: Sendable {
    func register() throws
    func unregister() throws
    var status: TickerStatus { get }
    func openLoginItems()
}

extension TickerRegistrar {
    /// Registers, and notes the registration time, which silence is counted from
    /// (`TickerWakeCheck`): when none is recorded, or when the item became enabled and the app
    /// was not moving its own record (`RenameUpgrade` unregisters and registers again, which
    /// must not start the count again). A time already there is otherwise kept: every command
    /// registers, and an item stuck unavailable is registered again by each one.
    func registerNoting(
        in defaults: UserDefaults = AppSupport.defaults, now: Date = Date()
    ) throws {
        let before = status
        try register()
        guard status == .enabled else { return }
        if let noted = TickerWakeCheck.registeredAt(defaults), noted <= now,
           before == .enabled || defaults.bool(forKey: RenameUpgrade.pendingKey) {
            return
        }
        defaults.set(now, forKey: TickerWakeCheck.registeredKey)
    }
}

struct SMAppServiceRegistrar: TickerRegistrar {
    static let plistName = "com.github.tonyyo11.jamf-reports-community.tick.plist"

    /// True only for a real .app that ships the agent plist.
    ///
    /// Derived from the RESOLVED executable path, not `Bundle.main.bundleURL`:
    /// the included CLI is normally reached through the `/usr/local/bin`
    /// symlink `CLIInstaller` writes, and there `bundleURL` is `/usr/local/bin`
    /// — so registration would be skipped on exactly the headless hosts that
    /// need it. Resolving the symlink lands back inside the real bundle.
    static func isBundled(
        executableURL: URL? = Bundle.main.executableURL?.resolvingSymlinksInPath(),
        fileManager: FileManager = .default
    ) -> Bool {
        guard let executableURL else { return false }
        let bundle = executableURL
            .deletingLastPathComponent()   // Contents/MacOS
            .deletingLastPathComponent()   // Contents
            .deletingLastPathComponent()   // Junco.app
        return isBundled(bundleURL: bundle, fileManager: fileManager)
    }

    /// The bundle-shaped check itself, kept as its own seam so a test can drive
    /// it without building a `Contents/MacOS` tree.
    static func isBundled(bundleURL: URL, fileManager: FileManager = .default) -> Bool {
        guard bundleURL.pathExtension == "app" else { return false }
        let plist = bundleURL.appendingPathComponent(
            "Contents/Library/LaunchAgents/\(plistName)")
        return fileManager.fileExists(atPath: plist.path)
    }

    nonisolated static func map(_ status: SMAppService.Status) -> TickerStatus {
        switch status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .unavailable
        @unknown default: .notRegistered
        }
    }

    private var service: SMAppService { SMAppService.agent(plistName: Self.plistName) }

    func register() throws {
        guard Self.isBundled() else { return }
        guard !RenameUpgrade.startedFromOldName(executable: Bundle.main.executableURL) else {
            throw OldNameStart()
        }
        try service.register()
    }

    func unregister() throws {
        guard Self.isBundled() else { return }
        try service.unregister()
    }

    var status: TickerStatus {
        Self.isBundled() ? Self.map(service.status) : .unavailable
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}

/// Reaches the log and the command line, never a screen, so it stays English.
struct OldNameStart: LocalizedError {
    var errorDescription: String? {
        "this run was started by the old app name. Open the app from Applications."
    }
}

/// Test double; a mutex guards its state.
final class StubTickerRegistrar: TickerRegistrar, Sendable {
    private struct State {
        var status: TickerStatus
        var registerCalls = 0
        var unregisterCalls = 0
        var registerError: (any Error)?
    }
    private let state: Mutex<State>
    private let registers: TickerStatus

    /// `registers` is what a successful `register()` leaves the item reading.
    init(status: TickerStatus = .enabled, registers: TickerStatus = .enabled) {
        state = Mutex(State(status: status))
        self.registers = registers
    }

    var status: TickerStatus {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }
    var registerCalls: Int { state.withLock { $0.registerCalls } }
    var unregisterCalls: Int { state.withLock { $0.unregisterCalls } }
    var registerError: Error? {
        get { state.withLock { $0.registerError } }
        set { state.withLock { $0.registerError = newValue } }
    }

    func register() throws {
        try state.withLock { state in
            state.registerCalls += 1
            if let e = state.registerError { throw e }
            state.status = registers
        }
    }

    func unregister() throws {
        state.withLock { $0.unregisterCalls += 1; $0.status = .notRegistered }
    }

    func openLoginItems() {}
}
