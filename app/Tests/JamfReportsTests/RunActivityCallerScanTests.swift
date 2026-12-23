import XCTest

/// A run that goes without asking the Mac to stay awake: no one seam covers every run, so
/// `RunActivity` is asked at the holds (`CLIBridge.beginHold`, `TickLock.holdingForRun`), the
/// tick and `backupRun`. A collect or a `holdingForRun` caller that sits inside none of them
/// would let the Mac doze off partway. A long read that takes no tick lock (Backup, the health
/// audit, the group analysis) asks on its own, and each such `begin` is counted too. A count
/// must equal its baseline: above it, put the new site inside one of those holds and add it
/// here with the hold that covers it; below it, lower the baseline in the same change, so a
/// removed site cannot come back unnoticed. A read that asks on its own holds the Mac awake for
/// as long as its call runs, so that call carries a `timeout:` (Backup's is `backupRun`'s own
/// parameter).
final class RunActivityCallerScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    private static let collect = #"CollectRouter\s*\.\s*run\s*\("#
    /// Not the declaration (`func holdingForRun(`), only a call.
    private static let hold = #"(?<!func )holdingForRun\s*\("#

    /// The calls of `pattern` in `source`, comments left out.
    static func calls(_ pattern: String, in source: String) throws -> Int {
        let text = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
            .joined(separator: "\n")
        return try NSRegularExpression(pattern: pattern)
            .numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    /// Per file: the calls, and the hold that covers them.
    private static let collects: [String: (count: Int, hold: String)] = [
        "App/HeadlessRun.swift":
            (1, "A scheduled run: the tick's due run or `--scheduled-run`, in `holdingForRun`."),
        "CLI/ReportCommands.swift":
            (1, "The collect command, inside `CLIRun.exclusively`, which is `holdingForRun`."),
        "Services/CLIBridge.swift":
            (1, "The GUI collect, inside `holdingTickLock(purpose: .collect)`."),
        "Services/WorkspaceStore+Automation.swift":
            (2, "The remediation and catch-up collects, each inside `holdingTickLock`."),
    ]

    private static let holds: [String: (count: Int, hold: String)] = [
        "App/Tick.swift": (1, "`runScheduleExclusively`, naming a \"Scheduled run\"."),
        "CLI/JamfReportsCLI.swift": (1, "`CLIRun.exclusively`, naming a \"Command-line run\"."),
    ]

    private static let begin = #"RunActivity\s*\.\s*begin\s*\("#

    /// A call that asks for itself, not through a hold: a long read that takes no tick lock.
    private static let begins: [String: (count: Int, hold: String)] = [
        "App/Tick.swift": (1, "The tick's due runs, the gaps between them and the digest."),
        "Services/CLIBridge+TickLock.swift": (1, "`beginHold`, every GUI hold."),
        "Services/CLIBridge.swift": (3, "Backup, the health audit and the group analysis."),
        "Services/TickScheduler.swift": (2, "`holdingForRun`, with and without the lock file."),
    ]

    private func counts(of pattern: String) throws -> [String: Int] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: Self.sources.appendingPathComponent(relative), encoding: .utf8)
            let hits = try Self.calls(pattern, in: text)
            if hits > 0 { found[relative] = hits }
        }
        return found
    }

    private func assertAtBaseline(
        _ found: [String: Int], _ sites: [String: (count: Int, hold: String)], seam: String
    ) {
        let baseline = sites.mapValues(\.count)
        XCTAssertFalse(found.isEmpty, "the scan found no \(seam): the path or pattern is broken")
        let above = found.filter { $0.value > baseline[$0.key] ?? 0 }
            .map { "\($0.key): \($0.value) (baseline \(baseline[$0.key] ?? 0))" }.sorted()
        XCTAssertTrue(
            above.isEmpty,
            "a new \(seam) call must sit inside a hold that asks RunActivity, then be added "
                + "here with that hold:\n" + above.joined(separator: "\n"))
        let below = baseline.filter { found[$0.key, default: 0] < $0.value }
            .map { "\($0.key): \(found[$0.key, default: 0]) (baseline \($0.value))" }.sorted()
        XCTAssertTrue(
            below.isEmpty,
            "a \(seam) call was removed: lower its baseline:\n" + below.joined(separator: "\n"))
    }

    func testTheCountingFindsACallAndLeavesCommentsAndTheDeclaration() throws {
        let hits = [
            ("try await CollectRouter.run(workspace: w)", 1),
            ("try await CollectRouter\n    .run(workspace: w)", 1),
            ("let a = CollectRouter.run(x)\nlet b = CollectRouter.run (y)", 2),
        ]
        for (fixture, expected) in hits {
            XCTAssertEqual(try Self.calls(Self.collect, in: fixture), expected, fixture)
        }
        XCTAssertEqual(
            try Self.calls(Self.hold, in: "try await lock.holdingForRun(limit: l) { 1 }"), 1)
        let misses = [
            "// try await CollectRouter.run(workspace: w)",
            "    /// `CollectRouter.run(` is the seam",
            "CollectRouter.runRefusal(profile: p)",
        ]
        for fixture in misses {
            XCTAssertEqual(try Self.calls(Self.collect, in: fixture), 0, fixture)
        }
        let declaration = "    func holdingForRun<T: Sendable>(\n        limit: Int"
        XCTAssertEqual(try Self.calls(Self.hold, in: declaration), 0)
    }

    /// The text of every `runAndCapture(...)` call from `RunActivity.begin("label")` to the next
    /// begin: the calls a hold of that name covers (the Health audit's request covers its platform
    /// pass too). A mention in a comment is not a call. Empty when there is no such begin or call.
    static func callsAfter(begin label: String, in source: String) -> [String] {
        guard let begin = source.range(of: "RunActivity.begin(\"\(label)\")") else { return [] }
        let stop = source.range(
            of: "RunActivity.begin(", range: begin.upperBound..<source.endIndex)?.lowerBound
            ?? source.endIndex
        var calls: [String] = []
        var from = begin.upperBound
        while let call = source.range(of: "runAndCapture(", range: from..<stop) {
            from = call.upperBound
            let lineStart = source[..<call.lowerBound].lastIndex(of: "\n")
                .map { source.index(after: $0) } ?? source.startIndex
            if source[lineStart..<call.lowerBound].contains("//") { continue }
            var depth = 1
            var end = call.upperBound
            while end < source.endIndex, depth > 0 {
                if source[end] == "(" { depth += 1 } else if source[end] == ")" { depth -= 1 }
                end = source.index(after: end)
            }
            calls.append(String(source[call.upperBound..<end]))
        }
        return calls
    }

    /// The call's arguments name a limit: `timeout:` followed by a value, not `nil`, and not in a
    /// comment.
    static func hasTimeout(_ call: String) -> Bool {
        call.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
            .range(of: #"timeout:\s*(?!nil\b)[A-Za-z_(.]"#, options: .regularExpression) != nil
    }

    func testTheCallScanReadsTheArgumentsOfTheCallAfterABegin() {
        let bounded = """
            RunActivity.begin("A")
            let (code, data) = try await runAndCapture(
                executable: bin, arguments: args, timeout: ReportEngine.collectKindTimeout,
                onLine: watcher.forwarding(to: onLine))
            """
        let unbounded = bounded.replacingOccurrences(
            of: " timeout: ReportEngine.collectKindTimeout,", with: "")
        let nilLimit = bounded.replacingOccurrences(
            of: "ReportEngine.collectKindTimeout", with: "nil")
        let commented = unbounded.replacingOccurrences(
            of: "arguments: args,", with: "arguments: args, // timeout: limit,")
        let callOf = { (text: String) in
            Self.callsAfter(begin: "A", in: text).map(Self.hasTimeout)
        }
        XCTAssertEqual(callOf(bounded), [true])
        for text in [unbounded, nilLimit, commented] {
            XCTAssertEqual(callOf(text), [false], text)
        }
        XCTAssertEqual(Self.callsAfter(begin: "B", in: bounded), [])
    }

    /// One request can cover more than one call (the Health audit's platform pass), and every
    /// call up to the next request needs its limit: the second one without it is caught, a
    /// call after the next request belongs to that one, and a comment is not a call.
    func testTheCallScanReadsEveryCallUpToTheNextBegin() {
        let two = """
            RunActivity.begin("A")
            let first = try await runAndCapture(arguments: a, timeout: limit)
            // runAndCapture( is the seam
            let second = try? await runAndCapture(arguments: b, timeout: limit)
            RunActivity.begin("B")
            let other = try await runAndCapture(arguments: c)
            """
        let callOf = { (label: String, text: String) in
            Self.callsAfter(begin: label, in: text).map(Self.hasTimeout)
        }
        XCTAssertEqual(callOf("A", two), [true, true])
        XCTAssertEqual(callOf("B", two), [false])
        let secondUnbounded = two.replacingOccurrences(
            of: "arguments: b, timeout: limit", with: "arguments: b")
        XCTAssertEqual(callOf("A", secondUnbounded), [true, false])
    }

    /// The reads that hold the Mac awake around one jamf-cli call (every `RunActivity.begin` in
    /// `CLIBridge` but the backup, which takes `backupTimeout` through `run`) would hold it until
    /// the app quits if the call hung: each takes a limit. A new begin is covered by name.
    func testTheReadsThatAskForThemselvesBoundTheirJamfCLICall() throws {
        let source = try String(
            contentsOf: Self.sources.appendingPathComponent("Services/CLIBridge.swift"),
            encoding: .utf8)
        let named = source.matches(of: /RunActivity\.begin\("([^"]+)"\)/).map { String($0.1) }
        // A begin whose label is not a literal would be skipped by the match above.
        XCTAssertEqual(source.matches(of: /RunActivity\.begin\(/).count, named.count)
        let labels = named.filter { $0 != "Backup" }
        XCTAssertTrue(labels.contains("Health audit"), "the scan found no labels: broken")
        for label in labels {
            let calls = Self.callsAfter(begin: label, in: source)
            XCTAssertFalse(calls.isEmpty, "\(label): no jamf-cli call after its request")
            for call in calls {
                XCTAssertTrue(Self.hasTimeout(call), "\(label): a jamf-cli call has no timeout")
            }
        }
        XCTAssertEqual(
            Self.callsAfter(begin: "Health audit", in: source).count, 2,
            "the audit and its platform pass: the scan reads both")
    }

    func testEveryCollectIsInsideAHoldThatAsksForAwake() throws {
        assertAtBaseline(try counts(of: Self.collect), Self.collects, seam: "CollectRouter.run")
    }

    func testEveryDirectRequestIsAccountedFor() throws {
        assertAtBaseline(try counts(of: Self.begin), Self.begins, seam: "RunActivity.begin")
    }

    func testEveryHoldingForRunCallerNamesItsRun() throws {
        assertAtBaseline(try counts(of: Self.hold), Self.holds, seam: "holdingForRun")
    }
}
