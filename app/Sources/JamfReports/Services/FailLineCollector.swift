import Synchronization

/// Thread-safe collector for `.fail`-level LogLines produced by `runDeviceDetailProcess`.
/// Captured into the `@Sendable` `onLine` closure; read back on MainActor after the
/// await returns. Mirrors the `LogLineCollector` pattern from CLIBridgeCodesignGateTests.
final class FailLineCollector: Sendable {
    private let first = Mutex<String?>(nil)

    func capture(_ line: CLIBridge.LogLine) {
        guard line.level == .fail else { return }
        first.withLock { if $0 == nil { $0 = line.text } }
    }

    func firstFail() -> String? { first.withLock { $0 } }
}
