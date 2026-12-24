import XCTest
@testable import JamfReports

/// The run: the gate checked again at run start, the tick-lock hold, one command at a time at
/// collect's limit for its kind, and a record saved owner-only outside the workspace. A stub
/// executor stands in for jamf-cli, which no test runs.
@MainActor
final class SourceTimingServiceTests: XCTestCase {

    private func run(
        kinds: [String], executor: StubTimingExecutor,
        dependencies: SourceTimingService.Dependencies,
        onProgress: @escaping @Sendable (SourceTimingService.Progress) -> Void = { _ in }
    ) async throws -> SourceTimingService.Result {
        try await SourceTimingService.run(
            profile: "lab", kinds: kinds, executor: executor, dependencies: dependencies,
            now: Date(timeIntervalSince1970: 1_800_000_000), onProgress: onProgress)
    }

    // MARK: - The hold and the limits

    func testTheRunHoldsTheTickLockAndGivesEachKindCollectsLimit() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let executor = StubTimingExecutor(captures: [
            "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
        ])
        let result = try await run(
            kinds: ["certificate-authority", "computers"], executor: executor,
            dependencies: timingDependencies(directory: folder))
        XCTAssertEqual(executor.asks.map(\.kind), ["certificate-authority", "computers"])
        XCTAssertEqual(executor.asks.map(\.holdPurpose), [.timing, .timing])
        XCTAssertEqual(
            executor.asks.map(\.timeout),
            [ReportEngine.serverHealthTimeout, ReportEngine.collectKindTimeout],
            "180 s for a server-health kind, the run's kind limit for the rest")
        XCTAssertNil(CLIBridge.holdPurpose, "the hold ends with the run")
        XCTAssertEqual(result.record.commands.map(\.outcome), [.finished, .finished])
        XCTAssertEqual(result.record.commands[1].calls.count, 1)
    }

    func testEachRowRunsAsTheLoginCollectUsesForIt() async throws {
        _ = useTemporaryTickLock()
        let plan = timingPlan(protect: "lab-protect", securityCloud: "lab-security")
        let executor = StubTimingExecutor()
        let result = try await run(
            kinds: ["computers", "protect-overview", ReportEngine.securityRiskKind],
            executor: executor,
            dependencies: timingDependencies(
                plan: plan, protect: "lab-protect", securityCloud: "lab-security",
                directory: try timingTempFolder()))
        XCTAssertEqual(executor.asks.map(\.profile), ["lab", "lab-protect", "lab-security"])
        XCTAssertEqual(
            result.record.commands.map(\.login), ["lab", "lab-protect", "lab-security"],
            "the record names the profile each command was started as")
    }

    /// The action log is read from a date the run's own time sets, as in a collect. A query
    /// dated otherwise asks the server for more and times a call collect does not make.
    func testTheActionLogQueryIsDatedForTheRun() async throws {
        _ = useTemporaryTickLock()
        var inputs = CollectSourcesPlan.Inputs(product: .jamfPro, profile: "lab")
        inputs.installedVersion = "1.40.0"
        inputs.optInList = [ReportEngine.actionLogsKind]
        let executor = StubTimingExecutor()
        _ = try await run(
            kinds: [ReportEngine.actionLogsKind], executor: executor,
            dependencies: timingDependencies(
                version: "1.40.0", plan: CollectSourcesPlan.build(inputs),
                directory: try timingTempFolder()))
        let argv = try XCTUnwrap(executor.asks.first?.command.argv)
        // 31 days before the run's 2027-01-15: the 30-day window and the day before it.
        XCTAssertTrue(
            argv.contains { $0.hasPrefix("createdTime=ge=2026-12-15T00:00:00.000Z,") }, "\(argv)")
    }

    /// The field is the `--profile` value and nothing else; a command nothing started has none,
    /// which reads as unknown and never as the workspace's login.
    func testOnlyAStartedCommandNamesALogin() async throws {
        _ = useTemporaryTickLock()
        let plan = timingPlan(protect: "lab-protect", skip: ["scripts"])
        let protectKind = try XCTUnwrap(plan.sources.first { $0.product == .protect }).kind
        let executor = StubTimingExecutor(failing: ["computers"])
        let result = try await run(
            kinds: ["computers", "scripts", protectKind], executor: executor,
            dependencies: timingDependencies(
                plan: plan, protect: "lab-protect", directory: try timingTempFolder(),
                loginAllowed: { _, product, _ in product != .protect }))
        XCTAssertEqual(
            result.record.commands.map(\.outcome), [.launchFailed, .skipped, .skipped])
        XCTAssertEqual(
            result.record.commands.map(\.login), [nil, nil, nil],
            "a launch failure, a plan skip and a held login were not started as a login")
    }

    /// A run that saves because one command measured calls shows the failed one's row too: it
    /// says the launch failed, so it names no profile it was never started as.
    func testALaunchFailureNamesNoLoginInARunThatMeasuredAnotherCommand() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor(
            captures: ["scripts": timingCapture(timingCall("/api/v1/scripts"))],
            failing: ["computers"])
        let result = try await run(
            kinds: ["computers", "scripts"], executor: executor,
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertEqual(result.record.commands.map(\.outcome), [.launchFailed, .finished])
        XCTAssertEqual(result.record.commands.map(\.login), [nil, "lab"])
    }

    /// The stub executor accepts any name, so this is the store's own rule: a name the launcher
    /// would refuse is never kept, whole or cut.
    func testALoginThatIsNotAUsableProfileNameIsNeverStored() async throws {
        _ = useTemporaryTickLock()
        for name in [String(repeating: "p", count: 200), "lab\u{7}x", " lab"] {
            let executor = StubTimingExecutor()
            let result = try await SourceTimingService.run(
                profile: name, kinds: ["computers"], executor: executor,
                dependencies: timingDependencies(directory: try timingTempFolder()))
            XCTAssertEqual(executor.asks.map(\.profile), [name])
            XCTAssertNil(result.record.commands[0].login, name)
            XCTAssertTrue(result.record.isWithinBounds)
        }
    }

    /// The same run through the real executor, which refuses the name before it starts anything:
    /// a launch failure that names no login, since nothing was started as it.
    func testARefusedLoginIsALaunchFailureAndNamesNoLogin() async throws {
        _ = useTemporaryTickLock()
        let result = try await SourceTimingService.run(
            profile: "lab\u{7}x", kinds: ["computers"],
            executor: DefaultCLIExecutor(bridge: CLIBridge()),
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertEqual(result.record.commands.map(\.outcome), [.launchFailed])
        XCTAssertNil(result.record.commands[0].login)
    }

    func testAHeldLockRefusesTheRunAndRunsNothing() async throws {
        _ = useTemporaryTickLock()
        let started = TestFlag(), finish = TestFlag()
        defer { finish.set() }
        let collect = Task { @MainActor in
            try await CLIBridge.holdingTickLock {
                started.set()
                try await finish.wait()
            }
        }
        try await started.wait()
        let executor = StubTimingExecutor()
        do {
            _ = try await run(
                kinds: ["computers"], executor: executor,
                dependencies: timingDependencies(directory: try timingTempFolder()))
            XCTFail("a collect holds the lock")
        } catch {
            XCTAssertEqual(error as? CLIBridgeError, .collectInProgress)
        }
        XCTAssertTrue(executor.asks.isEmpty)
        finish.set()
        try await collect.value
    }

    // MARK: - The gate at run start

    func testAVersionBelowTheMinimumRunsNothing() async throws {
        for version in ["1.37.0", nil] {
            let executor = StubTimingExecutor()
            do {
                _ = try await run(
                    kinds: ["computers"], executor: executor,
                    dependencies: timingDependencies(
                        version: version, directory: try timingTempFolder()))
                XCTFail("\(version ?? "no jamf-cli") must be refused")
            } catch {
                XCTAssertEqual(
                    error as? SourceTimingService.Refusal,
                    .needsNewerJamfCLI(installed: version))
            }
            XCTAssertTrue(executor.asks.isEmpty)
        }
    }

    func testARunRefusalRunsNothingAndKeepsTheReason() async throws {
        let executor = StubTimingExecutor()
        do {
            _ = try await run(
                kinds: ["computers"], executor: executor,
                dependencies: timingDependencies(
                    refusal: "the environment is not ready", directory: try timingTempFolder()))
            XCTFail("the router's refusal stops the run")
        } catch {
            XCTAssertEqual(
                error as? SourceTimingService.Refusal, .blocked("the environment is not ready"))
        }
        XCTAssertTrue(executor.asks.isEmpty)
    }

    func testATickedKindThePlanNoLongerRunsIsRecordedSkippedAndNeverRun() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor()
        let result = try await run(
            kinds: ["scripts", "computers", "protect-overview"], executor: executor,
            dependencies: timingDependencies(
                plan: timingPlan(skip: ["scripts"]), directory: try timingTempFolder()))
        XCTAssertEqual(executor.asks.map(\.kind), ["computers"])
        XCTAssertEqual(result.record.commands.map(\.kind), ["scripts", "computers", "protect-overview"])
        XCTAssertEqual(result.record.commands.map(\.outcome), [.skipped, .finished, .skipped])
        XCTAssertNotNil(result.skipReasons["scripts"], "the plan says why it dropped out")
        XCTAssertNil(result.skipReasons["protect-overview"], "a row the plan does not have")
        XCTAssertEqual(result.record.commands[0].callsSeen, 0)
        XCTAssertNil(result.record.commands[0].wallSeconds)
    }

    func testARunWithNothingTimeableOrTooManyCommandsIsRefused() async throws {
        let folder = try timingTempFolder()
        let dependencies = timingDependencies(directory: folder)
        do {
            _ = try await run(
                kinds: ["no-such-kind"], executor: StubTimingExecutor(), dependencies: dependencies)
            XCTFail("nothing to time")
        } catch {
            XCTAssertEqual(error as? SourceTimingService.Refusal, .nothingToTime)
        }
        do {
            _ = try await run(
                kinds: Array(repeating: "computers", count: SourceTiming.commandCap + 1),
                executor: StubTimingExecutor(), dependencies: dependencies)
            XCTFail("over the cap")
        } catch {
            XCTAssertEqual(error as? SourceTimingService.Refusal, .tooManyCommands)
        }
    }

    // MARK: - Outcomes

    func testATimeoutKeepsTheCallsReadBeforeIt() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor(captures: [
            "computers": timingCapture(
                timingCall("/api/v4/computers-inventory", ms: 900)
                    + ["--> GET https://h.example/api/v4/computers-inventory?page=1"],
                exit: CLIBridge.exitCodeTimedOut),
        ])
        let result = try await run(
            kinds: ["computers"], executor: executor,
            dependencies: timingDependencies(directory: try timingTempFolder()))
        let command = result.record.commands[0]
        XCTAssertEqual(command.outcome, .stoppedAtLimit)
        XCTAssertNil(command.exitCode, "the timeout marker is the app's, not jamf-cli's")
        XCTAssertEqual(command.callsSeen, 2)
        XCTAssertEqual(command.calls.map(\.status), [200, nil], "the second has no reply")
        XCTAssertEqual(command.callsWithoutResponse, 1)
        XCTAssertNotNil(command.wallSeconds)
    }

    /// A stop at the limit is a measurement (how long it ran) even before one call was read.
    func testAStopAtTheLimitWithNoCallsIsStillKept() async throws {
        _ = useTemporaryTickLock()
        let result = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture([], exit: CLIBridge.exitCodeTimedOut),
            ]),
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertEqual(result.record.commands[0].outcome, .stoppedAtLimit)
        if case .file = result.saved {} else { XCTFail("kept: \(result.saved)") }
    }

    /// A command that failed at once and read no call measured nothing, so it does not replace
    /// the last good result, and it stores no counts.
    func testACommandThatReadNoCallDoesNotReplaceTheLastGoodResult() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let dependencies = timingDependencies(directory: folder)
        let first = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: dependencies)
        XCTAssertEqual(first.saved, .file(folder.appendingPathComponent("source-timing.json")))
        let second = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: ["computers": timingCapture([], exit: 3)]),
            dependencies: dependencies)
        XCTAssertEqual(second.saved, .notKept)
        let command = second.record.commands[0]
        XCTAssertEqual(command.callsSeen, 0)
        XCTAssertNil(command.nonSuccessCalls)
        XCTAssertNil(command.retriedCalls)
        XCTAssertNil(command.callsWithoutResponse)
        guard case .result(let saved) = SourceTimingService.load(
            profile: "lab", dependencies: dependencies) else { return XCTFail("a saved result") }
        XCTAssertEqual(saved.commands[0].calls.count, 1, "the first run's file is untouched")
    }

    func testTheSameKindTwiceInOneRunTimesItOnce() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor()
        let result = try await run(
            kinds: ["computers", "scripts", "computers"], executor: executor,
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertEqual(executor.asks.map(\.kind), ["computers", "scripts"])
        XCTAssertEqual(result.record.commands.map(\.kind), ["computers", "scripts"])
    }

    func testALaunchFailureIsTheOutcomeAndTheRunGoesOn() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor(
            captures: ["scripts": timingCapture(timingCall("/api/v1/scripts"))],
            failing: ["computers"])
        let result = try await run(
            kinds: ["computers", "scripts"], executor: executor,
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertEqual(result.record.commands.map(\.outcome), [.launchFailed, .finished])
        XCTAssertNil(result.record.commands[0].exitCode)
        XCTAssertNil(result.record.commands[0].wallSeconds)
    }

    func testANonZeroExitKeepsItsCallsAndItsCode() async throws {
        _ = useTemporaryTickLock()
        let executor = StubTimingExecutor(captures: [
            "computers": timingCapture(timingCall("/api/v4/computers-inventory", status: "401 Unauthorized"),
                                       exit: 4),
        ])
        let result = try await run(
            kinds: ["computers"], executor: executor,
            dependencies: timingDependencies(directory: try timingTempFolder()))
        XCTAssertEqual(result.record.commands[0].outcome, .finished)
        XCTAssertEqual(result.record.commands[0].exitCode, 4)
        XCTAssertEqual(result.record.commands[0].nonSuccessCalls, 1)
    }

    func testCancellingStopsTheRunningCommandAndRecordsTheRestCancelled() async throws {
        _ = useTemporaryTickLock()
        let entered = TestFlag(), release = TestFlag()
        let executor = StubTimingExecutor(
            captures: ["computers": timingCapture(timingCall("/api/v4/computers-inventory"))],
            beforeAnswer: { _ in
                entered.set()
                try? await release.wait()
            })
        let dependencies = timingDependencies(directory: try timingTempFolder())
        let task = Task { @MainActor in
            try await self.run(
                kinds: ["computers", "scripts"], executor: executor, dependencies: dependencies)
        }
        try await entered.wait()
        task.cancel()
        release.set()
        let result = try await task.value
        XCTAssertEqual(result.record.commands.map(\.outcome), [.cancelled, .cancelled])
        XCTAssertNil(result.record.commands[0].exitCode, "the signal's code is not jamf-cli's")
        XCTAssertEqual(executor.asks.map(\.kind), ["computers"], "the second never started")
        XCTAssertEqual(result.record.commands[0].calls.count, 1, "the first keeps what it read")
        XCTAssertNil(CLIBridge.holdPurpose)
    }

    func testProgressNamesEachCommandThatRuns() async throws {
        _ = useTemporaryTickLock()
        let seen = SourceTimingLog()
        _ = try await run(
            kinds: ["scripts", "computers"], executor: StubTimingExecutor(),
            dependencies: timingDependencies(directory: try timingTempFolder()),
            onProgress: { seen.add($0) })
        XCTAssertEqual(seen.items.map(\.position), [1, 2])
        XCTAssertEqual(seen.items.map(\.total), [2, 2])
        let shown = timingPlan().sources
        XCTAssertEqual(
            seen.items.map(\.command),
            ["scripts", "computers"].map { kind in shown.first { $0.kind == kind }?.command })
        XCTAssertTrue(seen.items.allSatisfy { !$0.command.isEmpty })
    }

    // MARK: - What is written

    func testTheRecordIsSavedOwnerOnlyAndAloneInItsFolder() async throws {
        _ = useTemporaryTickLock()
        let root = try timingTempFolder()
        let diagnostics = root.appendingPathComponent("diagnostics/lab", isDirectory: true)
        let result = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: timingDependencies(directory: diagnostics))
        let file = diagnostics.appendingPathComponent("source-timing.json")
        XCTAssertEqual(result.saved, .file(file))
        XCTAssertEqual(try permissions(file), 0o600)
        XCTAssertEqual(try permissions(diagnostics), 0o700)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: diagnostics.path),
            ["source-timing.json"])
        XCTAssertEqual(
            SourceTimingService.load(
                profile: "lab", dependencies: timingDependencies(directory: diagnostics)),
            .result(result.record))
        XCTAssertEqual(result.record.startedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(result.record.jamfCLIVersion, "1.38.0")
        XCTAssertEqual(result.record.schema, 1)
    }

    func testARunThatMeasuredNothingDoesNotReplaceTheLastResult() async throws {
        _ = useTemporaryTickLock()
        let diagnostics = try timingTempFolder().appendingPathComponent("lab")
        let dependencies = timingDependencies(directory: diagnostics)
        let first = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: dependencies)
        let second = try await run(
            kinds: ["computers"], executor: StubTimingExecutor(failing: ["computers"]),
            dependencies: dependencies)
        XCTAssertEqual(second.saved, .notKept)
        XCTAssertEqual(second.record.commands[0].outcome, .launchFailed, "the card still shows it")
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies),
                       .result(first.record))
    }

    func testAnUnwritableFolderIsReportedNotSwallowed() async throws {
        _ = useTemporaryTickLock()
        let blocker = try timingTempFolder().appendingPathComponent("file")
        try Data().write(to: blocker)
        let result = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: timingDependencies(directory: blocker.appendingPathComponent("lab")))
        XCTAssertEqual(result.saved, .failed)
        XCTAssertEqual(result.record.commands[0].calls.count, 1, "the card still has the result")
    }

    // MARK: - Reading it back

    func testAMissingFileIsNoResultAndAFileThatIsNotReadIsNot() throws {
        let diagnostics = try timingTempFolder()
        let dependencies = timingDependencies(directory: diagnostics)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies), .none)

        let file = diagnostics.appendingPathComponent("source-timing.json")
        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies),
                       .unreadable, "damaged")

        let newer = #"{"schema":2,"startedAt":"2026-12-18T00:00:00Z","commands":[]}"#
        try Data(newer.utf8).write(to: file)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies),
                       .unreadable, "another schema")

        try Data(count: BoundedFile.documentLimit + 1).write(to: file)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies),
                       .unreadable, "over the limit")

        try FileManager.default.removeItem(at: file)
        let target = diagnostics.appendingPathComponent("elsewhere.json")
        try Data("{}".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies),
                       .unreadable, "a link is never followed")
    }

    // MARK: - What a run touches

    func testARunWritesTheResultFileAndNothingElse() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        _ = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: timingDependencies(directory: folder))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path),
            ["source-timing.json"])
    }

    func testAJamfSchoolPlanHasNothingToTime() async throws {
        _ = useTemporaryTickLock()
        var inputs = CollectSourcesPlan.Inputs(product: .jamfSchool, profile: "lab")
        inputs.installedVersion = "1.38.0"
        let executor = StubTimingExecutor()
        do {
            _ = try await run(
                kinds: ["computers"], executor: executor,
                dependencies: timingDependencies(
                    plan: CollectSourcesPlan.build(inputs), directory: try timingTempFolder()))
            XCTFail("a School workspace has no command to time")
        } catch SourceTimingService.Refusal.nothingToTime {
        } catch {
            XCTFail("expected nothingToTime, got \(error)")
        }
        XCTAssertTrue(executor.asks.isEmpty)
    }

    // MARK: - A removed workspace

    func testRemovingAResultTakesNothingElseInItsFolder() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let dependencies = timingDependencies(directory: folder)
        _ = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: dependencies)
        let bundle = folder.appendingPathComponent("bundle.zip")
        try Data("zip".utf8).write(to: bundle)
        try SourceTimingService.remove(profile: "lab", dependencies: dependencies)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies), .none)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.path), "a bundle is the user's")
        try SourceTimingService.remove(profile: "lab", dependencies: dependencies)
    }

    /// A caller that can run again (a merge's journal step, a workspace removal) needs the
    /// failure. A result that is not there is a removal that worked.
    func testRemovingAResultThatCannotBeRemovedThrowsAndAMissingOneDoesNot() async throws {
        _ = useTemporaryTickLock()
        let folder = try timingTempFolder()
        let dependencies = timingDependencies(directory: folder)
        try SourceTimingService.remove(profile: "lab", dependencies: dependencies)
        _ = try await run(
            kinds: ["computers"],
            executor: StubTimingExecutor(captures: [
                "computers": timingCapture(timingCall("/api/v4/computers-inventory")),
            ]),
            dependencies: dependencies)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        XCTAssertThrowsError(try SourceTimingService.remove(
            profile: "lab", dependencies: dependencies))
        XCTAssertNotEqual(
            SourceTimingService.load(profile: "lab", dependencies: dependencies), .none,
            "the result is still there")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try SourceTimingService.remove(profile: "lab", dependencies: dependencies)
        XCTAssertEqual(SourceTimingService.load(profile: "lab", dependencies: dependencies), .none)
        try SourceTimingService.remove(profile: "lab", dependencies: dependencies)
    }

    /// A folder gone with its saved result left behind would hand that result, and the login
    /// names in it, to the next workspace made under the same name. The result goes first, so
    /// a failure ends the removal with the workspace still there to try again.
    func testAWorkspaceStaysWhenItsTimingResultCannotBeRemoved() throws {
        struct Refused: Error {}
        let root = try timingTempFolder()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        for name in ["stuck", "trashStuck"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name, isDirectory: true),
                withIntermediateDirectories: true)
        }
        XCTAssertThrowsError(try ProfileService.removeLocalWorkspace(
            profile: "stuck", forgetTiming: { _ in throw Refused() }))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("stuck").path), "the workspace is kept")
        var trashAsked = false
        XCTAssertThrowsError(try ProfileService.trashLocalWorkspace(
            profile: "trashStuck", trash: { _ in trashAsked = true },
            forgetTiming: { _ in throw Refused() }))
        XCTAssertFalse(trashAsked, "nothing is trashed while its result stays")
        XCTAssertThrowsError(try ProfileService.removeLocalWorkspace(
            profile: "never-made", forgetTiming: { _ in throw Refused() }),
            "a result left by an earlier removal is still one to retire")
    }

    func testRemovingAWorkspaceForgetsItsTimingResult() throws {
        let root = try timingTempFolder()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("gone", isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("trashed", isDirectory: true),
            withIntermediateDirectories: true)
        var forgotten: [String] = []
        XCTAssertTrue(try ProfileService.removeLocalWorkspace(
            profile: "gone", forgetTiming: { forgotten.append($0) }))
        XCTAssertTrue(try ProfileService.trashLocalWorkspace(
            profile: "trashed", trash: { try FileManager.default.removeItem(at: $0) },
            forgetTiming: { forgotten.append($0) }))
        XCTAssertEqual(forgotten, ["gone", "trashed"])
        XCTAssertFalse(try ProfileService.removeLocalWorkspace(
            profile: "gone", forgetTiming: { forgotten.append($0) }), "already gone")
        XCTAssertFalse(try ProfileService.trashLocalWorkspace(
            profile: "trashed", trash: { try FileManager.default.removeItem(at: $0) },
            forgetTiming: { forgotten.append($0) }), "already gone")
        XCTAssertEqual(
            forgotten, ["gone", "trashed", "gone", "trashed"],
            "a result left behind by an earlier removal goes too")
    }

    // MARK: - The real executor

    func testTheDefaultExecutorReturnsStderrAndTheExitCodeWhateverItIs() async throws {
        let stub = try makeScript("""
            echo '--> GET https://h.example/api/v4/computers-inventory' >&2
            echo '<-- HTTP/2.0 200 OK (5ms)' >&2
            echo '{"serialNumber":"stdout data never kept"}'
            exit 7
            """)
        let executor = DefaultCLIExecutor(bridge: CLIBridge(), _testExecutable: stub)
        let capture = try await executor.executeCapturingStderr(
            .timing(kind: "computers", profile: "lab", staleDays: 30), timeout: 20)
        XCTAssertEqual(capture.exitCode, 7)
        XCTAssertEqual(capture.stderr, [
            "--> GET https://h.example/api/v4/computers-inventory", "<-- HTTP/2.0 200 OK (5ms)",
        ])
        XCTAssertEqual(capture.droppedLines, 0)
    }

    func testTheDefaultExecutorKeepsWhatItReadWhenTheLimitStopsTheCommand() async throws {
        let stub = try makeScript("""
            echo '--> GET https://h.example/api/v4/computers-inventory' >&2
            exec /bin/sleep 30
            """)
        let executor = DefaultCLIExecutor(bridge: CLIBridge(), _testExecutable: stub)
        let capture = try await executor.executeCapturingStderr(
            .timing(kind: "computers", profile: "lab", staleDays: 30), timeout: 1)
        XCTAssertEqual(capture.exitCode, CLIBridge.exitCodeTimedOut)
        XCTAssertTrue(capture.stderr.contains("--> GET https://h.example/api/v4/computers-inventory"))
    }

    func testTheDefaultExecutorRefusesAKindItHasNoRowFor() async throws {
        let executor = DefaultCLIExecutor(bridge: CLIBridge(), _testExecutable: try makeScript("exit 0"))
        do {
            _ = try await executor.executeCapturingStderr(
                .timing(kind: ReportEngine.dashboardKind, profile: "lab", staleDays: 30), timeout: 5)
            XCTFail("no argv, no launch")
        } catch {
            XCTAssertEqual(error as? CLIExecutorError, .invalidProfile("lab"))
        }
    }

    // MARK: - Helpers

    private func makeScript(_ body: String) throws -> URL {
        let url = try timingTempFolder().appendingPathComponent("stub-timing-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func permissions(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? 0) & 0o777
    }
}

final class SourceTimingLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [SourceTimingService.Progress] = []
    var items: [SourceTimingService.Progress] { lock.withLock { recorded } }
    func add(_ item: SourceTimingService.Progress) { lock.withLock { recorded.append(item) } }
}
