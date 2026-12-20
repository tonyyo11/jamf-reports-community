import Foundation
import XCTest
@testable import JamfReports

@MainActor
final class DefaultCLIExecutorTimeoutTests: XCTestCase {

    private func stubURL() throws -> URL {
        let dir = try SleepingCLIStub.makeTempDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try SleepingCLIStub.make(in: dir)
    }

    func test_defaultTimeoutIsSixtySeconds() {
        XCTAssertEqual(DefaultCLIExecutor.defaultTimeout, 60)
        XCTAssertEqual(DefaultCLIExecutor(bridge: CLIBridge()).timeout, 60)
    }

    /// A stalled command fails with the executor's usual error shape and names the limit.
    func test_stalledCommandThrowsNonZeroExitNamingTheTimeout() async throws {
        let executor = DefaultCLIExecutor(
            bridge: CLIBridge(), timeout: 1, _testExecutable: try stubURL()
        )
        let started = Date()
        do {
            _ = try await executor.execute(.proHelp)
            XCTFail("a stalled command must throw")
        } catch let CLIExecutorError.nonZeroExit(code, stderr) {
            XCTAssertEqual(code, CLIBridge.exitCodeTimedOut)
            XCTAssertTrue(stderr.contains("did not answer within 1 s"), "stderr: \(stderr)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    /// The per-call limit wins over the executor's own.
    func test_perCallTimeoutOverridesTheExecutorDefault() async throws {
        let executor = DefaultCLIExecutor(bridge: CLIBridge(), _testExecutable: try stubURL())
        let started = Date()
        do {
            _ = try await executor.execute(.configList, timeout: 1)
            XCTFail("a stalled command must throw")
        } catch let CLIExecutorError.nonZeroExit(code, stderr) {
            XCTAssertEqual(code, CLIBridge.exitCodeTimedOut)
            XCTAssertTrue(stderr.contains("within 1 s"), "stderr: \(stderr)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20,
                          "returned at the per-call limit, not the 60 s default")
    }

    /// What `runAndCapture` throws before a launch (an unsigned binary, no binary, an update in
    /// progress) reaches the doctor through `shown`, so each text is in the app's language.
    func test_theLaunchRefusalsAreInTheAppsLanguage() {
        let marker = "\u{27E6}"
        for error in [CLIBridgeError.codesignRejected, .executableNotFound, .toolUpdateInProgress] {
            let shown = Localization.$isPseudo.withValue(true) { error.localizedDescription }
            XCTAssertTrue(shown.contains(marker), "\(error) is English on a screen: \(shown)")
            XCTAssertFalse(error.englishDescription.contains(marker), "\(error)")
        }
    }

    /// A command that never launched has no exit code. The error carries its text twice: in the
    /// app's language for a screen (the doctor shows it) and in English for a log line.
    func test_aCommandThatCannotLaunchCarriesItsTextShownAndLogged() async throws {
        let executor = DefaultCLIExecutor(
            bridge: CLIBridge(), timeout: 5,
            _testExecutable: URL(fileURLWithPath: "/nonexistent-folder/stub"))
        let marker = "\u{27E6}"
        let calls: [() async throws -> Void] = [
            { _ = try await executor.execute(.proHelp) },
            { _ = try await executor.executeCapturingStderr(.proHelp, timeout: 5) },
        ]
        for call in calls {
            do {
                try await Localization.$isPseudo.withValue(true) { try await call() }
                XCTFail("a command that cannot launch must throw")
            } catch let error as CLIExecutorError {
                guard case let .didNotRun(shown, logged) = error else {
                    return XCTFail("not a didNotRun: \(error)")
                }
                XCTAssertTrue(shown.contains(marker), "shown: \(shown)")
                XCTAssertFalse(logged.contains(marker), "logged: \(logged)")
                // A log line reads `englishDescription` of whatever was thrown, so that is where
                // the English text has to come out, and a screen reading `localizedDescription`
                // gets the shown text.
                XCTAssertEqual(error.englishDescription, logged)
                XCTAssertEqual(error.localizedDescription, shown)
            }
        }
    }
}
