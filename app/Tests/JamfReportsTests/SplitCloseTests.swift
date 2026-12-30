import Foundation
import XCTest
@testable import JamfReports

/// A split collect nothing will finish is told: a Run History line in each workspace with sources
/// left, and one partial card unless the schedule was switched off. Once per split, whatever goes
/// wrong with the save or the webhook.
final class SplitCloseTests: XCTestCase {
    private let profile = "alpha"
    private let other = "bravo"
    nonisolated(unsafe) private var root: URL!
    private var workspaces: URL { root.appendingPathComponent("Jamf-Reports", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("split-close-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        for name in [profile, other] {
            let workspace = workspaces.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(
                at: workspace, withIntermediateDirectories: true)
            try ("jamf_cli:\n  profile: \(name)\nnotify:\n  enabled: true\n  provider: teams\n"
                + "  url: \"\(WebhookCapture.webhookURL)\"\n").write(
                    to: workspace.appendingPathComponent("config.yaml"), atomically: true,
                    encoding: .utf8)
        }
        WebhookCapture.start()
    }

    override func tearDownWithError() throws {
        WebhookCapture.stop()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    /// December 2026: the 28th is a Monday.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(
            year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func schedule(
        _ cadence: String = "Mon 07:00", enabled: Bool = true, multi: Bool = false
    ) -> Schedule {
        Schedule(
            name: "nightly", profile: profile, schedule: cadence, cadence: "weekly",
            mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
            enabled: enabled,
            launchAgentLabel: "com.github.tonyyo11.jamf-reports-community.nightly.split-close",
            multiTarget: multi ? MultiTarget(scope: .all) : nil)
    }

    private func split(
        day: Int, profiles: [String] = [""], left: [String] = ["computers"], opened: Date? = nil
    ) -> SplitDay {
        let progress = SplitDay.ProfileProgress(
            planned: ["overview", "computers"], left: left, lastFinished: date(day, 7, 30))
        return SplitDay(
            day: Calendar.current.startOfDay(for: date(day, 7)),
            profiles: Dictionary(uniqueKeysWithValues: profiles.map { ($0, progress) }),
            failed: false, opened: opened)
    }

    /// A state in which the schedule's run of `day` succeeded and left `split` behind.
    private func state(_ schedule: Schedule, day: Int, split: SplitDay) -> TickState {
        let label = schedule.launchAgentLabel!
        var state = TickState()
        state.lastStarted[label] = date(day, 7)
        state.lastSucceeded[label] = date(day, 7, 1)
        state.splitDay[label] = split
        return state
    }

    private var cards: [String] {
        WebhookCapture.posted.filter { $0.contains("Sources not collected") }
    }

    private func history(_ name: String? = nil) throws -> Int {
        let logs = try WorkspacePaths.runHistoryDir(for: name ?? profile)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: logs, includingPropertiesForKeys: nil)) ?? []
        return files.reduce(0) { total, file in
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            return total + text.components(separatedBy: "sources not collected: ").count - 1
        }
    }

    private func label(_ schedule: Schedule) -> String { schedule.launchAgentLabel ?? "" }

    func testAnUnfinishedSplitPastItsDayIsToldOnceAndCleared() async throws {
        let run = schedule()
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 28)))

        let runs = await sim.run(wakes: [date(29, 9), date(29, 9, 5)])

        XCTAssertEqual(runs, [])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
        XCTAssertNil(sim.state.splitDay[label(run)])
    }

    func testAFireThatReplacesASplitTellsItFirst() async throws {
        let run = schedule("Daily 07:00")
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 29)))

        let runs = await sim.run(wakes: [date(29, 7, 5)])

        XCTAssertEqual(runs.map(\.reason), [.fire])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// Matrix row 7: asleep from a 23:55 run to 09:00 with its split open.
    func testAMorningCatchUpOverASplitTellsItFirst() async throws {
        let run = schedule("Daily 23:55")
        var before = state(run, day: 28, split: split(day: 28))
        let started = date(28, 23, 55)
        before.lastStarted[label(run)] = started
        before.lastSucceeded[label(run)] = started
        before.lastTick = started
        let sim = TickSimulation(schedule: run, state: before)

        let runs = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// A fire on day 28 that left a split, then a part of it at `then` on day 29.
    private func partPastMidnight(_ run: Schedule, fired: Date, then: Date) -> TickState {
        var state = TickState()
        let name = label(run)
        state.noteStarted(name, at: fired, reason: .fire, paid: fired)
        state.noteStarted(name, at: then, reason: .continuation, paid: nil)
        state.lastSucceeded[name] = then
        state.lastTick = then
        return state
    }

    /// Matrix row 33: the part past midnight finished day 28's work, so day 29 still owes its run.
    /// The morning catch-up makes it and pays that evening.
    func testAPartPastMidnightStillLeavesTheMorningCatchUp() async throws {
        let run = schedule("Daily 18:00")
        let before = partPastMidnight(run, fired: date(28, 18), then: date(29, 0))
        let sim = TickSimulation(schedule: run, state: before)

        let runs = await sim.run(wakes: [date(29, 8), date(29, 18, 5), date(30, 18, 5)])

        XCTAssertEqual(runs.map(\.reason), [.catchUp, .fire])
        XCTAssertEqual(runs.map(\.at), [date(29, 8), date(30, 18, 5)])
    }

    /// Matrix row 25: Continue now on an open split after midnight pays no day either.
    func testAContinueNowPastMidnightStillLeavesTheMorningCatchUp() async throws {
        let run = schedule("Daily 18:00")
        var before = TickState()
        before.noteStarted(label(run), at: date(28, 18), reason: .fire, paid: date(28, 18))
        before.lastSucceeded[label(run)] = date(28, 18, 1)
        before.splitDay[label(run)] = split(day: 28, opened: date(28, 18))
        before.lastTick = date(28, 23, 55)
        let sim = TickSimulation(schedule: run, state: before)
        sim.runNow = [date(29, 0, 2)]

        let runs = await sim.run(wakes: [date(29, 0, 2), date(29, 8)])

        XCTAssertEqual(runs.map(\.reason), [.continuation, .catchUp])
    }

    /// Matrix row 7 again, with a part run after midnight before the sleep.
    func testAMorningCatchUpOverASplitContinuedPastMidnightTellsItFirst() async throws {
        let run = schedule("Daily 23:55")
        var before = partPastMidnight(run, fired: date(28, 23, 55), then: date(29, 0, 5))
        before.splitDay[label(run)] = split(day: 28, opened: date(28, 23, 55))
        let sim = TickSimulation(schedule: run, state: before)

        let runs = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// Matrix row 35: asleep 23:50 to 00:10 with a young split. The catch-up replaces it, told once.
    func testAShortSleepOverMidnightTellsTheSplitOnce() async throws {
        let run = schedule("Daily 23:00")
        var before = state(run, day: 28, split: split(day: 28, opened: date(28, 23)))
        before.lastStarted[label(run)] = date(28, 23)
        before.lastSucceeded[label(run)] = date(28, 23)
        before.lastTick = date(28, 23, 50)
        let sim = TickSimulation(schedule: run, state: before)

        let runs = await sim.run(wakes: [date(29, 0, 10), date(29, 0, 15)])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    func testASwitchedOffScheduleGetsALineAndNoCard() async throws {
        let run = schedule(enabled: false)
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 29)))

        _ = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(cards, [])
        XCTAssertEqual(try history(), 1)
        XCTAssertNil(sim.state.splitDay[label(run)])
    }

    func testAContinuationThatStandsDownIsTold() async throws {
        let run = schedule()
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 29, split: split(day: 29)))
        sim.outcome = { _ in
            ScheduleRunOutcome(exitCode: 0, incomplete: false, outcome: .skipped)
        }

        let runs = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(runs.map(\.reason), [.continuation])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// A value the full decode rejects must not cost the card: the notify block is read alone.
    func testAConfigThatDoesNotDecodeStillSendsTheCard() async throws {
        let url = workspaces.appendingPathComponent(profile).appendingPathComponent("config.yaml")
        try (String(contentsOf: url, encoding: .utf8)
            + "output: \"not a mapping\"\n")
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(ConfigLoader.loadBestEffort(from: url, defaultsEffect: "test"))
        let run = schedule()
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 28)))

        _ = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertNil(sim.state.splitDay[label(run)])
    }

    func testEachWorkspaceOfASplitGetsItsOwnCard() async throws {
        let run = schedule(multi: true)
        let sim = TickSimulation(
            schedule: run, state: state(
                run, day: 28, split: split(day: 28, profiles: [profile, other])))

        _ = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(cards.count, 2, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(profile), 1)
        XCTAssertEqual(try history(other), 1)
    }

    func testAWebhookThatRefusesTheCardIsTriedAgainAndTheLineSaidOnce() async throws {
        let run = schedule()
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 28)))
        WebhookCapture.respond(with: 500)

        _ = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(try history(), 1)
        XCTAssertNotNil(sim.state.splitDay[label(run)], "kept until the card goes")

        WebhookCapture.start()
        _ = await sim.run(wakes: [date(29, 9, 5)])

        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
        XCTAssertNil(sim.state.splitDay[label(run)])
    }

    /// The start save fails every wake: the split stays stored, told once.
    func testASaveThatKeepsFailingDoesNotRepeatTheTelling() async throws {
        let run = schedule()
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 28)))
        let stateURL = sim.stateURL
        _ = await sim.run(wakes: [])
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stateURL.path)
        defer {
            try? FileManager.default.setAttributes(
                [.immutable: false], ofItemAtPath: stateURL.path)
        }

        _ = await sim.run(wakes: [date(29, 9), date(29, 9, 5), date(29, 9, 10)])

        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// No stamp can be written: nothing is said, so nothing can repeat, until it can.
    func testNothingIsSaidWhileNoStampCanBeWrittenAndOnceAfter() async throws {
        let run = schedule()
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 28)))
        let blocker = sim.directory.appendingPathComponent("split-cards")
        try Data().write(to: blocker)

        _ = await sim.run(wakes: [date(29, 9), date(29, 9, 5)])

        XCTAssertEqual(cards, [])
        XCTAssertEqual(try history(), 0)
        XCTAssertNotNil(sim.state.splitDay[label(run)])

        try FileManager.default.removeItem(at: blocker)
        _ = await sim.run(wakes: [date(29, 9, 10), date(29, 9, 15)])

        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
        XCTAssertNil(sim.state.splitDay[label(run)])
    }

    /// A daily fire replaces the split while the start save fails at every wake.
    func testAFireOverASplitWhoseStartSaveFailsIsToldOnce() async throws {
        let run = schedule("Daily 07:00")
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 29)))
        let stateURL = sim.stateURL
        _ = await sim.run(wakes: [])
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: stateURL.path)
        defer {
            try? FileManager.default.setAttributes(
                [.immutable: false], ofItemAtPath: stateURL.path)
        }

        let runs = await sim.run(wakes: [date(29, 7, 5), date(29, 7, 10), date(29, 7, 15)])

        XCTAssertEqual(runs, [], "a start that cannot be saved does not run")
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// With no stamp to write, the fire that would replace the split waits, and tells once after.
    func testAFireWaitsForTheStampAndThenTellsOnce() async throws {
        let run = schedule("Daily 07:00")
        let sim = TickSimulation(
            schedule: run, state: state(run, day: 28, split: split(day: 29)))
        let blocker = sim.directory.appendingPathComponent("split-cards")
        try Data().write(to: blocker)

        let waited = await sim.run(wakes: [date(29, 7, 5)])

        XCTAssertEqual(waited, [])
        XCTAssertEqual(cards, [])
        XCTAssertNotNil(sim.state.splitDay[label(run)])

        try FileManager.default.removeItem(at: blocker)
        let ran = await sim.run(wakes: [date(29, 7, 10)])

        XCTAssertEqual(ran.map(\.reason), [.fire])
        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// Continued for a day's length from its first part, then told.
    func testASplitIsContinuedForADayFromItsFirstPartAndThenTold() async throws {
        let run = schedule()
        var kept = split(day: 28)
        kept.opened = date(28, 23)
        let sim = TickSimulation(schedule: run, state: state(run, day: 28, split: kept))
        sim.outcome = { _ in
            ScheduleRunOutcome(
                exitCode: 0, incomplete: false, stop: .budget,
                planned: ["overview", "computers"], left: ["computers"])
        }

        let runs = await sim.run(wakes: [date(29, 9)])

        XCTAssertEqual(runs.map(\.reason), [.continuation])
        XCTAssertEqual(cards, [])

        _ = await sim.run(wakes: [date(29, 23, 5)])

        XCTAssertEqual(cards.count, 1, "\(WebhookCapture.posted)")
        XCTAssertEqual(try history(), 1)
    }

    /// The collect that stopped late is picked up after midnight, not dropped with the day.
    func testASplitStoppedLateIsContinuedAfterMidnight() async throws {
        let run = schedule("Mon 23:00")
        var state = TickState()
        state.lastStarted[label(run)] = date(21, 23)
        state.lastSucceeded[label(run)] = date(21, 23, 1)
        let sim = TickSimulation(schedule: run, state: state)
        let midnight = date(29, 0)
        sim.outcome = { now in
            guard now < midnight else {
                return ScheduleRunOutcome(exitCode: 0, incomplete: false)
            }
            return ScheduleRunOutcome(
                exitCode: 0, incomplete: false, stop: .budget,
                planned: ["overview", "computers"], left: ["computers"])
        }

        let runs = await sim.run(wakes: [date(28, 23, 5), date(29, 0, 30)])

        XCTAssertEqual(runs.map(\.reason), [.fire, .continuation])
        XCTAssertEqual(cards, [], "the continuation finished it")
    }

    /// A failed source on a late run: the daily retries end at midnight, the split does not.
    func testASplitWithAFailedSourceContinuesOnceItsDayOfRetriesIsOver() async throws {
        let run = schedule("Daily 23:00")
        var state = TickState()
        state.lastStarted[label(run)] = date(27, 23)
        state.lastSucceeded[label(run)] = date(27, 23, 1)
        let sim = TickSimulation(schedule: run, state: state)
        let midnight = date(29, 0)
        sim.outcome = { now in
            guard now < midnight else {
                return ScheduleRunOutcome(exitCode: 0, incomplete: false)
            }
            return ScheduleRunOutcome(
                exitCode: 0, incomplete: true, retryCouldHelp: true, stop: .budget,
                planned: ["overview", "computers"], left: ["computers"],
                failureRetryCouldHelp: true)
        }

        // Every wake, so no gap reads as the Mac having been off.
        let runs = await sim.run(
            wakes: TickSimulation.wakes(from: date(28, 23, 5), to: date(29, 0, 35)))

        XCTAssertEqual(runs.map(\.reason), [.fire, .continuation])
    }
}
