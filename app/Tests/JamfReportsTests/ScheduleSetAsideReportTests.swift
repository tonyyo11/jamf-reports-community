import Foundation
import XCTest
@testable import JamfReports

/// `schedules add` says on stderr when its write set an unusable `schedules.json` aside, and
/// says nothing on a healthy one. `remove` reads the list first and stops on one that is not
/// valid data, so it never sets a file aside (it reports one only if the file went bad between
/// its read and its write). The binary's own run of `add` is the journey table's row E4;
/// `Add.run` also registers the background item, which a unit test cannot call.
final class ScheduleSetAsideReportTests: XCTestCase {
    /// What `body` wrote to file descriptor 2.
    private func standardError(_ body: () -> Void) throws -> String {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("stderr-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        let saved = dup(2)
        fflush(stderr)
        dup2(handle.fileDescriptor, 2)
        body()
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        try handle.close()
        return try String(contentsOf: output, encoding: .utf8)
    }

    /// A failed save stops the command with the error's English text and its domain and code:
    /// Foundation words its own errors in the Mac's language, and a Jamf policy keeps the
    /// output on the server. The commands are not run here, so the calls are read from source.
    func testTheCommandsStopOnAFailedWriteInEnglish() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/CLI/ScheduleCommands.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let writes = text.components(separatedBy: "Schedules.writing { try ScheduleStore().")
        XCTAssertEqual(writes.count, 3, "add and remove")
        let helper = try XCTUnwrap(text.range(of: "static func writing("))
        XCTAssertTrue(
            text[helper.upperBound...].prefix(240)
                .contains("catch { CLIRun.fail(error.englishDescription) }"),
            "the one helper fails in English")
    }

    func testAHealthyWriteSaysNothing() throws {
        XCTAssertEqual(try standardError { Schedules.reportSetAside(nil) }, "")
    }

    func testASetAsideIsReportedWithTheFileNameAndNoFolder() throws {
        let aside = URL(fileURLWithPath: "/some/folder/schedules.json.broken-20261222-181500")
        let text = try standardError { Schedules.reportSetAside(aside) }
        XCTAssertTrue(text.hasPrefix("[warn] "), text)
        XCTAssertTrue(text.contains("schedules.json.broken-20261222-181500"), text)
        XCTAssertFalse(text.contains("/some/folder"), text)
        XCTAssertTrue(text.hasSuffix("\n"), text)
    }
}
