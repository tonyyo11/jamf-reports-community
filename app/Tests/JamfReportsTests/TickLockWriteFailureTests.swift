import Synchronization
import XCTest
@testable import JamfReports

/// A tick whose lock file cannot be written is a failure, not a queue: nobody holds the lock,
/// so it must not stamp a blocked wake or exit 75 on every wake for good.
final class TickLockWriteFailureTests: XCTestCase {

    private var root: URL!
    private var readOnlyDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-tick-writefail-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: \"alpha\"\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        readOnlyDir = root.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: readOnlyDir.path)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: readOnlyDir.path)
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    func testAnUnwritableLockFileFailsTheTickInsteadOfReadingAsHeld() async throws {
        let lock = TickLock(url: readOnlyDir.appendingPathComponent(".tick.lock"))
        try XCTSkipIf(
            lock.claim().kind != "writeFailed", "the directory is writable (running as root?)")

        let exit = await runTick(arguments: ["--tick"], environment: TickEnvironment(lock: lock))

        XCTAssertEqual(exit, 1, "a write failure is not the queued exit code")
        XCTAssertNil(TickLock.takeBlockedSince(), "no wake was turned away")
        let runs = RunHistoryService.list(profile: "alpha")
        let run = try XCTUnwrap(runs.first, "Run History shows the failure")
        XCTAssertEqual(run.name, "Background item")
        XCTAssertEqual(run.status, .fail)
        let text = RunHistoryService.loadLog(run.logURL).map(\.text)
        XCTAssertTrue(
            text.contains { $0.contains("[error] tick: lock file not writable") }, "\(text)")
    }

    /// The record lands in every workspace's Run History, which can sit on shared storage, so it
    /// names the file and no folder of this Mac's; the full path stays on stderr.
    func testTheRunHistoryRecordNamesNoFolderOfThisMac() async throws {
        let lock = TickLock(url: readOnlyDir.appendingPathComponent(".tick.lock"))
        try XCTSkipIf(
            lock.claim().kind != "writeFailed", "the directory is writable (running as root?)")

        _ = await runTick(arguments: ["--tick"], environment: TickEnvironment(lock: lock))

        let run = try XCTUnwrap(RunHistoryService.list(profile: "alpha").first)
        let text = RunHistoryService.loadLog(run.logURL).map(\.text).joined(separator: "\n")
        XCTAssertTrue(text.contains("lock file not writable (.tick.lock)"), text)
        XCTAssertFalse(text.contains(readOnlyDir.path), text)
        XCTAssertFalse(text.contains("jrc-tick-writefail"), text)
    }

    /// What `body` wrote to file descriptor 2.
    private func standardError(_ body: () async -> Void) async throws -> String {
        let output = root.appendingPathComponent("stderr.txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        let saved = dup(2)
        fflush(stderr)
        dup2(handle.fileDescriptor, 2)
        await body()
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        try handle.close()
        return try String(contentsOf: output, encoding: .utf8)
    }

    /// The record names the file only, so the full path is for the one who ran the tick: it
    /// stays on stderr (a Run now's caller reads it).
    func testTheFullLockPathStaysOnStderr() async throws {
        let lock = TickLock(url: readOnlyDir.appendingPathComponent(".tick.lock"))
        try XCTSkipIf(
            lock.claim().kind != "writeFailed", "the directory is writable (running as root?)")

        let text = try await standardError {
            _ = await runTick(arguments: ["--tick"], environment: TickEnvironment(lock: lock))
        }

        XCTAssertTrue(text.contains("lock file not writable (\(lock.url.path))"), text)
    }

    /// Characterizes Foundation, which the tick's state-write records rely on: its description of
    /// a failed save names the file and at most the last folder's name, never the full path
    /// that Run History (shared storage) would then carry. The tick's own text is built from it
    /// at the two `could not write tick-state.json` sites in Tick.swift.
    func testFoundationsDescriptionOfAFailedStateSaveHasNoFullPath() throws {
        try XCTSkipIf(
            FileManager.default.isWritableFile(atPath: readOnlyDir.path),
            "the directory is writable (running as root?)")
        let url = readOnlyDir.appendingPathComponent("tick-state.json")
        XCTAssertThrowsError(try TickState().save(url: url)) { error in
            let text = error.englishDescription
            XCTAssertFalse(text.contains(readOnlyDir.path), text)
            XCTAssertFalse(text.contains(root.path), text)
        }
    }

    /// A lock folder that stays read-only is the same on every wake: one record for the day,
    /// not one per wake, and a new one the next day.
    func testAnUnwritableLockFileRecordsOncePerDayAcrossWakes() async throws {
        let lock = TickLock(url: readOnlyDir.appendingPathComponent(".tick.lock"))
        try XCTSkipIf(
            lock.claim().kind != "writeFailed", "the directory is writable (running as root?)")
        var parts = DateComponents()
        parts.year = 2026; parts.month = 9; parts.day = 8; parts.hour = 10
        let start = try XCTUnwrap(Calendar.current.date(from: parts))
        let wake = Mutex(start)
        var env = TickEnvironment(lock: lock)
        env.clock = { wake.withLock { $0 } }

        for step in 0..<8 {
            wake.withLock { $0 = start.addingTimeInterval(Double(step) * 300) }
            let exit = await runTick(arguments: ["--tick"], environment: env)
            XCTAssertEqual(exit, 1)
        }
        XCTAssertEqual(RunHistoryService.list(profile: "alpha").count, 1)

        wake.withLock { $0 = start.addingTimeInterval(86_400) }
        _ = await runTick(arguments: ["--tick"], environment: env)
        XCTAssertEqual(RunHistoryService.list(profile: "alpha").count, 2)
    }
}
