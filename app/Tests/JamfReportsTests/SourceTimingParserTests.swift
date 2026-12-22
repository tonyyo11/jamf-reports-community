import XCTest
@testable import JamfReports

/// The `-v` line shapes `SourceTimingParser` reads. The fixtures under
/// `Fixtures/jamf-cli/verbose-1.38.0/` are real 1.38.0 captures (scrubbed); the retry, throttle,
/// not-drained and request-framing shapes were not seen in any capture, so those tests use lines
/// written from the 1.38.0 format strings (`internal/client/client.go`, `wirestats.go`) and say so.
final class SourceTimingParserTests: XCTestCase {

    private func fixtureLines(_ name: String) throws -> [String] {
        let url = TestFixtures.dir("jamf-cli/verbose-1.38.0/\(name).txt")
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func parse(_ lines: String...) -> SourceTimingParser.Result {
        SourceTimingParser.parse(lines: lines)
    }

    // MARK: - Captured shapes

    func testAJamfProListAnswersChunkedAndTheSizeComesOnTheBodyLine() throws {
        let result = SourceTimingParser.parse(lines: try fixtureLines("pro-computers-list"))
        XCTAssertEqual(result.callsSeen, 1)
        XCTAssertEqual(result.calls, [SourceTiming.Call(
            method: "GET", path: "/api/v4/computers-inventory", page: 0, pageSize: 2000,
            status: 200, headersMs: 184, totalMs: 228, size: "73.3 KB", approxBytes: 75_059,
            drained: true)])
        XCTAssertEqual(result.droppedLines, 1, "the page_fetch progress event is not a call")
        XCTAssertEqual(result.approxBytesTotal, 75_059)
        XCTAssertEqual(result.nonSuccessCalls, 0)
    }

    func testProtectAnnouncesItsLengthSoThereIsNoBodyLine() throws {
        let result = SourceTimingParser.parse(lines: try fixtureLines("protect-computers-list"))
        XCTAssertEqual(result.calls, [SourceTiming.Call(
            method: "POST", path: "/app", status: 200, headersMs: 475, size: "5.0 KB",
            approxBytes: 5_120)])
        XCTAssertNil(result.calls[0].totalMs, "no body line, so no end-of-body time")
        XCTAssertNil(result.calls[0].drained)
        XCTAssertEqual(result.droppedLines, 0)
    }

    func testSecurityCloudLogsInThenPagesWithPageSizeInCamelCase() throws {
        let result = SourceTimingParser.parse(lines: try fixtureLines("security-risk-list"))
        XCTAssertEqual(result.calls.map(\.path), ["/v1/login", "/risk/v2/devices"])
        XCTAssertEqual(result.calls.map(\.method), ["POST", "GET"])
        XCTAssertEqual(result.calls[1].page, 0)
        XCTAssertEqual(result.calls[1].pageSize, 100)
        XCTAssertEqual(result.calls.map(\.headersMs), [365, 113])
        XCTAssertEqual(result.calls.map(\.totalMs), [365, 114])
        XCTAssertEqual(result.calls.map(\.approxBytes), [325, 5_734])
    }

    func testASchoolListIsOneCall() throws {
        let result = SourceTimingParser.parse(lines: try fixtureLines("school-devices-list"))
        XCTAssertEqual(result.calls, [SourceTiming.Call(
            method: "GET", path: "/api/devices", status: 200, headersMs: 527, totalMs: 528,
            size: "15.2 KB", approxBytes: 15_565, drained: true)])
    }

    /// Requests come in clusters before their responses, and a response names no URL (P6). The
    /// totals stay right and no call claims a path it cannot know.
    func testAParallelReportKeepsItsTotalsAndNamesNoPathItCannotKnow() throws {
        let lines = try fixtureLines("pro-report-patch-status")
        let result = SourceTimingParser.parse(lines: lines)
        let requests = lines.filter { $0.hasPrefix("--> ") }.count
        XCTAssertEqual(result.callsSeen, requests)
        XCTAssertEqual(lines.filter { $0.hasPrefix("<-- ") }.count, requests, "every call answered")
        XCTAssertEqual(result.calls.count, requests)
        XCTAssertEqual(result.droppedLines, 1, "the 'Fetching summaries' progress line")
        XCTAssertEqual(result.nonSuccessCalls, 0)
        XCTAssertTrue(result.calls.allSatisfy { $0.status == 200 })
        let paths = result.calls.compactMap(\.path)
        XCTAssertEqual(paths.first, "/api/v3/patch-software-title-configurations",
                       "the first call was alone when its response came")
        XCTAssertLessThan(paths.count, requests / 2, "most calls overlapped, so most have no path")
        XCTAssertEqual(result.approxBytesTotal, bodyBytes(in: lines),
                       "every body line counts toward the total, attributed or not")
        let encoded = try String(
            data: SourceTiming.encoder().encode(result.calls), encoding: .utf8) ?? ""
        XCTAssertFalse(encoded.contains("example.jamfcloud.com"))
        XCTAssertFalse(encoded.contains("9001"), "a path ID never reaches the record")
    }

    /// The sum of the `[resp body SIZE UNIT, …]` figures, read with a separate scan.
    private func bodyBytes(in lines: [String]) -> Int {
        let scale = ["B": 1.0, "KB": 1024.0, "MB": 1024.0 * 1024]
        return lines.filter { $0.contains("[resp body ") }.reduce(0) { sum, line in
            let words = line.split(separator: " ")
            let value = Double(words[2]) ?? 0
            return sum + Int((value * (scale[String(words[3].dropLast(words[3].hasSuffix(",") ? 1 : 0))] ?? 0)).rounded())
        }
    }

    // MARK: - Pairing

    func testTwoOutstandingRequestsLoseTheirPathsAndTheirBodiesCountOnlyInTheTotal() {
        let result = parse(
            "--> GET https://h.example/api/v1/a?page=0&page-size=10",
            "--> GET https://h.example/api/v1/b",
            "<-- HTTP/2.0 200 OK (10ms)",
            "    [resp body 1.0 KB, 12ms total]",
            "<-- HTTP/2.0 200 OK (20ms)",
            "    [resp body 2.0 KB, 22ms total]")
        XCTAssertEqual(result.callsSeen, 2)
        XCTAssertEqual(result.calls.map(\.path), [nil, nil])
        XCTAssertEqual(result.calls.map(\.page), [nil, nil])
        XCTAssertEqual(result.calls.map(\.status), [200, 200])
        XCTAssertEqual(result.calls.map(\.headersMs), [10, 20])
        XCTAssertEqual(result.calls.map(\.totalMs), [nil, nil])
        XCTAssertEqual(result.calls.map(\.size), [nil, nil])
        XCTAssertEqual(result.approxBytesTotal, 3_072)
    }

    func testARequestWithNoReplyHasNoStatusAndNoTime() {
        let result = parse("--> GET https://h.example/api/v1/jamf-pro-version")
        XCTAssertEqual(result.callsSeen, 1)
        XCTAssertNil(result.calls[0].status)
        XCTAssertNil(result.calls[0].headersMs)
        XCTAssertEqual(result.calls[0].path, "/api/v1/jamf-pro-version")
        XCTAssertEqual(result.nonSuccessCalls, 0, "no reply is not a non-2xx reply")
    }

    func testAResponseWithNoRequestIsStillACall() {
        let result = parse("<-- HTTP/1.1 503 Service Unavailable (2.31s)")
        XCTAssertEqual(result.callsSeen, 1)
        XCTAssertNil(result.calls[0].method)
        XCTAssertNil(result.calls[0].path)
        XCTAssertEqual(result.calls[0].status, 503)
        XCTAssertEqual(result.calls[0].headersMs, 2_310)
        XCTAssertEqual(result.nonSuccessCalls, 1)
    }

    // MARK: - Shapes written from the 1.38.0 format strings (not in any capture)

    func testAProRetryKeepsOneCallAndCountsTheRetry() {
        let result = parse(
            "--> GET https://h.example/api/v1/scripts",
            "<-- HTTP/2.0 429 Too Many Requests, retrying in 1s (95ms)",
            "<-- HTTP/2.0 200 OK (210ms)",
            "    [resp body 4.5 KB, 215ms total]")
        XCTAssertEqual(result.callsSeen, 1)
        XCTAssertEqual(result.calls[0].retry, 1)
        XCTAssertEqual(result.calls[0].status, 200)
        XCTAssertEqual(result.calls[0].headersMs, 210)
        XCTAssertEqual(result.calls[0].totalMs, 215)
        XCTAssertEqual(result.retriedCalls, 1)
        XCTAssertEqual(result.nonSuccessCalls, 0)
    }

    func testAnSDKRetryIsAFreshRequestCarryingItsRetryNumber() {
        let result = parse(
            "--> GET https://h.example/api/devices",
            "<-- HTTP/2.0 429 Too Many Requests (50ms)",
            "--> GET https://h.example/api/devices (retry 1, waited 2s)",
            "<-- HTTP/2.0 200 OK (60ms)")
        XCTAssertEqual(result.calls.map(\.status), [429, 200])
        XCTAssertEqual(result.calls.map(\.retry), [nil, 1])
        XCTAssertEqual(result.nonSuccessCalls, 1)
        XCTAssertEqual(result.retriedCalls, 1)
    }

    func testRequestFramingNotesAreAcceptedAndAnyOtherNoteDropsTheLine() {
        let accepted = parse(
            "--> POST https://h.example/app (req 1.5 KB)",
            "--> POST https://h.example/upload (chunked, attempt 2/3)",
            "--> POST https://h.example/upload (1024 bytes)",
            "--> POST https://h.example/app (req 1.5 KB) (retry 2, waited 1s)")
        XCTAssertEqual(accepted.callsSeen, 4)
        XCTAssertEqual(accepted.droppedLines, 0)
        XCTAssertEqual(accepted.calls.map(\.retry), [nil, nil, nil, 2])

        let refused = parse(
            "--> GET https://h.example/api/v1/a (token abc123)",
            "--> GET https://h.example/api/v1/a (req lots)",
            "--> GET https://h.example/api/v1/a (retry x, waited 1s)")
        XCTAssertEqual(refused.callsSeen, 0)
        XCTAssertEqual(refused.droppedLines, 3)
    }

    func testAThrottleWaitIsSummedAndABodyThatWasNotDrainedSaysSo() {
        let result = parse(
            "--- waited 1.5s for the gateway rate-limit window",
            "--> GET https://h.example/api/v1/a",
            "--- waited 1m2s for the gateway rate-limit window",
            "<-- HTTP/2.0 200 OK (80ms)",
            "    [resp body 1.2 KB read, not drained, 3.1s total]")
        XCTAssertEqual(result.throttleWaitSeconds ?? 0, 63.5, accuracy: 0.001)
        XCTAssertEqual(result.calls[0].drained, false)
        XCTAssertEqual(result.calls[0].totalMs, 3_100)
        XCTAssertEqual(result.calls[0].size, "1.2 KB")
    }

    func testNoThrottleLineMeansNoThrottleFigure() {
        XCTAssertNil(parse("--> GET https://h.example/api/v1/a").throttleWaitSeconds)
    }

    // MARK: - Unknown lines and the cap

    func testALineOfAnyOtherShapeIsCountedAndNeverStored() {
        let result = parse(
            "Error: 401 Unauthorized for https://secret.example/api/v1/x",
            "{\"event\":\"page_fetch\",\"fetched\":5,\"total\":5}",
            "--> GET not-a-url",
            "--> get https://h.example/api/v1/a",
            "<-- garbage",
            "<-- HTTP/2.0 200 OK (soon)",
            "    [resp body lots]",
            "--- waited a while",
            "",
            "   ")
        XCTAssertEqual(result.callsSeen, 0)
        XCTAssertEqual(result.droppedLines, 8, "blank lines are not counted")
        XCTAssertTrue(result.calls.isEmpty)
    }

    func testTheAppsOwnTimeoutLineIsNotAJamfCLILineItMissed() {
        let result = parse("\(CLIBridge.timedOutLinePrefix)60s — stopped", "--> GET https://h.example/api/v1/a")
        XCTAssertEqual(result.droppedLines, 0)
        XCTAssertEqual(result.callsSeen, 1)
    }

    func testAThousandAndOneCallsKeepTheThousandSlowestInArrivalOrder() {
        var lines: [String] = []
        for index in 1...1_001 {
            let ms = index == 500 ? 9_999 : index
            lines.append("--> GET https://h.example/api/v1/scripts")
            lines.append("<-- HTTP/2.0 200 OK (\(ms)ms)")
        }
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 1_001)
        XCTAssertEqual(result.calls.count, SourceTiming.callCap)
        XCTAssertTrue(result.calls.contains { $0.headersMs == 9_999 }, "the slowest survives")
        XCTAssertFalse(result.calls.contains { $0.headersMs == 1 }, "the fastest is the one cut")
        let expected = (1...1_001).map { $0 == 500 ? 9_999 : $0 }.filter { $0 != 1 }
        XCTAssertEqual(
            result.calls.compactMap(\.headersMs), expected,
            "arrival order is kept: the slow call stays between 499 and 501")
    }

    // MARK: - Which body a late line belongs to

    func testASerialCallsBodyLineGoesToThatCall() {
        let result = parse(
            "--> GET https://h.example/api/v1/a", "<-- HTTP/2.0 200 OK (10ms)",
            "    [resp body 1.0 KB, 900ms total]",
            "--> GET https://h.example/api/v1/b", "<-- HTTP/2.0 200 OK (20ms)",
            "    [resp body 2.0 KB, 30ms total]")
        XCTAssertEqual(result.calls.map(\.path), ["/api/v1/a", "/api/v1/b"])
        XCTAssertEqual(result.calls.map(\.totalMs), [900, 30])
    }

    /// A's body line comes after B's request and B's header: B was alone when it was answered,
    /// but A's body was still owed, so neither line is given to a call. The bytes still count.
    func testALateBodyLineIsNotGivenToTheCallThatWasAnsweredAfterIt() {
        let result = parse(
            "--> GET https://h.example/api/v1/a", "<-- HTTP/2.0 200 OK (10ms)",
            "--> GET https://h.example/api/v1/b", "<-- HTTP/2.0 200 OK (20ms)",
            "    [resp body 1.0 KB, 900ms total]",
            "    [resp body 2.0 KB, 30ms total]")
        XCTAssertEqual(result.calls.map(\.path), ["/api/v1/a", "/api/v1/b"])
        XCTAssertEqual(result.calls.map(\.totalMs), [nil, nil])
        XCTAssertEqual(result.approxBytesTotal, 3 * 1_024)
        // Once both bodies came, the next serial call is whole again.
        let after = parse(
            "--> GET https://h.example/api/v1/a", "<-- HTTP/2.0 200 OK (10ms)",
            "--> GET https://h.example/api/v1/b", "<-- HTTP/2.0 200 OK (20ms)",
            "    [resp body 1.0 KB, 900ms total]", "    [resp body 2.0 KB, 30ms total]",
            "--> GET https://h.example/api/v1/c", "<-- HTTP/2.0 200 OK (5ms)",
            "    [resp body 1.0 KB, 7ms total]")
        XCTAssertEqual(after.calls.map(\.totalMs), [nil, nil, 7])
    }

    func testTheCapDoesNotChangeTheTotals() {
        var lines: [String] = []
        for _ in 1...1_001 {
            lines.append("--> GET https://h.example/api/v1/scripts")
            lines.append("<-- HTTP/2.0 404 Not Found (5ms)")
            lines.append("    [resp body 1.0 KB, 5ms total]")
        }
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.nonSuccessCalls, 1_001)
        XCTAssertEqual(result.approxBytesTotal, 1_001 * 1_024)
        XCTAssertEqual(result.calls.count, SourceTiming.callCap)
    }

    // MARK: - Hostile and odd input

    func testARequestWithUndeclaredLengthIsStillARequest() {
        // Written from wirestats.go's `RequestNote` (` (req chunked)`); no capture shows it.
        let result = parse(
            "--> POST https://h.example/api/v1/scripts (req chunked)",
            "<-- HTTP/2.0 201 Created (30ms)")
        XCTAssertEqual(result.calls.map(\.method), ["POST"])
        XCTAssertEqual(result.calls.map(\.path), ["/api/v1/scripts"])
    }

    func testAWordThatIsNotAnHTTPMethodIsNotARequest() {
        let result = parse("--> JOHNSMITH https://h.example/JSSResource/computers/match/jsmith")
        XCTAssertEqual(result.callsSeen, 0)
        XCTAssertEqual(result.droppedLines, 1)
    }

    func testMoreClassicSelectorsTemplateTheirValue() {
        let paths = [
            "/JSSResource/computers/match/jsmith",
            "/JSSResource/accounts/groupname/site-admins",
            "/JSSResource/ldapservers/id/3/user/jsmith",
        ].map { SourceTimingParser.target(of: "https://h.example\($0)"[...])?.path }
        XCTAssertEqual(paths, [
            "/JSSResource/computers/match/{id}",
            "/JSSResource/accounts/groupname/{id}",
            "/JSSResource/ldapservers/id/{id}/user/{id}",
        ])
    }

    /// Classic URLs alternate a selector word and its value after the resource, so a value is
    /// `{id}` whatever it reads like, selector known or not.
    func testClassicValuesAreTemplatedByPositionNotByAWordList() {
        let paths = [
            "/JSSResource/policies/category/lab-wide",
            "/JSSResource/policies/createdBy/jdoe",
            "/JSSResource/computers/udid/abcdef",
            "/JSSResource/somefuturething/anyselector/acme",
            "/JSSResource/computers/id/12/subset/basic",
            "/JSSResource/policies",
        ].map { SourceTimingParser.target(of: "https://h.example\($0)"[...])?.path }
        XCTAssertEqual(paths, [
            "/JSSResource/policies/category/{id}",
            "/JSSResource/policies/{id}/{id}",
            "/JSSResource/computers/udid/{id}",
            "/JSSResource/somefuturething/anyselector/{id}",
            "/JSSResource/computers/id/{id}/subset/{id}",
            "/JSSResource/policies",
        ])
    }

    // MARK: - A request that got no reply

    /// An SDK retry after a transport failure prints a new request with no reply to the first.
    /// The first is unanswered; the reply belongs to the retry, and no path is blanked.
    func testAnUnansweredRequestIsCountedAndDoesNotShiftTheLaterPairing() {
        let result = parse(
            "--> GET https://h.example/api/devices",
            "--> GET https://h.example/api/devices (retry 1, waited 2s)",
            "<-- HTTP/2.0 200 OK (60ms)",
            "--> GET https://h.example/api/groups",
            "<-- HTTP/2.0 200 OK (40ms)")
        XCTAssertEqual(result.callsSeen, 3)
        XCTAssertEqual(result.calls.map(\.status), [nil, 200, 200])
        XCTAssertEqual(result.calls.map(\.path), ["/api/devices", "/api/devices", "/api/groups"])
        XCTAssertEqual(result.calls.map(\.retry), [nil, 1, nil])
        XCTAssertEqual(result.callsWithoutResponse, 1)
        XCTAssertEqual(result.nonSuccessCalls, 0, "no reply is not a non-2xx reply")
    }

    func testARequestStillOpenWhenTheLogEndsIsUnanswered() {
        let result = parse(
            "--> GET https://h.example/api/devices",
            "<-- HTTP/2.0 200 OK (60ms)",
            "--> GET https://h.example/api/groups")
        XCTAssertEqual(result.callsWithoutResponse, 1)
    }

    func testTheCapKeepsAnUnansweredCallBeforeTheSlowestAnsweredOne() {
        let answered = SourceTiming.Call(path: "/api/a", status: 200, headersMs: 90_000)
        let unanswered = SourceTiming.Call(path: "/api/b")
        XCTAssertEqual(
            SourceTiming.slowest([answered, unanswered, answered], keeping: 1), [unanswered])
    }

    /// Requests that never get a reply cannot pile up without bound: the oldest is given up on,
    /// so pairing stays cheap and a path is blanked only for the few that can be in flight.
    func testManyUnansweredRequestsAreGivenUpOnInsteadOfStayingOpen() {
        var lines = (1...200).map { _ in "--> GET https://h.example/api/devices" }
        lines.append("<-- HTTP/2.0 200 OK (60ms)")
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 200)
        XCTAssertEqual(result.callsWithoutResponse, 199)
        XCTAssertLessThanOrEqual(result.calls.filter { $0.path == nil }.count, 64)
    }

    /// More requests in flight than the open list holds: every one still gets its reply, so none
    /// is counted unanswered and no reply becomes a call of its own.
    func testMoreRequestsInFlightThanTheOpenListHoldsAreAllAnswered() {
        for count in [65, 70, 130] {
            var lines = (1...count).map { _ in "--> GET https://h.example/api/devices" }
            lines += (1...count).map { _ in "<-- HTTP/2.0 200 OK (60ms)" }
            let result = SourceTimingParser.parse(lines: lines)
            XCTAssertEqual(result.callsSeen, count, "\(count) requests")
            XCTAssertEqual(result.callsWithoutResponse, 0, "\(count) requests")
            XCTAssertEqual(result.calls.map(\.status), Array(repeating: 200, count: count))
            XCTAssertEqual(result.calls.filter { $0.path != nil }.count, 0,
                           "with several outstanding no path is claimed")
        }
    }

    func testARequestGivenUpOnStaysUnansweredWhenFewerRepliesCame() {
        var lines = (1...65).map { _ in "--> GET https://h.example/api/devices" }
        lines += (1...64).map { _ in "<-- HTTP/2.0 200 OK (60ms)" }
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 65)
        XCTAssertEqual(result.callsWithoutResponse, 1)
        XCTAssertEqual(
            result.calls[0].path, "/api/devices", "the one nothing answered keeps its path")
    }

    /// A rate-limit reply is not the answer: it never claims a request given up on, and the
    /// body line after a late reply adds to the total without being pinned to a call.
    func testARetryingReplyAndABodyLineDoNotDisturbTheGivenUpAccounting() {
        var lines = (1...65).map { _ in "--> GET https://h.example/api/devices" }
        lines += (1...64).map { _ in "<-- HTTP/2.0 200 OK (60ms)" }
        lines.append("<-- HTTP/2.0 429 Too Many Requests, retrying in 1s (95ms)")
        var result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 66, "the retrying reply is a call of its own")
        XCTAssertNil(result.calls[0].status, "the given-up request is not claimed by it")
        XCTAssertEqual(result.callsWithoutResponse, 2)

        // 64 replies carry their own size, so no body is owed for them; the 65th is the late
        // reply of the request given up on, with no size, and the body line after it is its
        // own. It counts in the total, and no call takes it: with the old pairing it would land
        // on the late call.
        lines = (1...65).map { _ in "--> GET https://h.example/api/devices" }
        lines += (1...64).map { _ in "<-- HTTP/2.0 200 OK (60ms, resp 1.0 KB)" }
        lines.append("<-- HTTP/2.0 200 OK (60ms)")
        lines.append("    [resp body 1.0 KB, 12ms total]")
        result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 65)
        XCTAssertEqual(result.callsWithoutResponse, 0)
        XCTAssertEqual(result.approxBytesTotal, 65 * 1_024, "the body counts in the total")
        XCTAssertEqual(result.calls.filter { $0.size == "1.0 KB" }.count, 64)
        let unsized = result.calls.filter { $0.size == nil }
        XCTAssertEqual(unsized.count, 1, "the late call is pinned to no body: whose it is was never known")
        XCTAssertNil(unsized.first?.totalMs)
        XCTAssertEqual(unsized.first?.status, 200, "it is answered, only its body is unpinned")
    }

    func testNoCallsMeansNoCountsRatherThanZeros() {
        let result = parse("Error: something else", "<-- garbage")
        XCTAssertEqual(result.callsSeen, 0)
        XCTAssertNil(result.nonSuccessCalls)
        XCTAssertNil(result.retriedCalls)
        XCTAssertNil(result.callsWithoutResponse)
        XCTAssertNil(result.approxBytesTotal)
    }

    /// A lying size or retry value is a number a hostile server or proxy can print: the sums
    /// saturate and the retry number is bounded, so no input aborts the app.
    func testAnAbsurdRetryNumberIsBoundedInsteadOfTrappingOnTheNextRetry() {
        let result = parse(
            "--> GET https://h.example/api/v1/a (retry 9223372036854775807, waited 1s)",
            "<-- HTTP/2.0 429 Too Many Requests, retrying in 1s (95ms)",
            "<-- HTTP/2.0 429 Too Many Requests, retrying in 1s (95ms)")
        XCTAssertEqual(result.callsSeen, 1)
        XCTAssertEqual(result.calls[0].retry, SourceTimingParser.maxRetry)
        XCTAssertEqual(result.retriedCalls, 1)
    }

    func testManyHugeAnnouncedSizesSaturateTheByteTotal() {
        // 999999.0 GB is the largest one value can be (about 1.07e15 bytes); about 8,600 of them
        // pass Int.max.
        let lines = Array(
            repeating: "<-- HTTP/2.0 200 OK (1ms, resp 999999.0 GB)", count: 9_000)
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 9_000)
        XCTAssertEqual(result.approxBytesTotal, Int.max)
        XCTAssertEqual(result.nonSuccessCalls, 0)
    }

    func testManyHugeBodyLinesSaturateTheByteTotal() {
        var lines: [String] = []
        for _ in 1...9_000 {
            lines.append("--> GET https://h.example/api/v1/a")
            lines.append("<-- HTTP/2.0 200 OK (1ms)")
            lines.append("    [resp body 999999.0 GB, 1ms total]")
        }
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 9_000)
        XCTAssertEqual(result.approxBytesTotal, Int.max)
    }

    /// The size is stored as the text jamf-cli printed, so a number of any length would make a
    /// record the file's read cap refuses.
    func testASizeNumberOfAnyLengthIsNotAShape() {
        let zeros = String(repeating: "0", count: 5_000)
        XCTAssertNil(SourceTimingParser.size("\(zeros)1.0 KB"[...]))
        XCTAssertEqual(SourceTimingParser.size("999999.999 GB"[...])?.text, "999999.999 GB")
        let result = parse("<-- HTTP/2.0 200 OK (1ms, resp \(zeros)1.0 KB)")
        XCTAssertEqual(result.callsSeen, 0)
        XCTAssertEqual(result.droppedLines, 1)
    }

    /// The position rule starts at the last Classic root, as the cut does: a root word in the
    /// server's own path must not move which segment is a value.
    func testTheClassicPositionRuleStartsAtTheLastRoot() {
        XCTAssertEqual(
            SourceTimingParser.target(
                of: "https://h.example/JSSResource/JSSResource/policies/category/finance"[...])?.path,
            "/JSSResource/JSSResource/policies/category/{id}")
    }

    /// With no start the root is the last Classic root; a value named like it must not move the
    /// position rule off the root in front of it.
    func testAValueNamedLikeTheClassicRootDoesNotMoveThePositionRule() {
        XCTAssertEqual(
            SourceTimingParser.target(
                of: "https://h.example/JSSResource/policies/category/JSSResource/createdBy/jdoe"[...])?.path,
            "/JSSResource/policies/category/JSSResource/{id}/{id}")
    }

    /// An empty value moves every later segment one place back, so nothing after it is kept. A
    /// doubled slash in front of the API and a trailing one are not values.
    func testNothingAfterAnEmptySegmentIsKept() {
        let target: (String) -> String? = { SourceTimingParser.target(of: $0[...])?.path }
        XCTAssertEqual(
            target("https://h/JSSResource/computers/name//subset/basic"),
            "/JSSResource/computers/name/{id}/{id}/{id}")
        XCTAssertEqual(target("https://h//JSSResource/policies"), "/JSSResource/policies")
        XCTAssertEqual(target("https://h/api/v1/computers/"), "/api/v1/computers")
        XCTAssertEqual(
            SourceTimingParser.target(
                of: "https://h/jamf//JSSResource/policies"[...], basePaths: [["jamf"]])?.path,
            "/JSSResource/policies")
    }

    /// An empty value in front of the last root word, which the cut starts at, masks what
    /// follows too.
    func testAnEmptySegmentInFrontOfTheCutKeepsNothing() {
        let start = SourceTimingParser.PathStart(
            roots: ["api", "uapi", "JSSResource"], versionFallback: false)
        XCTAssertEqual(
            SourceTimingParser.target(
                of: "https://h/JSSResource/computergroups/name//api/secretname"[...],
                start: start)?.path,
            "/{id}/{id}")
    }

    /// A profile URL that holds `JSSResource` itself must not take the root off with the base.
    func testTheBasePathStripStopsAtTheClassicRoot() {
        XCTAssertEqual(
            SourceTimingParser.target(
                of: "https://h/x/JSSResource/policies/id/3"[...],
                basePaths: [["x", "JSSResource"]])?.path,
            "/JSSResource/policies/id/{id}")
    }

    func testAKeptWordIsCappedAndSoIsThePathDepth() {
        let word64 = String(repeating: "a", count: 64)
        XCTAssertEqual(
            SourceTimingParser.target(of: "https://h/\(word64)"[...])?.path, "/\(word64)")
        XCTAssertEqual(
            SourceTimingParser.target(of: "https://h/\(word64)a"[...])?.path, "/{id}")
        let deep = (1...40).map { _ in "a" }.joined(separator: "/")
        let path = SourceTimingParser.target(of: "https://h/\(deep)"[...])?.path
        XCTAssertEqual(path, "/" + Array(repeating: "a", count: 16).joined(separator: "/") + "/{id}")
    }
}
