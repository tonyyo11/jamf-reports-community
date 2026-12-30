import ArgumentParser
import Foundation
import XCTest
@testable import JamfReports

final class DiagnosticBundleCommandTests: XCTestCase {

    private static let note = "The zip can still name Macs, internal hosts, files and other things "
        + "in your organization. Read it before you post it."

    /// Runs `body` with each stream pointed at a file of its own.
    private func streams(
        _ body: () async throws -> Void
    ) async throws -> (out: String, err: String) {
        let files = ["out", "err"].map {
            FileManager.default.temporaryDirectory
                .appendingPathComponent("bundle-\($0)-\(UUID().uuidString).txt")
        }
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }
        let handles = try files.map {
            FileManager.default.createFile(atPath: $0.path, contents: nil)
            return try FileHandle(forWritingTo: $0)
        }
        fflush(nil)
        let saved = [dup(1), dup(2)]
        for (fd, handle) in zip([Int32(1), 2], handles) { dup2(handle.fileDescriptor, fd) }
        defer {
            fflush(nil)
            for (fd, old) in zip([Int32(1), 2], saved) {
                dup2(old, fd)
                close(old)
            }
        }
        try await body()
        fflush(nil)
        return (try String(contentsOf: files[0], encoding: .utf8),
                try String(contentsOf: files[1], encoding: .utf8))
    }

    /// A script reads the path from stdout, so everything else goes to stderr.
    func testEachRunPrintsThePathAloneAndTheNoteBesideIt() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("bundle-cli-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("acme", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: acme\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let command = try DiagnosticBundleCommand.parse(["--profile", "acme"])
        let shown = try await streams { try await command.run() }

        let lines = shown.out.split(separator: "\n")
        XCTAssertEqual(lines.count, 1, shown.out)
        let zip = URL(fileURLWithPath: String(try XCTUnwrap(lines.first)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path), shown.out)
        try? FileManager.default.removeItem(at: zip)
        XCTAssertTrue(shown.err.contains(Self.note + "\n"), shown.err)
    }

    func testTheHelpCarriesTheNote() {
        let help = DiagnosticBundleCommand.helpMessage(columns: 500)
        XCTAssertTrue(help.contains(Self.note), help)
    }
}
