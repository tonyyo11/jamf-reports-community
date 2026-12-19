import Foundation
import XCTest
@testable import JamfReports

/// What the capture of a `-v` run keeps: stderr up to a line count and a byte count (a line may
/// be a megabyte), and no stdout at all. The caps are small here; the real ones are
/// `DefaultCLIExecutor.stderrLineCap` and `stderrByteCap`.
final class CLIStderrCapTests: XCTestCase {

    func testTheAccumulatorStopsKeepingAtTheByteCapAndCountsTheRest() {
        let buffer = StderrAccumulator(byteCap: 25)
        for line in ["0123456789", "abcdefghij", "klmnopqrst", "xyz"] { buffer.append(line) }
        let kept = buffer.capture()
        XCTAssertEqual(kept.lines, ["0123456789", "abcdefghij", "xyz"])
        XCTAssertEqual(kept.dropped, 1, "the third ten-byte line does not fit; 3 bytes still do")
    }

    func testTheAccumulatorLineCapStillCounts() {
        let buffer = StderrAccumulator(cap: 2)
        for line in ["a", "b", "c", "d"] { buffer.append(line) }
        XCTAssertEqual(buffer.capture().lines, ["a", "b"])
        XCTAssertEqual(buffer.capture().dropped, 2)
    }

    func testOneLineLongerThanTheByteCapIsCountedNeverKept() {
        let buffer = StderrAccumulator(byteCap: 8)
        buffer.append(String(repeating: "x", count: 9))
        buffer.append("ok")
        XCTAssertEqual(buffer.capture().lines, ["ok"])
        XCTAssertEqual(buffer.capture().dropped, 1)
    }

    func testTheDefaultExecutorCountsStderrPastItsLimitsInsteadOfKeepingIt() async throws {
        let stub = try makeScript("""
            for n in 1 2 3 4 5 6; do echo "line-$n" >&2; done
            echo 'stdout data never kept'
            exit 0
            """)
        let lines = DefaultCLIExecutor(
            bridge: CLIBridge(), _testExecutable: stub, _testStderrLimits: (lines: 4, bytes: 1_000))
        let byLines = try await lines.executeCapturingStderr(
            .timing(kind: "computers", profile: "lab", staleDays: 30), timeout: 20)
        XCTAssertEqual(byLines.stderr, ["line-1", "line-2", "line-3", "line-4"])
        XCTAssertEqual(byLines.droppedLines, 2)

        let bytes = DefaultCLIExecutor(
            bridge: CLIBridge(), _testExecutable: stub, _testStderrLimits: (lines: 100, bytes: 14))
        let byBytes = try await bytes.executeCapturingStderr(
            .timing(kind: "computers", profile: "lab", staleDays: 30), timeout: 20)
        XCTAssertEqual(byBytes.stderr, ["line-1", "line-2"], "six bytes a line, 14 allowed")
        XCTAssertEqual(byBytes.droppedLines, 4)
    }

    func testRunAndCaptureCanDropStdoutAsItArrives() async throws {
        let stub = try makeScript("echo 'payload'; echo 'note' >&2")
        let (keptCode, kept) = try await CLIBridge().runAndCapture(
            executable: stub, arguments: [], timeout: 20, onLine: { _ in })
        XCTAssertEqual(keptCode, 0)
        XCTAssertEqual(String(decoding: kept, as: UTF8.self), "payload\n")
        let sink = StderrAccumulator()
        let (code, dropped) = try await CLIBridge().runAndCapture(
            executable: stub, arguments: [], timeout: 20, keepStdout: false,
            onLine: { sink.append($0.text) })
        XCTAssertEqual(code, 0)
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertEqual(sink.capture().lines.count, 1, "stderr still arrives")
    }

    private func makeScript(_ body: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stderr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("stub-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
