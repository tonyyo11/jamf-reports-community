import XCTest
@testable import JamfReports

/// A read jamf-cli 1.40 sends again after `--timeout` prints `-->` once, then one notice per
/// retry (`no answer to GET <path> after D; sending it again in D (retry N of M)`), then the
/// last attempt's `<--` alone. The fixture is a real capture; the two-retry, unanswered and
/// parallel shapes are written from it (a second notice has the same words with the next pause).
final class SourceTimingRetryTests: XCTestCase {
    private func parse(_ lines: String...) -> SourceTimingParser.Result {
        SourceTimingParser.parse(lines: lines)
    }

    private static let notice1 =
        "no answer to GET /JSSResource/restrictedsoftware after 10s; sending it again in 5s (retry 1 of 2)"
    private static let notice2 =
        "no answer to GET /JSSResource/restrictedsoftware after 10s; sending it again in 10s (retry 2 of 2)"
    private static let request = "--> GET http://jss.example.test/JSSResource/restrictedsoftware"

    func testTheCapturedRetryIsRecognisedAndTheWholeWaitIsTheCallsTime() throws {
        let url = TestFixtures.dir("jamf-cli/verbose-1.40.0/pro-classic-list-retried.txt")
        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.callsSeen, 1)
        let call = result.calls[0]
        XCTAssertEqual(call.path, "/JSSResource/restrictedsoftware")
        XCTAssertEqual(call.status, 200)
        XCTAssertEqual(call.headersMs, 20, "the last attempt's own time stays as printed")
        XCTAssertEqual(call.retry, 1)
        XCTAssertEqual(call.retryWaitMs, 15_000, "10 s of silence and the 5 s pause")
        XCTAssertEqual(call.elapsedMs, 15_020, "the time from the first request line")
        XCTAssertEqual(result.retriedCalls, 1)
        XCTAssertEqual(result.droppedLines, 1, "only the plain-HTTP warning is unread")
    }

    func testTwoRetriesCountTwiceAndAddUp() {
        let result = parse(
            Self.request, Self.notice1, Self.notice2, "<-- HTTP/1.0 200 OK (20ms, resp 32 B)")
        XCTAssertEqual(result.calls[0].retry, 2)
        XCTAssertEqual(result.calls[0].retryWaitMs, 35_000)
        XCTAssertEqual(result.droppedLines, 0)
    }

    func testARetriedCallThatNeverAnswersStaysUnansweredAndKeepsTheWaitSoFar() {
        let result = parse(Self.request, Self.notice1)
        let call = result.calls[0]
        XCTAssertNil(call.status, "no response line: never shown as an answer")
        XCTAssertEqual(call.retry, 1)
        XCTAssertEqual(call.retryWaitMs, 15_000)
        XCTAssertEqual(result.callsWithoutResponse, 1)
        XCTAssertNil(call.elapsedMs, "an unanswered call has no response time, only its wait so far")
    }

    func testTheNoticeFindsItsOwnCallAmongSeveralOutstanding() {
        let result = parse(
            "--> GET http://jss.example.test/api/v1/scripts",
            Self.request,
            Self.notice1)
        XCTAssertNil(result.calls[0].retry)
        XCTAssertEqual(result.calls[1].retry, 1)
    }

    func testTheNoticePathIsRedactedLikeTheRequestPath() {
        let result = parse(
            "--> GET http://jss.example.test/JSSResource/computers/name/lab-mac",
            "no answer to GET /JSSResource/computers/name/lab-mac after 10s; "
                + "sending it again in 5s (retry 1 of 2)",
            "<-- HTTP/1.0 200 OK (3ms, resp 32 B)")
        XCTAssertEqual(result.calls[0].path, "/JSSResource/computers/name/{id}")
        XCTAssertEqual(result.calls[0].retry, 1)
    }

    func testANoticeOfAnotherShapeIsDroppedAndAttachesToNothing() {
        let odd = [
            "no answer to FETCH /JSSResource/restrictedsoftware after 10s; "
                + "sending it again in 5s (retry 1 of 2)",
            "no answer to GET /JSSResource/restrictedsoftware after soon; "
                + "sending it again in 5s (retry 1 of 2)",
            "no answer to GET /JSSResource/restrictedsoftware after 10s; "
                + "sending it again in 5s (retry x of 2)",
            "no answer to GET JSSResource/restrictedsoftware after 10s; "
                + "sending it again in 5s (retry 1 of 2)",
        ]
        for line in odd {
            let result = parse(Self.request, line)
            XCTAssertEqual(result.droppedLines, 1, line)
            XCTAssertNil(result.calls[0].retry, line)
        }
    }

    func testANoticeForNoOpenCallIsCountedUnreadAndChangesNothing() {
        let result = parse(Self.notice1)
        XCTAssertEqual(result.droppedLines, 1)
        XCTAssertEqual(result.callsSeen, 0)
        XCTAssertNil(result.retriedCalls, "nothing read is not zero")
    }

    func testTheWaitIsBoundedWhateverTheLinesSay() {
        let huge = "no answer to GET /JSSResource/restrictedsoftware after 999999s; "
            + "sending it again in 999999s (retry 1 of 2)"
        let result = parse(Self.request, huge, huge, huge)
        XCTAssertEqual(result.calls[0].retryWaitMs, SourceTimingParser.maxWaitMs,
                       "the wait is read and held at the cap, not left out")
    }
    func testASecondRequestOnTheSamePathGetsTheNoticeNotTheAnsweredFirst() {
        let result = parse(
            Self.request, "<-- HTTP/1.0 200 OK (4ms, resp 32 B)",
            Self.request, Self.notice1, "<-- HTTP/1.0 200 OK (6ms, resp 32 B)")
        XCTAssertNil(result.calls[0].retry)
        XCTAssertNil(result.calls[0].retryWaitMs)
        XCTAssertEqual(result.calls[1].retry, 1)
        XCTAssertEqual(result.calls[1].retryWaitMs, 15_000)
    }

    func testANoticeAfterTheAnswerAttachesToNothing() {
        let result = parse(
            Self.request, "<-- HTTP/1.0 200 OK (4ms, resp 32 B)", Self.notice1)
        XCTAssertNil(result.calls[0].retry, "the call was answered before the notice")
        XCTAssertEqual(result.droppedLines, 1)
        XCTAssertNil(result.retriedCalls, "a retry was seen but not tied to a call: not zero")
    }

    /// The captured paged read: the request line has `?page=1&page-size=5`, the notice names the
    /// path alone.
    func testAPagedReadsNoticeHasNoQueryAndStillAttaches() throws {
        let url = TestFixtures.dir("jamf-cli/verbose-1.40.0/pro-computers-list-paged-retried.txt")
        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.calls[0].path, "/api/v4/computers-inventory")
        XCTAssertEqual(result.calls[0].page, 1)
        XCTAssertEqual(result.calls[0].retry, 1)
        XCTAssertEqual(result.calls[0].retryWaitMs, 15_000)
        XCTAssertEqual(result.droppedLines, 1, "only the plain-HTTP warning")
    }

    func testTwoOpenRequestsOnOnePathLeaveTheNoticeUnreadNotGuessed() {
        let result = parse(
            "--> GET http://jss.example.test/api/v1/scripts?page=0&page-size=2000",
            "--> GET http://jss.example.test/api/v1/scripts?page=1&page-size=2000",
            "no answer to GET /api/v1/scripts after 10s; sending it again in 5s (retry 1 of 2)")
        XCTAssertTrue(result.calls.allSatisfy { $0.retry == nil })
        XCTAssertEqual(result.droppedLines, 1, "an unattributed retry is counted as unread")
        XCTAssertNil(result.retriedCalls, "a retry was seen but not tied to a call: not zero")
    }

    /// A response that blanks the open paths leaves a request whose address is unknown, and it
    /// may be the one the notice names, so a new request on that path does not take the notice.
    func testANoticeWaitsOutAnOpenRequestWhoseAddressIsUnknown() {
        let result = parse(
            "--> GET http://jss.example.test/api/v1/a", "--> GET http://jss.example.test/api/v1/b",
            "<-- HTTP/1.0 200 OK (4ms, resp 32 B)", "--> GET http://jss.example.test/api/v1/a",
            "no answer to GET /api/v1/a after 10s; sending it again in 5s (retry 1 of 2)")
        XCTAssertTrue(result.calls.allSatisfy { $0.retry == nil })
        XCTAssertEqual(result.droppedLines, 1)
        XCTAssertNil(result.retriedCalls)
    }

    /// With two requests out, a response line cannot say whose it is. The oldest open request
    /// takes it, so adding that request's retry wait to it would time one call with another's
    /// answer: the retry stays counted, the wait is dropped.
    func testARetryWaitIsNotAddedToAnAmbiguouslyAttributedResponse() {
        let result = parse(
            "--> GET http://jss.example.test/api/v1/a", "--> GET http://jss.example.test/api/v1/b",
            "no answer to GET /api/v1/a after 2m0s; sending it again in 5s (retry 1 of 2)",
            "<-- HTTP/1.0 200 OK (1000ms, resp 32 B)")
        XCTAssertEqual(result.calls[0].retry, 1)
        XCTAssertNil(result.calls[0].retryWaitMs, "the answer may be the other request's")
        XCTAssertEqual(result.retriedCalls, 1)
        XCTAssertNil(result.calls[0].elapsedMs, "a dropped wait is unknown, not zero")
        XCTAssertEqual(result.calls[0].leastElapsedMs, 1_000)
        let command = SourceTiming.Command(
            kind: "k", product: "pro", command: "pro k list", outcome: .finished,
            wallSeconds: 130, callsSeen: 1, droppedLines: 0, calls: result.calls)
        let shown = SourceTimingText.slowest(command)
        XCTAssertTrue(shown.hasPrefix("slowest response at least "), shown)
    }

    /// A wait dropped on one call makes the longest known time a floor; the path is the request
    /// that sets it, which the line does not call the slowest.
    func testTheFloorNamesTheRequestThatSetsIt() {
        let command = SourceTiming.Command(
            kind: "k", product: "pro", command: "pro k list", outcome: .finished,
            wallSeconds: 130, callsSeen: 2, droppedLines: 0,
            calls: [
                SourceTiming.Call(totalMs: 10, retryWaitUnknown: true),
                SourceTiming.Call(path: "/api/v1/a", totalMs: 2_000),
            ])
        XCTAssertEqual(
            SourceTimingText.slowest(command), "a response took at least 2.0 s: /api/v1/a")
    }

    func testARetryThatMatchedStillCountsWhenNothingIsUnmatched() {
        let result = parse(Self.request, Self.notice1, "<-- HTTP/1.0 200 OK (6ms, resp 32 B)")
        XCTAssertEqual(result.retriedCalls, 1)
    }

    func testAResponseThatBlanksTheOpenPathsLeavesALaterNoticeUnattached() {
        let result = parse(
            Self.request, "--> GET http://jss.example.test/api/v1/scripts",
            "<-- HTTP/1.0 200 OK (4ms, resp 32 B)", Self.notice1)
        XCTAssertTrue(result.calls.allSatisfy { $0.retry == nil })
        XCTAssertEqual(result.droppedLines, 1, "unattributed, so counted as unread")
    }

    func testTheRetryCountIsCappedLikeEveryOtherRetryCount() {
        let lines = [Self.request] + Array(repeating: Self.notice1, count: 1_100)
        let result = SourceTimingParser.parse(lines: lines)
        XCTAssertEqual(result.calls[0].retry, SourceTimingParser.maxRetry)
    }

    func testTheElapsedTimeSaturatesAndIgnoresANegativeWait() {
        var call = SourceTiming.Call(totalMs: Int.max, retryWaitMs: 1)
        XCTAssertEqual(call.elapsedMs, Int.max)
        call = SourceTiming.Call(totalMs: 900, retryWaitMs: -5)
        XCTAssertEqual(call.elapsedMs, 900)
    }

    func testARetriedCallThatIsFastByItselfSurvivesTheCut() {
        let retried = SourceTiming.Call(
            method: "GET", path: "/a", status: 200, headersMs: 20, retryWaitMs: 15_000)
        let slow = SourceTiming.Call(method: "GET", path: "/b", status: 200, totalMs: 900)
        let quick = SourceTiming.Call(method: "GET", path: "/c", status: 200, totalMs: 30)
        let kept = SourceTiming.slowest([quick, retried, slow], keeping: 2)
        XCTAssertEqual(kept.map(\.path), ["/a", "/b"])
    }
}
