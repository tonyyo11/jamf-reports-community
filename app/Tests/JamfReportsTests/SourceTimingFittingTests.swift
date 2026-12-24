import XCTest
@testable import JamfReports

/// The saved record fits the 1 MB read cap however large the run, and a self-hosted server's own URL
/// path is not kept. Both failed silently before: the card and the bundle refused the file the
/// run had just saved, and `/acmecorp/` led every stored path.
@MainActor
final class SourceTimingFittingTests: XCTestCase {

    private func call(_ path: String, ms: Int) -> SourceTiming.Call {
        SourceTiming.Call(
            method: "GET", path: path, page: 0, pageSize: 100, status: 200, headersMs: ms,
            totalMs: ms + 5, size: "73.3 KB", approxBytes: 75_059, drained: true, retry: nil)
    }

    /// The longest path the parser keeps: 16 segments of 64 plain characters.
    private var longestPath: String {
        "/" + Array(repeating: String(repeating: "a", count: 64), count: 16).joined(separator: "/")
    }

    private func saturated(path: String) -> SourceTiming {
        let commands = (1...SourceTiming.commandCap).map { index in
            SourceTiming.Command(
                kind: "k\(index)", product: "pro", command: "pro k\(index) list",
                outcome: .finished, exitCode: 0, wallSeconds: 60, callsSeen: 5_000,
                droppedLines: 0, throttleWaitSeconds: nil, approxBytesTotal: 1, nonSuccessCalls: 0,
                retriedCalls: 0,
                calls: (0..<SourceTiming.callCap).map { call(path, ms: $0) })
        }
        return SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: commands)
    }

    func testFiveSaturatedCommandsOfTheLongestPathsStillFitTheReadCap() throws {
        let record = saturated(path: longestPath)
        let limit = BoundedFile.documentLimit
        XCTAssertGreaterThan(try SourceTiming.encoder().encode(record).count, limit,
                             "the premise: the full record does not fit")
        let fitted = try record.fitting(limit: limit)
        XCTAssertLessThanOrEqual(try SourceTiming.encoder().encode(fitted).count, limit)
        XCTAssertEqual(fitted.commands.map(\.callsSeen), Array(repeating: 5_000, count: 5),
                       "what was seen is still said")
        for command in fitted.commands {
            XCTAssertFalse(command.calls.isEmpty)
            let times = command.calls.map { $0.headersMs ?? 0 }
            XCTAssertEqual(times, times.sorted(), "arrival order is kept")
            XCTAssertGreaterThanOrEqual(command.calls.map { $0.headersMs ?? 0 }.min() ?? 0,
                                        SourceTiming.callCap - command.calls.count,
                                        "the slowest calls are the ones kept")
        }
    }

    func testARecordThatFitsIsLeftAlone() throws {
        var record = saturated(path: "/api/v1/scripts")
        for index in record.commands.indices {
            record.commands[index].calls = Array(record.commands[index].calls.prefix(10))
        }
        XCTAssertEqual(try record.fitting(limit: BoundedFile.documentLimit), record)
    }

    /// A retry wait hid this call's time, so it has none to rank by. Cut like a fast one, the
    /// "slowest response" above it would lose its "at least".
    func testACallWhoseTimeIsUnknownSurvivesTheCut() {
        var unknown = call("/api/v1/unknown", ms: 1)
        unknown.retryWaitUnknown = true
        let all = [call("/api/v1/slow", ms: 900), unknown, call("/api/v1/fast", ms: 2)]
        XCTAssertEqual(
            SourceTiming.slowest(all, keeping: 2).map(\.path),
            ["/api/v1/slow", "/api/v1/unknown"])
    }

    func testASavedSaturatedRunReadsBackAsAResult() async throws {
        _ = useTemporaryTickLock()
        let diagnostics = try timingTempFolder().appendingPathComponent("lab")
        let dependencies = timingDependencies(directory: diagnostics)
        let lines = (0..<1_500).flatMap { timingCall("/api/v4/computers-inventory", ms: $0) }
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": timingCapture(lines)]),
            dependencies: dependencies)
        XCTAssertEqual(result.record.commands[0].calls.count, SourceTiming.callCap)
        guard case .result(let loaded) = SourceTimingService.load(
            profile: "lab", dependencies: dependencies) else {
            return XCTFail("the saved file was not read back")
        }
        XCTAssertEqual(loaded.commands[0].callsSeen, 1_500)
    }

    // MARK: - The server URL's own path

    func testTheConfiguredURLsPathIsRemovedFromTheFrontOfEveryStoredPath() async throws {
        _ = useTemporaryTickLock()
        let diagnostics = try timingTempFolder().appendingPathComponent("lab")
        let lines = timingCall("/acmecorp/api/v1/computers-inventory", host: "jss.agency.example:8443")
            + timingCall("/Acme_Corp/JSSResource/policies/id/7", host: "jss.agency.example:8443")
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": timingCapture(lines)]),
            dependencies: timingDependencies(
                directory: diagnostics,
                basePaths: { $0 == "lab" ? [["acmecorp"], ["Acme_Corp"]] : [] }))
        XCTAssertEqual(
            result.record.commands[0].calls.map(\.path),
            ["/api/v1/computers-inventory", "/JSSResource/policies/id/{id}"])
        let json = try String(
            contentsOf: diagnostics.appendingPathComponent("source-timing.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("acmecorp"))
        XCTAssertFalse(json.contains("Acme"))
    }

    func testOnlyAWholeLeadingSegmentIsStripped() {
        func path(_ path: String, _ bases: [[String]]) -> String? {
            SourceTimingParser.target(of: "https://h.example\(path)"[...], basePaths: bases)?.path
        }
        XCTAssertEqual(path("/acmecorp/api/v1/x", [["acmecorp"]]), "/api/v1/x")
        XCTAssertEqual(path("/acmecorp", [["acmecorp"]]), "/")
        XCTAssertEqual(path("/acmecorpx/api", [["acmecorp"]]), "/acmecorpx/api", "not a prefix")
        XCTAssertEqual(path("/api/acmecorp", [["acmecorp"]]), "/api/acmecorp", "not leading")
        XCTAssertEqual(path("/a/b/c", [["a"], ["a", "b"]]), "/c", "the longest base wins")
    }

    /// A context named like a selector word would have masked the root after it, and the known
    /// root the redactor keeps from would then have been the version.
    func testAContextNamedLikeASelectorWordLeavesTheRootAfterItIntact() {
        func path(_ path: String) -> String? {
            SourceTimingParser.target(
                of: "https://h.example\(path)"[...], basePaths: [["group"], ["name"]])?.path
        }
        XCTAssertEqual(path("/group/api/v4/computers-inventory"), "/api/v4/computers-inventory")
        XCTAssertEqual(path("/name/JSSResource/computers/name/lab-mac"),
                       "/JSSResource/computers/name/{id}", "a selector after the root still masks")
    }

    func testTheBasePathOfAConfiguredURL() {
        let segments = DiagnosticBundleService.basePathSegments(ofURL:)
        XCTAssertEqual(segments("https://jss.agency.example:8443/acmecorp/"), ["acmecorp"])
        XCTAssertEqual(segments("jss.agency.example/a/b?x=1#f"), ["a", "b"])
        XCTAssertEqual(segments("https://user:pw@jss.example.org"), [])
        XCTAssertEqual(segments("https://acme.jamfcloud.com/"), [])
        XCTAssertEqual(segments(""), [])
    }

    func testBasePathsComeFromTheNamedProfilesConfigEntryOnly() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-cfg-\(UUID().uuidString).yaml")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try """
        profiles:
            lab:
                url: https://jss.agency.example:8443/acmecorp
                auth-method: oauth2
            cloud:
                url: https://acme.jamfcloud.com
                auth-method: oauth2
        """.write(to: file, atomically: true, encoding: .utf8)
        let none = ConnectionStore(url: file.appendingPathExtension("none"))
        XCTAssertEqual(
            DiagnosticBundleService.serverBasePaths(profile: "lab", configURL: file, connections: none),
            [["acmecorp"]])
        XCTAssertEqual(
            DiagnosticBundleService.serverBasePaths(profile: "cloud", configURL: file, connections: none),
            [], "a URL with no path has no base path")
        XCTAssertEqual(
            DiagnosticBundleService.serverBasePaths(profile: "other", configURL: file, connections: none),
            [], "no URL for this login")
        XCTAssertEqual(
            DiagnosticBundleService.serverBasePaths(
                profile: "lab", configURL: file.appendingPathExtension("missing"), connections: none),
            [], "an unreadable config has no URL")
    }

    /// With or without a URL to strip, the words in front of the API are the server's own context
    /// and may read like any word: only what follows a known root is kept.
    func testAPathKeepsOnlyWhatFollowsAKnownRoot() async throws {
        _ = useTemporaryTickLock()
        let diagnostics = try timingTempFolder().appendingPathComponent("lab")
        let lines = timingCall("/acmecorp/api/v1/computers-inventory")
            + timingCall("/acmecorp/zone/JSSResource/policies/id/7")
            + timingCall("/someword/lookup")
            + timingCall("/api/v1/scripts")
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": timingCapture(lines)]),
            dependencies: timingDependencies(directory: diagnostics, basePaths: { _ in [] }))
        XCTAssertEqual(
            result.record.commands[0].calls.map(\.path),
            ["/api/v1/computers-inventory", "/JSSResource/policies/id/{id}", "/{id}",
             "/api/v1/scripts"])
        let json = try String(
            contentsOf: diagnostics.appendingPathComponent("source-timing.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("acmecorp"))
        XCTAssertFalse(json.contains("zone"))
        XCTAssertFalse(json.contains("someword"))
    }

    func testAPathThatStartsWithWordsAfterTheStrippedURLIsAPlaceholder() async throws {
        _ = useTemporaryTickLock()
        let diagnostics = try timingTempFolder().appendingPathComponent("lab")
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(
                    timingCall("/acmecorp/api/v1/a") + timingCall("/lookup/things")),
            ]),
            dependencies: timingDependencies(
                directory: diagnostics, basePaths: { _ in [["acmecorp"]] }))
        XCTAssertEqual(result.record.commands[0].calls.map(\.path), ["/api/v1/a", "/{id}"])
    }
}
