import XCTest
@testable import JamfReports

/// What the Source timing card says and how its model runs. The view itself is rendered by the
/// previews and `LocalizationLayoutTests`.
@MainActor
final class SourceTimingCardTests: XCTestCase {

    private func command(
        outcome: SourceTiming.Outcome = .finished, wall: Double? = 12.4, exit: Int? = 0,
        seen: Int = 0, calls: [SourceTiming.Call] = [], bytes: Int? = nil,
        nonSuccess: Int? = nil, retried: Int? = nil, waited: Double? = nil, dropped: Int = 0,
        unanswered: Int? = nil
    ) -> SourceTiming.Command {
        SourceTiming.Command(
            kind: "computers", product: "pro", command: "pro computers list", outcome: outcome,
            exitCode: exit, wallSeconds: wall, callsSeen: seen, droppedLines: dropped,
            throttleWaitSeconds: waited, approxBytesTotal: bytes, nonSuccessCalls: nonSuccess,
            retriedCalls: retried, callsWithoutResponse: unanswered, calls: calls)
    }

    private func call(_ path: String?, headers: Int? = nil, total: Int? = nil) -> SourceTiming.Call {
        SourceTiming.Call(
            method: "GET", path: path, page: nil, pageSize: nil, status: 200, headersMs: headers,
            totalMs: total, size: nil, approxBytes: nil, drained: nil, retry: nil)
    }

    // MARK: - Text

    /// The summary with its non-breaking spaces read as spaces, so the wording is asserted as
    /// written; `testEachFigureOfTheSummaryStaysOnOneLine` pins the non-breaking part.
    private func summary(_ command: SourceTiming.Command, skipReason: String?) -> String {
        SourceTimingText.summary(command, skipReason: skipReason)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testDurationsUseSymbolsAndAbsentIsADash() {
        XCTAssertEqual(SourceTimingText.duration(milliseconds: 412), "412 ms")
        XCTAssertEqual(SourceTimingText.duration(milliseconds: 2_340), "2.3 s")
        XCTAssertEqual(SourceTimingText.duration(milliseconds: 65_000), "1 min 5 s")
        XCTAssertEqual(SourceTimingText.duration(seconds: nil), "—")
        XCTAssertEqual(SourceTimingText.size(bytes: nil), "—")
        XCTAssertEqual(SourceTimingText.duration(seconds: 0), "0 ms", "zero is a measurement")
    }

    func testALineCountAndTheToneOfANonZeroExitAreShown() {
        XCTAssertTrue(summary(
            command(seen: 0, nonSuccess: 0, retried: 0, dropped: 40), skipReason: nil)
            .contains("40 jamf-cli log lines not read"))
        XCTAssertTrue(summary(command(seen: 1, dropped: 1), skipReason: nil)
            .contains("1 jamf-cli log line not read"))
        XCTAssertFalse(summary(command(seen: 1), skipReason: nil)
            .contains("not read"))
        let none = summary(
            command(seen: 0, nonSuccess: 0, retried: 0), skipReason: nil)
        XCTAssertTrue(none.contains("calls with an error response: —") && none.contains("calls retried: —"),
                      "nothing read is not none failed: \(none)")
        XCTAssertEqual(SourceTimingText.tone(command(exit: 0)), .teal)
        XCTAssertEqual(SourceTimingText.tone(command(exit: 4)), .warn)
        XCTAssertEqual(SourceTimingText.tone(command(outcome: .launchFailed, exit: nil)), .danger)
    }

    func testAFinishedCommandThatFailedOrReadNothingIsNotACleanFinish() {
        XCTAssertEqual(SourceTimingText.outcome(command(exit: 0, seen: 2)), "Finished")
        XCTAssertEqual(SourceTimingText.outcome(command(exit: 4, seen: 2)), "Finished with an error")
        XCTAssertEqual(SourceTimingText.outcome(command(outcome: .cancelled, exit: 4)), "Stopped",
                       "only a finished command reads as an error")
        XCTAssertEqual(SourceTimingText.tone(command(exit: 0, seen: 0, dropped: 12)), .warn,
                       "exit 0 with log lines and no call is what a format change looks like")
        XCTAssertEqual(SourceTimingText.tone(command(exit: 0, seen: 0)), .teal,
                       "a command that printed nothing is not flagged by the lines")
        XCTAssertEqual(SourceTimingText.tone(command(outcome: .stoppedAtLimit, exit: nil, seen: 0, dropped: 3)),
                       .warn, "the limit's own tone, unchanged")
    }

    func testEachFigureOfTheSummaryStaysOnOneLine() {
        let text = SourceTimingText.summary(
            command(exit: 4, seen: 3, bytes: 3_355_443, nonSuccess: 1, retried: 0, waited: 1.5,
                    dropped: 2),
            skipReason: nil)
        let figures = ["exit code 4", "took 12.4 s", "3 calls", "about 3.2 MB",
                       "calls with an error response: 1", "calls retried: 0",
                       "2 jamf-cli log lines not read", "rate-limit wait 1.5 s"]
        for figure in figures {
            let kept = figure.replacingOccurrences(of: " ", with: "\u{00A0}")
            XCTAssertTrue(text.contains(kept), "\(figure) must not split across lines: \(text)")
        }
        XCTAssertTrue(text.contains("  ·  "), "the pieces still break at the dot")
    }

    func testAFinishedCommandThatReadNoCallHasItsOwnWordNotJustAColour() {
        let readNothing = command(exit: 0, seen: 0, dropped: 12)
        XCTAssertEqual(SourceTimingText.outcome(readNothing), "Finished, no calls read")
        XCTAssertEqual(SourceTimingText.tone(readNothing), .warn)
        XCTAssertNotEqual(SourceTimingText.outcome(readNothing),
                          SourceTimingText.outcome(command(exit: 0, seen: 2)))
        XCTAssertEqual(SourceTimingText.outcome(command(exit: 0, seen: 0)), "Finished",
                       "a command that printed nothing is a plain finish")
        XCTAssertEqual(SourceTimingText.outcome(command(exit: 4, seen: 0, dropped: 12)),
                       "Finished with an error", "the exit code's word comes first")
    }

    func testSizesAreBase1024AndACallWithoutAResponseIsCounted() {
        XCTAssertEqual(SourceTimingText.size(bytes: 3_355_443), "3.2 MB")
        let text = summary(
            command(seen: 3, bytes: 10, nonSuccess: 0, retried: 0, unanswered: 2), skipReason: nil)
        XCTAssertTrue(text.contains("2 calls without a response"), text)
        XCTAssertTrue(summary(
            command(seen: 3, nonSuccess: 0, retried: 0, unanswered: 1), skipReason: nil)
            .contains("1 call without a response"))
        XCTAssertFalse(summary(
            command(seen: 3, nonSuccess: 0, retried: 0, unanswered: 0), skipReason: nil)
            .contains("without a response"))
    }

    func testTheRunButtonSaysHowManyCommandsItWillTime() {
        XCTAssertEqual(SourceTimingText.timeButton(ticked: 0), "Time selected")
        XCTAssertEqual(SourceTimingText.timeButton(ticked: 1), "Time 1 command")
        XCTAssertEqual(SourceTimingText.timeButton(ticked: 3), "Time 3 commands")
    }

    func testCallsAreSingularPluralAndNOfMWhenTheCapKeptFewer() {
        XCTAssertEqual(SourceTimingText.calls(command(seen: 1, calls: [call("/a")])), "1 call")
        XCTAssertEqual(SourceTimingText.calls(command(seen: 0)), "0 calls")
        let kept = Array(repeating: call("/a"), count: 3)
        XCTAssertEqual(SourceTimingText.calls(command(seen: 3, calls: kept)), "3 calls")
        XCTAssertEqual(SourceTimingText.calls(command(seen: 1_400, calls: kept)),
                       "the 3 slowest of 1400 calls", "numbers format under POSIX: no separator")
        XCTAssertEqual(SourceTimingText.calls(command(seen: 9, calls: [call("/a")])),
                       "the slowest of 9 calls")
    }

    /// Fitting the record to its file cap can leave a command none of its calls; "1 call" would
    /// read as one call with its detail shown.
    func testACommandFittingLeftNoCallsSaysSoInsteadOfCountingThemAsKept() {
        XCTAssertEqual(SourceTimingText.calls(command(seen: 1, calls: [])), "1 call, none kept")
        XCTAssertEqual(SourceTimingText.calls(command(seen: 40, calls: [])),
                       "40 calls, none kept")
    }

    func testTheSlowestCallNamesItsPathOrSaysTheCallsRanInParallel() {
        let calls = [call("/api/v1/a", headers: 20, total: 90), call("/api/v1/b", headers: 30, total: 700),
                     call("/api/v1/c", headers: 900)]
        XCTAssertEqual(SourceTimingText.slowest(command(calls: calls)),
                       "slowest response 900 ms on /api/v1/c", "headers-only time counts")
        XCTAssertEqual(SourceTimingText.slowest(command(calls: [call(nil, total: 2_000)])),
                       "slowest response 2.0 s, path unknown (parallel calls)")
        XCTAssertEqual(SourceTimingText.slowest(command(calls: [call("/a")])),
                       "slowest response —", "a call with no time is not the slowest")
        XCTAssertEqual(SourceTimingText.slowest(command()), "slowest response —")
    }

    func testTheSummaryShowsADashForEveryValueNobodyMeasured() {
        let text = summary(command(seen: 0), skipReason: nil)
        XCTAssertTrue(text.contains("about —"), text)
        XCTAssertTrue(text.contains("calls with an error response: —"), text)
        XCTAssertTrue(text.contains("calls retried: —"), text)
        XCTAssertFalse(text.contains("rate-limit"), "no wait was reported")
        let measured = summary(
            command(exit: 4, seen: 2, bytes: 3_400_000, nonSuccess: 1, retried: 0, waited: 1.5),
            skipReason: nil)
        XCTAssertTrue(measured.contains("exit code 4"), measured)
        XCTAssertTrue(measured.contains("calls with an error response: 1"), measured)
        XCTAssertTrue(measured.contains("calls retried: 0"), "zero is shown as 0, not a dash")
        XCTAssertTrue(measured.contains("rate-limit wait 1.5 s"), measured)
        XCTAssertFalse(summary(command(exit: 0), skipReason: nil).contains("exit code"))
    }

    func testARowThatNeverRanSaysWhy() {
        XCTAssertEqual(
            summary(command(outcome: .skipped, wall: nil), skipReason: "turned off in Settings"),
            "turned off in Settings")
        XCTAssertEqual(
            summary(command(outcome: .skipped, wall: nil), skipReason: nil),
            "Not offered for this workspace any more")
        XCTAssertEqual(summary(command(outcome: .launchFailed, wall: nil), skipReason: nil),
                       "jamf-cli could not be started")
        XCTAssertEqual(summary(command(outcome: .cancelled, wall: nil), skipReason: nil),
                       "Stopped before it began")
    }

    func testEachOutcomeHasADistinctLabelAndOnlyFailureIsRed() {
        let outcomes: [SourceTiming.Outcome] = [
            .finished, .stoppedAtLimit, .cancelled, .launchFailed, .skipped]
        XCTAssertEqual(Set(outcomes.map(SourceTimingText.outcome)).count, outcomes.count)
        XCTAssertEqual(outcomes.filter { SourceTimingText.tone($0) == .danger }, [.launchFailed])
    }

    func testRefusalsReadAsSentencesTheCardCanShow() {
        XCTAssertEqual(
            SourceTimingText.message(for: SourceTimingService.Refusal.needsNewerJamfCLI(installed: "1.37.0")),
            "Needs jamf-cli 1.38.0 or later; this Mac has 1.37.0")
        XCTAssertEqual(
            SourceTimingText.message(for: SourceTimingService.Refusal.needsNewerJamfCLI(installed: nil)),
            "Needs jamf-cli 1.38.0 or later; jamf-cli was not found")
        XCTAssertEqual(
            SourceTimingText.message(for: SourceTimingService.Refusal.blocked("not ready")), "not ready")
        XCTAssertEqual(
            SourceTimingText.message(for: CLIBridgeError.timingInProgress),
            CLIBridgeError.timingInProgress.errorDescription)
    }

    // MARK: - Model

    private func model(
        executor: StubTimingExecutor = StubTimingExecutor(), version: String? = "1.38.0",
        directory: URL
    ) -> SourceTimingCardModel {
        SourceTimingCardModel(
            executor: executor,
            dependencies: timingDependencies(version: version, directory: directory))
    }

    /// Bounded: a run that never ends fails the test instead of hanging it.
    private func waitUntilIdle(_ model: SourceTimingCardModel) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while model.running {
            guard ContinuousClock.now < end else { throw SourceTimingFlag.TimedOut() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testARunShowsItsResultAndTheSavedFile() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let cardModel = model(
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            directory: folder)
        cardModel.start(profile: "lab", kinds: ["computers"])
        XCTAssertTrue(cardModel.running)
        try await waitUntilIdle(cardModel)
        XCTAssertNil(cardModel.failure)
        XCTAssertNil(cardModel.progress)
        XCTAssertEqual(cardModel.shown?.record.commands.map(\.outcome), [.finished])
        XCTAssertEqual(cardModel.shown?.saved, .file(folder.appendingPathComponent("source-timing.json")))
    }

    func testARefusedRunShowsTheReasonAndNoResult() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor()
        let cardModel = model(executor: executor, version: "1.37.0", directory: try timingTempFolder())
        cardModel.start(profile: "lab", kinds: ["computers"])
        try await waitUntilIdle(cardModel)
        XCTAssertEqual(cardModel.failure, "Needs jamf-cli 1.38.0 or later; this Mac has 1.37.0")
        XCTAssertNil(cardModel.shown)
        XCTAssertTrue(executor.asks.isEmpty)
    }

    func testStopEndsTheRunAndKeepsWhatWasRead() async throws {
        _ = useTemporaryTickLock()
        let entered = SourceTimingFlag(), release = SourceTimingFlag()
        let executor = StubTimingExecutor(
            captures: ["computers": timingCapture(timingCall("/api/v4/computers-inventory"))],
            beforeAnswer: { _ in
                entered.set()
                try? await release.wait()
            })
        let cardModel = model(executor: executor, directory: try timingTempFolder())
        cardModel.start(profile: "lab", kinds: ["computers", "scripts"])
        try await entered.wait()
        cardModel.stop()
        release.set()
        try await waitUntilIdle(cardModel)
        XCTAssertEqual(cardModel.shown?.record.commands.map(\.outcome), [.cancelled, .cancelled])
        XCTAssertEqual(executor.asks.map(\.kind), ["computers"])
    }

    func testARunThatIsNotKeptLeavesTheUnreadableFileNote() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        try Data("not json".utf8).write(to: folder.appendingPathComponent("source-timing.json"))
        let cardModel = model(
            executor: StubTimingExecutor(captures: ["computers": timingCapture([], exit: 3)]),
            directory: folder)
        await cardModel.loadSaved(profile: "lab")
        XCTAssertTrue(cardModel.savedUnreadable)
        cardModel.start(profile: "lab", kinds: ["computers"])
        try await waitUntilIdle(cardModel)
        XCTAssertEqual(cardModel.shown?.saved, .notKept)
        XCTAssertTrue(cardModel.savedUnreadable, "the unreadable file is still there")

        let kept = model(
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]), directory: folder)
        await kept.loadSaved(profile: "lab")
        kept.start(profile: "lab", kinds: ["computers"])
        try await waitUntilIdle(kept)
        XCTAssertFalse(kept.savedUnreadable, "a new file replaces the unreadable one")
    }

    func testASecondStartWhileRunningDoesNothing() async throws {
        _ = useTemporaryTickLock()
        let release = SourceTimingFlag()
        let executor = StubTimingExecutor(beforeAnswer: { _ in
            try? await release.wait()
        })
        let cardModel = model(executor: executor, directory: try timingTempFolder())
        cardModel.start(profile: "lab", kinds: ["computers"])
        cardModel.start(profile: "lab", kinds: ["scripts"])
        release.set()
        try await waitUntilIdle(cardModel)
        XCTAssertEqual(executor.asks.map(\.kind), ["computers"])
        cardModel.start(profile: "lab", kinds: [])
        XCTAssertFalse(cardModel.running, "nothing ticked is not a run")
    }

    func testTheSavedResultLoadsAtOpenAndANewerRunIsNotReplacedByIt() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let executor = StubTimingExecutor(captures: [
            "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
        ])
        let first = model(executor: executor, directory: folder)
        first.start(profile: "lab", kinds: ["computers"])
        try await waitUntilIdle(first)

        let reopened = model(directory: folder)
        await reopened.loadSaved(profile: "lab")
        // The file keeps whole seconds (iso8601), so the start time is compared to a second.
        XCTAssertEqual(reopened.shown?.record.commands, first.shown?.record.commands)
        XCTAssertEqual(
            reopened.shown?.record.startedAt.timeIntervalSince1970 ?? 0,
            first.shown?.record.startedAt.timeIntervalSince1970 ?? -10, accuracy: 1)
        XCTAssertEqual(reopened.shown?.saved, .file(folder.appendingPathComponent("source-timing.json")))

        let running = model(executor: executor, directory: folder)
        running.start(profile: "lab", kinds: ["scripts"])
        try await waitUntilIdle(running)
        let newer = running.shown
        await running.loadSaved(profile: "lab")
        XCTAssertEqual(running.shown, newer)
    }

    func testAFileThatIsNotReadIsShownAsUnreadableNotAsNoResult() async throws {
        let folder = try timingTempFolder()
        try Data("not json".utf8).write(to: folder.appendingPathComponent("source-timing.json"))
        let cardModel = model(directory: folder)
        await cardModel.loadSaved(profile: "lab")
        XCTAssertTrue(cardModel.savedUnreadable)
        XCTAssertNil(cardModel.shown)

        let empty = model(directory: try timingTempFolder())
        await empty.loadSaved(profile: "lab")
        XCTAssertFalse(empty.savedUnreadable, "no file is simply no result")
        XCTAssertNil(empty.shown)
    }
}
