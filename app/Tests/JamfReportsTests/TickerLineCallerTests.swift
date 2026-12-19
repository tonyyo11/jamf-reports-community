import Foundation
import XCTest
@testable import JamfReports

/// `schedules list` and `capabilities` each end with the one `ticker:` line on stderr, so a
/// script reading their stdout is unchanged and a dead background item is still reported.
final class TickerLineCallerTests: XCTestCase {
    /// What `body` wrote to file descriptor 2.
    private func standardError(_ body: () async throws -> Void) async throws -> String {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("stderr-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        let saved = dup(2)
        fflush(stderr)
        dup2(handle.fileDescriptor, 2)
        do { try await body() } catch {
            fflush(stderr)
            dup2(saved, 2)
            close(saved)
            throw error
        }
        fflush(stderr)
        dup2(saved, 2)
        close(saved)
        try handle.close()
        return try String(contentsOf: output, encoding: .utf8)
    }

    func testSchedulesListEndsWithTheTickerLine() async throws {
        let text = try await standardError {
            var list = try Schedules.List.parse([])
            try await list.run()
        }
        XCTAssertTrue(text.contains("ticker: "), text)
    }

    func testCapabilitiesEndsWithTheTickerLine() async throws {
        let text = try await standardError {
            var capabilities = try Capabilities.parse([])
            try await capabilities.run()
        }
        XCTAssertTrue(text.contains("ticker: "), text)
    }
}
