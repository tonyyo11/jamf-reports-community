import XCTest
@testable import JamfReports

/// One inventory collect against a stub that answers `pro action-logs list` from the fixtures:
/// nothing runs until `collect_opt_in` lists the source and jamf-cli is 1.40.0 or later, and only
/// counts reach disk. The list holds made-up requestor, target and device names, and the test
/// reads every file the run and its test root wrote to prove none of them lands anywhere.
final class ActionLogsCollectTests: XCTestCase {

    private var root: URL!
    private let profile = "actionlogscapture"
    private let kind = ServerHealth.actionLogsKind

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ActionLogs-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        ProfileAuthMethod.invalidateCache()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func writeConfig(optIn: String?) throws {
        let list = optIn.map { "\n  collect_opt_in: \($0)" } ?? ""
        let ws = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  profile: \"\(profile)\"\(list)\n".write(
            to: ws.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func fixture(_ name: String) -> String {
        TestFixtures.dir("server-health/\(name)").path
    }

    /// Runs one collect; `answer` is the shell for the action-logs command.
    private func collect(
        version: String = "1.40.0",
        answer: String? = nil
    ) async throws -> [String] {
        let calls = root.appendingPathComponent("calls")
        let stub = root.appendingPathComponent("stub-cli")
        let body = answer ?? "cat \"\(fixture("action-logs-list-synthetic-unobserved.json"))\""
        let script = """
        #!/bin/sh
        [ "$1" = "--version" ] && { echo "jamf-cli version \(version)"; exit 0; }
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        case "$*" in
          *action-logs*) echo "$*" >> "\(calls.path)"; \(body) ;;
          *) printf '[]' ;;
        esac
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let sink = LogSink()
        defer { logText = sink.text }
        _ = try await ReportEngine.collect(
            workspace: WorkspaceID(validating: profile), profile: profile,
            workspacePaths: WorkspacePaths.self, tiers: [.inventory], force: true,
            locateJamfCLI: { stub }, onLine: { sink.append($0.text) })
        return ((try? String(contentsOf: calls, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// Every log line of the last collect, for the "no name in the log" check.
    private var logText = ""

    private final class LogSink: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
    }

    private func saved() throws -> String? {
        let dir = try WorkspacePaths.dataDir(for: profile).appendingPathComponent(kind)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return nil }
        return try names.filter { $0.hasSuffix(".json") && $0 != "manifest.json" }.first
            .map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }
    }

    // Row 8.
    func testNothingRunsUntilTheSourceIsListed() async throws {
        try writeConfig(optIn: nil)
        let seen = try await collect()
        XCTAssertEqual(seen, [])
        XCTAssertNil(try saved())
    }

    // Source timing reads the log under collect's bound for its own run time, never the whole log.
    func testSourceTimingBoundsTheActionLogWalk() throws {
        let runTime = Date(timeIntervalSince1970: 1_797_940_800)  // 2026-12-22T12:00:00Z
        let argv = CLICommand.timing(kind: kind, profile: "p", staleDays: 30, at: runTime).argv
        let at = try XCTUnwrap(argv.firstIndex(of: "--filter"), "\(argv)")
        XCTAssertEqual(
            argv[at + 1],
            "createdTime=ge=2026-11-21T00:00:00.000Z,status=out=(COMPLETED,FAILED,MIXED,CANCELED)")
    }

    // Row 9: listed, but jamf-cli is older than 1.40.0.
    func testAnOlderJamfCLIMakesNoCall() async throws {
        try writeConfig(optIn: "[action-logs]")
        let seen = try await collect(version: "1.39.0")
        XCTAssertEqual(seen, [])
        XCTAssertNil(try saved())
    }

    // The call walks every page, with the matrix's argv, and lands counts only.
    func testAListedSourceWalksAllAndLandsCountsOnly() async throws {
        try writeConfig(optIn: "[action-logs]")
        let seen = try await collect()
        XCTAssertEqual(seen.count, 1)
        let call = try XCTUnwrap(seen.first)
        XCTAssertTrue(call.contains("pro action-logs list --all --output json"), "\(seen)")
        XCTAssertNotNil(call.firstMatch(of: #/--filter createdTime=ge=\d{4}-\d\d-\d\dT00:00:00\.000Z,status=out=\(COMPLETED,FAILED,MIXED,CANCELED\)/#),
                        "the walk is bounded to the window plus every unfinished action: \(call)")
        let text = try XCTUnwrap(try saved())
        XCTAssertTrue(text.contains("\"notRecognised\":4"), text)
        XCTAssertTrue(text.contains("\"windowDays\":30"), text)
    }

    // Row 21: no requestor, target or device name, id or deviceCount in any file the run wrote;
    // the reduction runs in memory before the save, so no raw payload exists on disk.
    func testNoNameIsWrittenAnywhere() async throws {
        let started = Date()
        try writeConfig(optIn: "[action-logs]")
        // Names only this run holds, so the whole temp folder can be searched for them while
        // another run of this suite writes its own files there.
        let tag = UUID().uuidString
        let names = ["Made Up Requestor \(tag)", "Lab Mac \(tag)"]
        let answer = root.appendingPathComponent("raw-answer.json")
        try String(contentsOfFile: fixture("action-logs-list-synthetic-unobserved.json"),
                   encoding: .utf8)
            .replacingOccurrences(of: "Made Up Requestor", with: names[0])
            .replacingOccurrences(of: "Lab Mac 04", with: names[1])
            .write(to: answer, atomically: true, encoding: .utf8)
        _ = try await collect(answer: "cat \"\(answer.path)\"")
        // The stub script and its answer are the test's own files.
        let own = ["stub-cli", "raw-answer.json"]
        let sentinels = names + ["requestor", "deviceCount", "DEVICES", "\"id\""]
        var scanned = 0
        for url in Self.regularFiles(since: started, under: [root!])
        where !own.contains(url.lastPathComponent) {
            guard let data = try? Data(contentsOf: url) else { continue }
            scanned += 1
            let text = String(decoding: data, as: UTF8.self)
            for sentinel in sentinels {
                XCTAssertFalse(text.contains(sentinel), "\(sentinel) in \(url.lastPathComponent)")
            }
        }
        XCTAssertGreaterThan(scanned, 1, "the scan reached the run's files")
        let temp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        for url in Self.regularFiles(since: started, under: [temp])
        where !own.contains(url.lastPathComponent) {
            guard let data = try? Data(contentsOf: url) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            for name in names {
                XCTAssertFalse(text.contains(name), "a name in \(url.lastPathComponent)")
            }
        }
        for name in names {
            XCTAssertFalse(logText.contains(name), "a name in the run log")
        }
        XCTAssertNotNil(try saved(), "the collect landed the counts")
    }

    /// Files under `bases` written since `start`, under 5 MB.
    private static func regularFiles(since start: Date, under bases: [URL]) -> [URL] {
        var found: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        for base in bases {
            guard let walker = FileManager.default.enumerator(
                at: base, includingPropertiesForKeys: keys) else { continue }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isRegularFile == true, (values?.fileSize ?? 0) < 5_000_000,
                   (values?.contentModificationDate ?? .distantPast) >= start {
                    found.append(url)
                }
            }
        }
        return found
    }

    // Row 11 and 12, collect half: a refusal is advice, so it is recorded with its cause and no
    // snapshot is written.
    func testARefusalIsRecordedAsAdviceAndSavesNothing() async throws {
        try writeConfig(optIn: "[action-logs]")
        _ = try await collect(answer: "echo 'Required privilege(s): View Event Logs' >&2; exit 5")
        XCTAssertNil(try saved())
        let store = StateFileStore(
            directory: try WorkspacePaths.dataDir(for: profile).appendingPathComponent("state"))
        XCTAssertTrue(store.isAdvisory(kind: kind))
    }

    // Rows 18 and 19: a School or Protect-only workspace never plans the Jamf Pro matrix, so it
    // has no action-logs row; a Jamf Pro workspace lists it, off until turned on.
    func testOnlyAJamfProWorkspaceListsTheSource() {
        func kinds(_ product: ProfileProductType, protectOnly: Bool = false) -> [String] {
            var inputs = CollectSourcesPlan.Inputs(product: product, profile: "p")
            inputs.protectOnly = protectOnly
            inputs.installedVersion = "1.40.0"
            return CollectSourcesPlan.build(inputs).sources.map(\.kind)
        }
        XCTAssertTrue(kinds(.jamfPro).contains(kind))
        XCTAssertFalse(kinds(.jamfSchool).contains(kind))
        XCTAssertFalse(kinds(.jamfPro, protectOnly: true).contains(kind))
        let row = CollectSourcesPlan.build(
            .init(product: .jamfPro, profile: "p", installedVersion: "1.40.0")).sources
            .first { $0.kind == kind }
        XCTAssertTrue(row?.skipReason?.contains("collect_opt_in") == true, "\(String(describing: row?.skipReason))")
    }

    // The bound is the day 31 days back (a day wider than the reduction's 30), so the line is the
    // same all day; the server's RSQL reads a comma as or.
    func testTheFilterStartsTheDayBeforeTheWindowAndKeepsUnfinishedActions() {
        let now = ISO8601Time.parse("2026-12-22T15:41:09Z") ?? Date()
        let args = ReportEngine.actionLogsArguments(["-p", "p", "pro", "action-logs", "list"], now: now)
        XCTAssertEqual(args.suffix(2), [
            "--filter",
            "createdTime=ge=2026-11-21T00:00:00.000Z,status=out=(COMPLETED,FAILED,MIXED,CANCELED)",
        ])
        XCTAssertEqual(Array(args.dropLast(2)), ["-p", "p", "pro", "action-logs", "list"])
    }

    // The filter's day is never later than the reduction's cutoff, for any time of day, so a
    // finished row the reduction would count is always fetched.
    func testTheFilterDayIsNeverLaterThanTheReductionCutoff() throws {
        let day: TimeInterval = 86_400
        let cutoffDays = TimeInterval(ServerHealth.ActionLogs.windowDays)
        for hour in stride(from: 0.0, to: 24.0, by: 1.5) {
            let now = Date(timeIntervalSince1970: 1_797_897_600 + hour * 3_600)
            let filter = try XCTUnwrap(
                ReportEngine.actionLogsArguments([], now: now).last)
            let match = try XCTUnwrap(filter.firstMatch(of: #/ge=(\S+?),status/#))
            let since = try XCTUnwrap(ISO8601Time.parse(String(match.1)))
            XCTAssertLessThanOrEqual(since, now.addingTimeInterval(-cutoffDays * day), "\(filter)")
        }
    }
}
