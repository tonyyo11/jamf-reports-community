import XCTest
@testable import JamfReports

/// The diagnostic bundle's `source-timing.json` entry: staged through `BoundedFile` at the 1 MB
/// cap, redacted again with the bundle's seeds, absent when there is no file and skipped by
/// name when the file is a link, oversize or damaged.
final class DiagnosticBundleSourceTimingTests: XCTestCase {

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bundle-timing-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func record(path: String) -> SourceTiming {
        SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: [SourceTiming.Command(
                kind: "computers", product: "pro", command: "pro computers list",
                outcome: .finished, exitCode: 0, wallSeconds: 2, callsSeen: 1, droppedLines: 0,
                throttleWaitSeconds: nil, approxBytesTotal: 10, nonSuccessCalls: 0,
                retriedCalls: 0,
                calls: [SourceTiming.Call(
                    method: "GET", path: path, page: nil, pageSize: nil, status: 200,
                    headersMs: 5, totalMs: 9, size: nil, approxBytes: nil, drained: nil,
                    retry: nil)])])
    }

    private func write(_ record: SourceTiming, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(SourceTimingService.fileName)
        try SourceTiming.encoder().encode(record).write(to: url)
        return url
    }

    func testOnlyTheRecordsOwnFieldsAreStagedEvenWithoutRedaction() throws {
        let dir = try folder()
        var object = try JSONSerialization.jsonObject(
            with: SourceTiming.encoder().encode(record(path: "/api/v1/scripts"))) as? [String: Any] ?? [:]
        object["notes"] = "jsmith at the Ridgeline office"
        let url = dir.appendingPathComponent(SourceTimingService.fileName)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let staging = try folder()
        let entries = DiagnosticBundleService.collectSourceTiming(
            from: url, into: staging, redactor: nil)
        XCTAssertEqual(entries.first?.redacted, false)
        let staged = try String(
            contentsOf: staging.appendingPathComponent("source-timing.json"), encoding: .utf8)
        XCTAssertFalse(staged.contains("jsmith"), "a field the record does not have is not staged")
        XCTAssertTrue(staged.contains("/api/v1/scripts"))
    }

    func testAFileTheCardCallsUnreadableIsNotStaged() throws {
        var bad = record(path: "/api/v1/scripts")
        bad.commands[0].wallSeconds = 1e20
        let url = try write(bad, in: try folder())
        let staging = try folder()
        let entries = DiagnosticBundleService.collectSourceTiming(
            from: url, into: staging, redactor: nil)
        XCTAssertNotNil(entries.first?.skipped)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
    }

    /// A login the launcher refuses (a control character, a leading space, over 120 bytes) is a
    /// file no run wrote, so the bundle skips it by name as the card does, and stages nothing.
    func testAFileNamingALoginNoRunCouldHaveStartedIsNotStaged() throws {
        for refused in ["lab\u{7}x", " lab", String(repeating: "p", count: 121)] {
            var named = record(path: "/api/v1/scripts")
            named.commands[0].login = refused
            let url = try write(named, in: try folder())
            let staging = try folder()
            let entries = DiagnosticBundleService.collectSourceTiming(
                from: url, into: staging, redactor: DiagnosticRedactor())
            XCTAssertNotNil(entries.first?.skipped, refused)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        }
    }

    func testNoFileIsNoEntryAndNothingIsStaged() throws {
        let staging = try folder()
        XCTAssertTrue(DiagnosticBundleService.collectSourceTiming(
            from: nil, into: staging, redactor: nil).isEmpty)
        let missing = try folder().appendingPathComponent(SourceTimingService.fileName)
        XCTAssertTrue(DiagnosticBundleService.collectSourceTiming(
            from: missing, into: staging, redactor: DiagnosticRedactor()).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
    }

    func testTheFileIsStagedAndTheBundlesSeedsAreAppliedAgain() throws {
        let url = try write(record(path: "/api/v1/acme-keyed-tenant/scripts"), in: try folder())
        let staging = try folder()
        let redactor = DiagnosticRedactor()
        redactor.seedScopeIDs(["acme-keyed-tenant"])
        let entries = DiagnosticBundleService.collectSourceTiming(
            from: url, into: staging, redactor: redactor)
        XCTAssertEqual(entries.map(\.path), ["source-timing.json"])
        XCTAssertEqual(entries.first?.redacted, true)
        XCTAssertNil(entries.first?.skipped)
        let staged = try String(
            contentsOf: staging.appendingPathComponent("source-timing.json"), encoding: .utf8)
        XCTAssertFalse(staged.contains("acme-keyed-tenant"))
        XCTAssertTrue(staged.contains("computers"), "the rest of the record is kept")
    }

    /// The login is a jamf-cli profile name, often the organisation's; no workspace seed need
    /// cover it, so the field is replaced whatever the seeds hold.
    func testALoginIsReplacedWithRedactionOnAndKeptWithItOff() throws {
        var named = record(path: "/api/v1/scripts")
        named.commands[0].login = "acme-protect"
        let url = try write(named, in: try folder())
        func staged(_ redactor: DiagnosticRedactor?) throws -> [String: Any] {
            let staging = try folder()
            _ = DiagnosticBundleService.collectSourceTiming(
                from: url, into: staging, redactor: redactor)
            let data = try Data(contentsOf: staging.appendingPathComponent("source-timing.json"))
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertEqual(
                text.contains("acme-protect"), redactor == nil, "the name appears nowhere else")
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap((object["commands"] as? [[String: Any]])?.first)
        }
        let redacted = try XCTUnwrap(staged(DiagnosticRedactor())["login"] as? String)
        XCTAssertNotEqual(redacted, "acme-protect")
        XCTAssertNotNil(
            redacted.range(of: "^login-[0-9a-f]{8}$", options: .regularExpression), redacted)
        XCTAssertEqual(try staged(nil)["login"] as? String, "acme-protect")
    }

    func testAnAbsentLoginIsStagedAbsentWithRedactionOn() throws {
        let url = try write(record(path: "/api/v1/scripts"), in: try folder())
        let staging = try folder()
        _ = DiagnosticBundleService.collectSourceTiming(
            from: url, into: staging, redactor: DiagnosticRedactor())
        let staged = try String(
            contentsOf: staging.appendingPathComponent("source-timing.json"), encoding: .utf8)
        XCTAssertFalse(staged.contains("login"), "unknown stays unknown, never a placeholder")
    }

    func testWithRedactionOffTheFileIsStagedAsWritten() throws {
        let url = try write(record(path: "/api/v1/{id}/scripts"), in: try folder())
        let staging = try folder()
        let entries = DiagnosticBundleService.collectSourceTiming(
            from: url, into: staging, redactor: nil)
        XCTAssertEqual(entries.first?.redacted, false)
        let staged = try Data(contentsOf: staging.appendingPathComponent("source-timing.json"))
        let back = try SourceTiming.decoder().decode(SourceTiming.self, from: staged)
        XCTAssertEqual(back.commands, record(path: "/api/v1/{id}/scripts").commands)
    }

    func testALinkAnOversizeFileAndDamagedJSONAreSkippedByName() throws {
        let dir = try folder()
        let staging = try folder()
        let url = dir.appendingPathComponent(SourceTimingService.fileName)

        let target = dir.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        var entries = DiagnosticBundleService.collectSourceTiming(
            from: url, into: staging, redactor: nil)
        XCTAssertEqual(entries.first?.skipped, true, "a link is never followed")
        XCTAssertTrue(entries.first?.reason?.contains("symlink") == true, "\(entries)")
        try FileManager.default.removeItem(at: url)

        try Data(count: BoundedFile.documentLimit + 1).write(to: url)
        entries = DiagnosticBundleService.collectSourceTiming(from: url, into: staging, redactor: nil)
        XCTAssertEqual(entries.first?.skipped, true)
        XCTAssertTrue(entries.first?.reason?.contains("larger than") == true, "\(entries)")

        try Data("not json".utf8).write(to: url)
        entries = DiagnosticBundleService.collectSourceTiming(from: url, into: staging, redactor: nil)
        XCTAssertEqual(entries.first?.reason, "could not parse source timing")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: staging.appendingPathComponent("source-timing.json").path),
            "a skipped file stages nothing")
    }

    func testTheBundleSourcesNameTheResultFileOfTheProfile() throws {
        let root = try folder()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("lab", isDirectory: true),
            withIntermediateDirectories: true)
        let sources = try DiagnosticBundleService.makeSources(profile: "lab", options: .init())
        XCTAssertEqual(sources.sourceTiming?.lastPathComponent, SourceTimingService.fileName)
        XCTAssertEqual(sources.sourceTiming?.deletingLastPathComponent().lastPathComponent, "lab")
    }

    func testStageFilesCarriesTheEntryFromTheSourcesURL() throws {
        let root = try folder()
        let logs = root.appendingPathComponent("automation/logs")
        let summaries = root.appendingPathComponent("summaries")
        let data = root.appendingPathComponent("jamf-cli-data")
        for dir in [logs, summaries, data] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "foo: bar\n".write(
            to: root.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        var sources = DiagnosticBundleService.Sources(
            workspaceName: root.lastPathComponent, workspaceRoot: root, logsDir: logs,
            summariesDir: summaries, configURL: root.appendingPathComponent("config.yaml"),
            dataDir: data)
        let staging = try folder()
        let without = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging, redactor: nil, options: .init(), now: Date())
        XCTAssertFalse(without.map(\.path).contains("source-timing.json"))

        sources.sourceTiming = try write(record(path: "/api/v1/scripts"), in: try folder())
        let with = try DiagnosticBundleService.stageFiles(
            sources: sources, into: try folder(), redactor: nil, options: .init(), now: Date())
        XCTAssertTrue(with.map(\.path).contains("source-timing.json"))
    }
}
