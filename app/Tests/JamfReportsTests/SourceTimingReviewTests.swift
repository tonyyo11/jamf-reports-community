import XCTest
@testable import JamfReports

/// What a run keeps and when: the save inside the hold, the login asked again per row, and a
/// saved file whose times no run could have measured.
@MainActor
final class SourceTimingReviewTests: XCTestCase {
    private let computers = timingCapture(timingCall("/api/v4/computers-inventory"))

    private func saved(_ record: SourceTiming, in folder: URL) throws {
        try SourceTiming.encoder().encode(record)
            .write(to: folder.appendingPathComponent(SourceTimingService.fileName))
    }

    private func record(wallSeconds: Double?, throttle: Double? = nil) -> SourceTiming {
        let command = SourceTiming.Command(
            kind: "computers", product: "jamfPro", command: "pro computers", outcome: .finished,
            exitCode: 0, wallSeconds: wallSeconds, callsSeen: 0, droppedLines: 0,
            throttleWaitSeconds: throttle, approxBytesTotal: nil, nonSuccessCalls: nil,
            retriedCalls: nil, callsWithoutResponse: nil, calls: [])
        return SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: [command])
    }

    /// A second run cannot take the lock between this run's last command and its write, so the
    /// file is the last run's: the directory is asked for the write while the hold is still on.
    func testTheResultIsWrittenWhileTheHoldIsStillOn() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let holds = SourceTimingFlag()
        let base = timingDependencies(directory: folder)
        var dependencies = base
        dependencies.directory = { profile in
            if TickLock.bodyHoldsLock { holds.set() }
            return try base.directory(profile)
        }
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": computers]),
            dependencies: dependencies)
        guard case .file = result.saved else { return XCTFail("\(result.saved)") }
        XCTAssertTrue(holds.isSet, "the save ran after the hold ended")
    }

    /// A wait line that adds up past any run's length is not saved: the file would load as
    /// unreadable and replace the last good result.
    func testARunWhoseWaitsAddUpPastAnyRunKeepsTheLastResult() async throws {
        _ = useTemporaryTickLock()
        let capture = timingCapture(
            timingCall("/api/v4/computers-inventory")
                + ["--- waited 999999h for the gateway rate-limit window"])
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": capture]),
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertFalse(result.record.isWithinBounds, "the wait is the record's own number")
        XCTAssertEqual(result.saved, .notKept)
    }

    /// Collect asks the pin at each step; so does timing, before each add-on row.
    func testARowWhoseLoginTheShareChangedMidRunIsSkippedAndNeverTimed() async throws {
        _ = useTemporaryTickLock()
        let plan = timingPlan(protect: "lab-protect")
        let protectKind = try XCTUnwrap(plan.sources.first { $0.product == .protect }).kind
        let executor = StubTimingExecutor(captures: ["computers": computers])
        let result = try await SourceTimingService.run(
            profile: "lab", kinds: ["computers", protectKind], executor: executor,
            dependencies: timingDependencies(
                plan: plan, protect: "lab-protect", directory: try timingTempFolder(),
                loginAllowed: { _, product, _ in product != .protect }))
        XCTAssertEqual(executor.asks.map(\.kind), ["computers"])
        XCTAssertEqual(result.record.commands.map(\.outcome), [.finished, .skipped])
        XCTAssertEqual(
            result.skipReasons[protectKind]?.contains("changed in the shared config.yaml"), true)
    }

    /// A damaged or hand-made file is "could not read", never a trap on the screen that opens it.
    func testASavedTimeNoRunCouldHaveMeasuredIsUnreadable() throws {
        let folder = try timingTempFolder()
        let dependencies = timingDependencies(directory: folder)
        for value in [1e20, 1e308, -1, SourceTiming.maxSeconds + 1] {
            try saved(record(wallSeconds: value), in: folder)
            XCTAssertEqual(
                SourceTimingService.load(profile: "lab", dependencies: dependencies), .unreadable,
                "wallSeconds \(value)")
        }
        try saved(record(wallSeconds: 12, throttle: 1e20), in: folder)
        XCTAssertEqual(
            SourceTimingService.load(profile: "lab", dependencies: dependencies), .unreadable)
        try saved(record(wallSeconds: SourceTiming.maxSeconds), in: folder)
        guard case .result = SourceTimingService.load(profile: "lab", dependencies: dependencies)
        else { return XCTFail("a value at the bound is a result") }
    }

    func testTheCardShowsADashForATimeItCannotConvert() {
        for value in [1e20, Double.infinity, -Double.infinity, Double.nan, -1] {
            XCTAssertEqual(SourceTimingText.duration(seconds: value), SourceTimingText.dash)
        }
        XCTAssertEqual(SourceTimingText.duration(seconds: 2.34), "2.3 s")
    }
}

/// The card's note that a lock is held clears when the holder goes, without leaving the screen.
@MainActor
final class SourceTimingHoldWatchTests: XCTestCase {
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: [String?]
        init(_ remaining: [String?]) { self.remaining = remaining }
        func next() -> String? {
            lock.withLock { remaining.isEmpty ? nil : remaining.removeFirst() }
        }
    }

    func testAHoldThatEndsClearsTheNoteWithoutReopeningTheScreen() async {
        let answers = Answers(["a tick is running", "a tick is running", nil])
        let model = SourceTimingCardModel(holdReader: { answers.next() })
        await model.watchHold(every: .milliseconds(1))
        XCTAssertNil(model.holdRefusal)
    }

    func testWatchingEndsWhenTheTaskIsCancelled() async {
        let model = SourceTimingCardModel(holdReader: { "held for good" })
        let task = Task { await model.watchHold(every: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await task.value
        XCTAssertEqual(model.holdRefusal, "held for good")
    }
}
