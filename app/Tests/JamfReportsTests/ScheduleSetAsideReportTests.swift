import Foundation
import XCTest
@testable import JamfReports

/// `schedules add` and `remove` say on stderr when a write set an unusable `schedules.json`
/// aside, and say nothing on a healthy one. The binary's own run of `add` is the journey table's
/// row E4; `Add.run` also registers the background item, which a unit test cannot call.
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
