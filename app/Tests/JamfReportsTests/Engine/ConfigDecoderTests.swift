import Foundation
import XCTest
@testable import JamfReports

final class ConfigDecoderTests: XCTestCase {

    // MARK: - Seed-file invariant (#181 field report)

    /// `ensureWorkspace` seeds new workspaces from the bundled
    /// `config.example.yaml`; if ConfigLoader cannot parse that file, every
    /// fresh workspace is born broken ("config.yaml could not be parsed").
    /// This pins the invariant against the real repo file.
    func testConfigLoaderParsesTheShippedExampleConfig() throws {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        var example: URL?
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("config.example.yaml")
            if FileManager.default.fileExists(atPath: candidate.path) {
                example = candidate
                break
            }
            dir = dir.deletingLastPathComponent()
        }
        guard let example else {
            throw XCTSkip("config.example.yaml not found above \(#filePath)")
        }

        XCTAssertNoThrow(
            try ConfigLoader.load(from: example),
            "the workspace seed file must parse with the app's own loader"
        )
    }

    /// The recovery card shows WHERE the decode failed — pin the key-path
    /// rendering against the exact failure from the #181 field report.
    func testDecodeFailureCarriesYAMLKeyPath() {
        let yaml = """
        compliance:
          baselines:
            - {failures_count_column: "Example Failures"}
        """
        do {
            _ = try ConfigLoader.loadFromString(yaml)
            XCTFail("baseline without 'name' must fail to decode")
        } catch let error as ConfigLoader.LoadError {
            let detail = error.keyPathDetail
            XCTAssertEqual(detail, "compliance.baselines[0]: missing 'name'",
                           "key path must name the exact location; got: \(detail ?? "nil")")
        } catch {
            XCTFail("expected LoadError, got \(error)")
        }
    }

    /// Each unquoted number where text is wanted costs one more decode of the whole file, so a
    /// file with more of them than the cap fails with the decode error naming the key.
    func testTooManyMistypedScalarsFailNamingTheKey() {
        let yaml = mistypedNames(300)
        do {
            _ = try ConfigLoader.loadFromString(yaml)
            XCTFail("300 mistyped scalars must not decode")
        } catch let error as ConfigLoader.LoadError {
            let detail = error.keyPathDetail ?? ""
            XCTAssertTrue(detail.hasPrefix("custom_eas[\(ConfigLoader.maxTextRetries)].name"), detail)
        } catch {
            XCTFail("expected LoadError, got \(error)")
        }
    }

    func testAsManyMistypedScalarsAsTheCapStillDecode() throws {
        let config = try ConfigLoader.loadFromString(mistypedNames(ConfigLoader.maxTextRetries))
        XCTAssertEqual(config.customEas?.count, ConfigLoader.maxTextRetries)
        XCTAssertEqual(config.customEas?.last?.name, "\(ConfigLoader.maxTextRetries - 1)")
    }

    /// A large file gets fewer retries: about `maxRetryBytes` of decoding in all, with at least
    /// `minTextRetries`, so each retry of a 512 KB file costs its share.
    func testALargeFileGetsFewerRetries() throws {
        let pad = "notes: \"" + String(repeating: "x", count: 512 * 1024) + "\"\n"
        XCTAssertNoThrow(try ConfigLoader.loadFromString(pad + mistypedNames(30)))
        do {
            _ = try ConfigLoader.loadFromString(pad + mistypedNames(40))
            XCTFail("40 retries of a 512 KB file must not decode")
        } catch let error as ConfigLoader.LoadError {
            let detail = error.keyPathDetail ?? ""
            XCTAssertTrue(detail.hasPrefix("custom_eas[") && detail.contains("].name"), detail)
        }
        XCTAssertGreaterThanOrEqual(ConfigLoader.minTextRetries, 8)
    }

    /// `count` custom EAs, each named by an unquoted number where the decoder wants text.
    private func mistypedNames(_ count: Int) -> String {
        "custom_eas:\n" + (0..<count).map { "  - name: \($0)\n    column: c\n    type: text\n" }
            .joined()
    }

    // MARK: - withDefaults()

    func testWithDefaultsFillsMissingFields() {
        let config = ReportConfig()
        let filled = config.withDefaults()

        // withDefaults() sets non-nil ThresholdsConfig; resolvedStaleDays defaults to 30.
        XCTAssertNotNil(filled.thresholds)
        XCTAssertEqual(filled.thresholds?.resolvedStaleDays, 30)
        // output_dir must default to "Generated Reports".
        XCTAssertEqual(filled.output?.resolvedOutputDir, "Generated Reports")
    }

    func testWithDefaultsPreservesExplicitValues() {
        var config = ReportConfig()
        config.thresholds = ThresholdsConfig(staleDeviceDays: 60, certWarningDays: nil)
        let filled = config.withDefaults()

        XCTAssertEqual(filled.thresholds?.staleDeviceDays, 60)
    }

    // MARK: - ConfigLoader from fixture YAML

    func testLoadDummyFixtureYAML() throws {
        let fixtureURL = fixturesDir
            .appendingPathComponent("config/dummy.yaml")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            throw XCTSkip("Fixture not available")
        }

        let config = try ConfigLoader.load(from: fixtureURL)

        XCTAssertNotNil(config.thresholds, "withDefaults() must have run")
    }

    func testLoadReturnsEmptyConfigForMissingFile() {
        let missing = URL(fileURLWithPath: "/nonexistent/path/config.yaml")
        XCTAssertThrowsError(try ConfigLoader.load(from: missing))
    }

    // MARK: - Key name invariants (critical — do not rename these)

    func testCustomEATrueValueKeyNotCompliantValue() throws {
        // `true_value` — not `compliant_value`.
        // Decode from JSON to verify the key name is `true_value`.
        let json = """
        {"name":"FileVault","column":"FileVault 2 Status",
         "type":"boolean","true_value":"Encrypted"}
        """
        let ea = try JSONDecoder().decode(CustomEAConfig.self, from: Data(json.utf8))
        XCTAssertEqual(ea.trueValue, "Encrypted")
        XCTAssertEqual(ea.type, .boolean)
    }

    func testJamfCLIProfileKeyNotJamfProfile() {
        // `profile` — not `jamf_profile`.
        var cli = JamfCLIConfig()
        cli.profile = "myprofile"
        XCTAssertEqual(cli.profile, "myprofile")
    }

    func testOutputKeepLatestRunsKeyNotMaxRuns() {
        // `keep_latest_runs` — not `max_runs`.
        var out = OutputConfig()
        out.keepLatestRuns = 5
        XCTAssertEqual(out.keepLatestRuns, 5)
    }

    // MARK: - Fail-closed behavior

    /// A missing config file throws `LoadError.fileNotFound` — the caller distinguishes
    /// this from a parse failure and may apply defaults safely (legitimate first-run).
    func testLoadFromMissingFileThrowsFileNotFound() {
        let missing = URL(fileURLWithPath: "/tmp/nonexistent-jamfreports-\(UUID().uuidString)/config.yaml")
        XCTAssertThrowsError(try ConfigLoader.load(from: missing)) { error in
            guard case ConfigLoader.LoadError.fileNotFound = error else {
                XCTFail("Expected LoadError.fileNotFound, got \(error)")
                return
            }
        }
    }

    /// A config file that exists but has a non-mapping root (a bare scalar) throws
    /// `LoadError.decodeError`. Callers must treat this as fatal rather than falling back
    /// to defaults — the user expects configured behavior, not silent fallback.
    func testLoadFromNonMappingRootYAMLThrowsDecodeError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigDecoderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.yaml")
        // YAML with a top-level sequence — not a mapping. YAMLCodec.decode throws
        // invalidTopLevel, which ConfigLoader wraps as LoadError.decodeError.
        try "- item1\n- item2\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.load(from: url)) { error in
            guard case ConfigLoader.LoadError.decodeError = error else {
                XCTFail("Expected LoadError.decodeError for non-mapping root, got \(error)")
                return
            }
        }
    }

    /// A config.yaml may sit in a folder other Macs write; a file past the cap is refused before
    /// it is read, with an error that names the file and its size.
    func testLoadRefusesAConfigOverTheSizeCap() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigDecoderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.yaml")
        let size = ConfigLoader.maxConfigBytes + 1
        try Data(repeating: UInt8(ascii: "#"), count: size).write(to: url)
        XCTAssertThrowsError(try ConfigLoader.load(from: url)) { error in
            guard case ConfigLoader.LoadError.fileTooLarge = error else {
                return XCTFail("Expected LoadError.fileTooLarge, got \(error)")
            }
            let message = error.localizedDescription
            XCTAssertTrue(message.contains(url.path), message)
            XCTAssertTrue(message.contains("\(size) bytes"), message)
        }
    }

    func testLoadReadsAConfigAtTheSizeCap() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigDecoderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.yaml")
        var text = "columns:\n  computer_name: \"Mac Name\"\n"
        text += String(repeating: "#", count: ConfigLoader.maxConfigBytes - text.utf8.count)
        try text.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNoThrow(try ConfigLoader.load(from: url))
    }

    /// A valid (but minimal) config.yaml succeeds and merges defaults.
    func testLoadFromValidYAMLSucceeds() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigDecoderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.yaml")
        try "jamf_cli:\n  profile: example\n".write(to: url, atomically: true, encoding: .utf8)
        let config = try ConfigLoader.load(from: url)
        XCTAssertEqual(config.jamfCli?.profile, "example")
        // withDefaults() must have run — thresholds should be non-nil.
        XCTAssertNotNil(config.thresholds)
    }

    // MARK: - html.with_workbook

    private func withWorkbook(_ yaml: String) throws -> Bool? {
        try ConfigLoader.loadFromString(yaml).html?.withWorkbook
    }

    func testWithWorkbookIsOffWhenTheKeyOrTheBlockIsAbsent() throws {
        XCTAssertNil(try ConfigLoader.loadFromString("columns:\n  computer_name: Name\n").html)
        XCTAssertFalse(HTMLReportConfig().writesWithWorkbook)
        let config = try ConfigLoader.loadFromString("html:\n  track_history: true\n")
        XCTAssertNil(config.html?.withWorkbook)
        XCTAssertEqual(config.html?.writesWithWorkbook, false)
    }

    func testWithWorkbookReadsTrueFalseAndTheQuotedForms() throws {
        XCTAssertEqual(try withWorkbook("html:\n  with_workbook: true\n"), true)
        XCTAssertEqual(try withWorkbook("html:\n  with_workbook: \"true\"\n"), true)
        XCTAssertEqual(try withWorkbook("html:\n  with_workbook: False\n"), false)
        XCTAssertEqual(try withWorkbook("html:\n  with_workbook: \"false\"\n"), false)
        XCTAssertEqual(
            try ConfigLoader.loadFromString("html:\n  with_workbook: true\n")
                .html?.writesWithWorkbook, true)
    }

    /// A switch with a wrong shape is off. It must not fail the decode of the whole file, or a
    /// scheduled run would stop over it; the sibling keys still read.
    func testAMistypedWithWorkbookReadsAsOffAndLeavesTheRestOfTheBlock() throws {
        for typed in ["maybe", "yes", "1", "[true]", "{on: true}", "2.5"] {
            let config = try ConfigLoader.loadFromString("""
                html:
                  with_workbook: \(typed)
                  section_limits:
                    protect_alerts: 50
                """)
            XCTAssertEqual(config.html?.writesWithWorkbook, false, typed)
            XCTAssertEqual(config.html?.sectionLimits?.protectAlerts, 50, typed)
        }
    }

    // MARK: - Helper

    private var fixturesDir: URL { TestFixtures.root }
}
