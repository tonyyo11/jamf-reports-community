import ArgumentParser
import Foundation
import XCTest
@testable import JamfReports

/// `jamf-reports scaffold` — `--csv` is optional (2.6): omitting it writes a
/// minimal jamf-cli-only config via the same `ScaffoldService.writeMinimalConfig`
/// the GUI's "Skip for now" onboarding path uses, so a pure-CLI shop has a
/// headless way to create `config.yaml` at all. Providing `--csv` imports the export's
/// non-built-in columns once as `custom_eas`; no column mapping is written.
final class CLIScaffoldTests: XCTestCase {

    /// NOT `FileManager.temporaryDirectory`: /var/folders resolves under
    /// /private/var, which `CLIRun.requireSafeOutput`'s sensitive-path guard
    /// (correctly) refuses — scaffold writes must target an ordinary user path.
    private func tempDir() throws -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-scaffold-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Omitting --csv writes a minimal, loadable config

    func testScaffoldWithoutCSVWritesMinimalConfig() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("config.yaml")

        let cmd = try Scaffold.parse(["--out", outURL.path])
        XCTAssertNil(cmd.csv, "--csv must be optional")
        try await cmd.run()

        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        // Must be the same shape ScaffoldService.writeMinimalConfig produces —
        // and, critically, must actually decode as a valid ReportConfig.
        let written = try String(contentsOf: outURL, encoding: .utf8)
        XCTAssertTrue(written.contains("minimal workspace config"))
        XCTAssertNoThrow(try ConfigLoader.load(from: outURL))
    }

    /// Scaffold still replaces `--out`, but an existing file is copied aside first.
    func testScaffoldOverAnExistingFileKeepsACopyOfIt() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("config.yaml")
        func backups() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: dir.path)
                .filter { $0.hasPrefix("config.yaml.bak-") }
        }

        try await Scaffold.parse(["--out", outURL.path]).run()
        XCTAssertEqual(try backups(), [], "nothing to copy when --out did not exist")

        let typed = "thresholds:\n  stale_device_days: 61\n"
        try typed.write(to: outURL, atomically: true, encoding: .utf8)
        try await Scaffold.parse(["--out", outURL.path]).run()

        let names = try backups()
        XCTAssertEqual(names.count, 1)
        let copy = dir.appendingPathComponent(try XCTUnwrap(names.first))
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), typed)
        XCTAssertTrue(try String(contentsOf: outURL, encoding: .utf8)
            .contains("minimal workspace config"))
    }

    /// The copy is the only record of the old file, but a webhook URL is a credential.
    func testScaffoldKeepsACopyWithoutTheWebhookURL() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("config.yaml")
        try "thresholds:\n  stale_device_days: 61\nnotify:\n  enabled: true\n"
            .appending("  url: \"https://hooks.example.com/services/T0/secret-token\"\n")
            .write(to: outURL, atomically: true, encoding: .utf8)
        try await Scaffold.parse(["--out", outURL.path]).run()

        let name = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .first { $0.hasPrefix("config.yaml.bak-") })
        let copy = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        XCTAssertFalse(copy.contains("secret-token"))
        XCTAssertTrue(copy.contains("stale_device_days: 61"))
        XCTAssertTrue(copy.contains("(was hooks.example.com)"))
    }

    // MARK: - Providing --csv imports EAs once

    func testScaffoldWithCSVWritesCustomEAsAndNoColumnMapping() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let csvURL = dir.appendingPathComponent("export.csv")
        try "Computer Name,Serial Number,Boot Drive Percentage Full\nMac-1,C02,41\n"
            .write(to: csvURL, atomically: true, encoding: .utf8)
        let outURL = dir.appendingPathComponent("config.yaml")

        let cmd = try Scaffold.parse(["--csv", csvURL.path, "--out", outURL.path])
        XCTAssertEqual(cmd.csv, csvURL.path)
        try await cmd.run()

        let written = try String(contentsOf: outURL, encoding: .utf8)
        XCTAssertFalse(written.contains("columns"), "no column mapping is written")
        let eas = try ConfigLoader.load(from: outURL).customEas ?? []
        XCTAssertEqual(eas.map(\.column), ["Boot Drive Percentage Full"],
                       "identity columns are built in; the rest become custom EAs")
    }

    // MARK: - Existing-file overwrite semantics are identical on both paths

    func testScaffoldWithoutCSVOverwritesExistingFile() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("config.yaml")
        try "stale: true\n".write(to: outURL, atomically: true, encoding: .utf8)

        let cmd = try Scaffold.parse(["--out", outURL.path])
        try await cmd.run()

        let written = try String(contentsOf: outURL, encoding: .utf8)
        XCTAssertFalse(written.contains("stale: true"),
                       "scaffold is an initial-setup command and must overwrite --out")
        XCTAssertTrue(written.contains("minimal workspace config"))
    }

    func testScaffoldWithCSVOverwritesExistingFile() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let csvURL = dir.appendingPathComponent("export.csv")
        try "Computer Name\n".write(to: csvURL, atomically: true, encoding: .utf8)
        let outURL = dir.appendingPathComponent("config.yaml")
        try "stale: true\n".write(to: outURL, atomically: true, encoding: .utf8)

        let cmd = try Scaffold.parse(["--csv", csvURL.path, "--out", outURL.path])
        try await cmd.run()

        let written = try String(contentsOf: outURL, encoding: .utf8)
        XCTAssertFalse(written.contains("stale: true"),
                       "scaffold is an initial-setup command and must overwrite --out")
        XCTAssertTrue(written.contains("minimal workspace config"))
        XCTAssertNoThrow(try ConfigLoader.load(from: outURL))
    }
}
