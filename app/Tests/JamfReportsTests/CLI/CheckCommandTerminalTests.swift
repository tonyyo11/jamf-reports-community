import Foundation
import XCTest
@testable import JamfReports

/// `jamf-reports check` prints names from config.yaml and the EA results, which a peer on a shared
/// workspace can write. On a terminal they go through `CLIRun.write`, which escapes control
/// characters; a bare `print` let an escape sequence reach the admin's terminal.
@MainActor
final class CheckCommandTerminalTests: XCTestCase {

    private static let hostile = "Falcon \u{1B}]0;owned\u{07} State \u{202E}"

    private func report() -> DoctorReport {
        DoctorReport(rows: [
            DoctorRow(
                id: "ea.test", severity: .warn, title: "EA mapping",
                detail: "no values for \(Self.hostile)", hint: "check \(Self.hostile)"),
            DoctorRow(id: "ok.test", severity: .pass, title: "Fine", detail: "", hint: nil),
        ])
    }

    /// A pseudo-terminal: `isatty` is true on the slave, and what is written there comes out of
    /// the master. Returns the text written by `body`.
    private func onATerminal(_ body: (FileHandle) -> Void) throws -> String {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        try XCTSkipIf(master < 0, "no pseudo-terminal available")
        defer { close(master) }
        XCTAssertEqual(grantpt(master), 0)
        XCTAssertEqual(unlockpt(master), 0)
        let slave = open(String(cString: ptsname(master)), O_RDWR | O_NOCTTY)
        try XCTSkipIf(slave < 0, "no pseudo-terminal slave")
        defer { close(slave) }
        XCTAssertEqual(isatty(slave), 1)
        body(FileHandle(fileDescriptor: slave, closeOnDealloc: false))
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let count = read(master, &buffer, buffer.count)
        return String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self)
    }

    func testARowsNamesReachATerminalWithNoControlCharacter() throws {
        let shown = try onATerminal { _ = printDoctorReport(report(), to: $0) }
        XCTAssertTrue(shown.contains("EA mapping"), "the row is printed: \(shown)")
        XCTAssertFalse(shown.contains("\u{1B}"), "an escape reached the terminal")
        XCTAssertFalse(shown.contains("\u{07}"))
        XCTAssertFalse(shown.contains("\u{202E}"))
        XCTAssertTrue(shown.contains("\\u001b"), "written as text so the admin can see it")
    }

    func testTheSameReportToAPipeKeepsTheBytesForAScript() throws {
        let pipe = Pipe()
        _ = printDoctorReport(report(), to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let bytes = try XCTUnwrap(try pipe.fileHandleForReading.readToEnd())
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("\u{1B}]0;owned"))
    }

    /// The paths printed for `data_dir` use the same writer: a `data_dir` a peer wrote names the
    /// folder, so the lines that show it must not be a bare print or fputs.
    func testNoCheckCommandLineIsABarePrintOrFputsOfAPath() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/HeadlessRun.swift"),
            encoding: .utf8)
        for line in source.split(separator: "\n") where line.contains("dataDir.path)") {
            XCTAssertFalse(
                line.contains("print(\"") || line.contains("fputs("),
                "a data_dir path printed without the terminal writer: \(line)")
        }
    }
}
