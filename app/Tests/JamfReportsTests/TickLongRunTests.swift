import XCTest
@testable import JamfReports

/// The background item's own long run, and a daily time near midnight, driven through `runTick`
/// with a controlled clock. 2026-09-07 is a Monday.
final class TickLongRunTests: XCTestCase {

    private let prefix = "com.github.tonyyo11.jamf-reports-community.alpha"

    private func date(_ d: Int, _ h: Int, _ mi: Int) -> Date {
        var c = DateComponents()
        c.year = 2026; c.month = 9; c.day = d; c.hour = h; c.minute = mi
        return Calendar.current.date(from: c)!
    }

    private func schedule(
        _ name: String, _ cadence: String, mode: Schedule.RunMode = .snapshotOnly
    ) -> Schedule {
        Schedule(
            name: name, profile: "alpha", schedule: cadence, cadence: "custom", mode: mode,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: "\(prefix).\(name)")
    }

    /// A collect that ran at `lastStarted`, on a Mac awake since `lastTick`.
    private func sim(
        _ schedule: Schedule, lastStarted: Date, lastTick: Date
    ) -> TickSimulation {
        var state = TickState()
        let label = schedule.launchAgentLabel ?? ""
        state.lastStarted[label] = lastStarted
        state.lastSucceeded[label] = lastStarted
        state.lastTick = lastTick
        return TickSimulation(schedule: schedule, state: state)
    }

    /// The simulation's awake clock at `time` when no run has slept.
    private func awake(at time: Date) -> TimeInterval { time.timeIntervalSinceReferenceDate }

    private func wakes(_ start: Date, _ end: Date) -> [Date] {
        TickSimulation.wakes(from: start, to: end)
    }

    /// A 40 minute collect at 07:00 and a report due at 07:15, while the collect holds the item.
    private func busySim(reportAt: String) -> TickSimulation {
        let sim = sim(
            schedule("collect", "Daily 07:00"), lastStarted: date(6, 7, 0),
            lastTick: date(7, 6, 50))
        sim.others = [schedule("report", "Daily \(reportAt)", mode: .jamfCLIOnly)]
        sim.duration = { $0.name == "collect" ? 40 * 60 : 0 }
        return sim
    }

    func testAReportDueDuringALongRunRunsOnTheNextWake() async {
        let sim = busySim(reportAt: "07:15")

        let runs = await sim.run(wakes: wakes(date(7, 6, 55), date(7, 9, 0)))

        XCTAssertEqual(sim.names, ["collect", "report"])
        XCTAssertEqual(runs.last?.at, date(7, 7, 40))
    }

    /// The same, with an app collect holding the lock for 20 minutes after the run.
    func testAReportDueDuringALongRunSurvivesAHeldLockAfterIt() async {
        let sim = busySim(reportAt: "07:10")
        sim.blocked = [date(7, 7, 40)..<date(7, 8, 0)]

        _ = await sim.run(wakes: wakes(date(7, 6, 55), date(7, 9, 0)))

        XCTAssertEqual(sim.names, ["collect", "report"])
    }

    /// A 25 minute report at 06:00 must not make an 18:00 collect catch up at 06:25.
    func testALongRunDoesNotReadAsTheMacBeingOff() async {
        let sim = sim(
            schedule("collect", "Daily 18:00"), lastStarted: date(6, 18, 0),
            lastTick: date(7, 5, 50))
        sim.others = [schedule("report", "Daily 06:00", mode: .jamfCLIOnly)]
        sim.duration = { $0.name == "report" ? 25 * 60 : 0 }

        let runs = await sim.run(wakes: wakes(date(7, 5, 55), date(7, 19, 0)))

        XCTAssertEqual(runs, [
            TickSimRun(at: date(7, 6, 0), reason: .fire),
            TickSimRun(at: date(7, 18, 0), reason: .fire),
        ])
    }

    /// A Mac that slept through most of the run's time was off, so the catch-up stays.
    func testARunTheMacSleptThroughStillReadsAsOff() async {
        let sim = sim(
            schedule("collect", "Daily 18:00"), lastStarted: date(6, 18, 0),
            lastTick: date(7, 5, 50))
        sim.others = [schedule("report", "Daily 06:00", mode: .jamfCLIOnly)]
        sim.duration = { $0.name == "report" ? 25 * 60 : 0 }
        sim.slept = { $0.name == "report" ? 20 * 60 : 0 }

        let runs = await sim.run(wakes: wakes(date(7, 5, 55), date(7, 7, 0)))

        XCTAssertEqual(runs.map(\.reason), [.fire, .catchUp])
    }

    /// A wake that was killed left `busy` and its pid in the lock file, last touched at 07:40.
    func testAReportDueDuringAKilledRunRunsOnTheNextWake() async throws {
        let sim = busySim(reportAt: "07:10")
        sim.state.busy = BusyWake(
            since: date(7, 7, 0), pid: 4242, awake: awake(at: date(7, 7, 0)))
        sim.state.lastStarted["\(prefix).collect"] = date(7, 7, 0)
        sim.state.lastTick = date(7, 7, 0)
        sim.holder = (4242, date(7, 7, 40))

        _ = await sim.run(wakes: [date(7, 7, 45)])

        XCTAssertEqual(sim.names, ["report"])
        XCTAssertNil(sim.state.busy)
    }

    /// Another process's name in the lock file says nothing about the run that was marked.
    func testABusyWakeAnotherProcessSupersededIsNotRecovered() async {
        let sim = busySim(reportAt: "07:10")
        sim.state.busy = BusyWake(
            since: date(7, 7, 0), pid: 4242, awake: awake(at: date(7, 7, 0)))
        sim.state.lastStarted["\(prefix).collect"] = date(7, 7, 0)
        sim.state.lastTick = date(7, 7, 0)
        sim.holder = (4343, date(7, 7, 40))

        _ = await sim.run(wakes: [date(7, 7, 45)])

        XCTAssertEqual(sim.names, [])
    }

    /// The give-up, a clean hold by the app after a kill, and a missing file all leave a lock
    /// file that names nobody: no span.
    func testALockFileThatNamesNoHolderGivesNoSpan() async {
        let sim = busySim(reportAt: "07:10")
        sim.state.busy = BusyWake(
            since: date(7, 7, 0), pid: 4242, awake: awake(at: date(7, 7, 0)))
        sim.state.lastStarted["\(prefix).collect"] = date(7, 7, 0)
        sim.state.lastTick = date(7, 7, 0)

        _ = await sim.run(wakes: [date(7, 7, 45)])

        XCTAssertEqual(sim.names, [])
        XCTAssertNil(sim.state.busy)
    }

    /// A wake that began at `since` and was killed with its last heartbeat at `beat`. `awake` is
    /// the mark's awake reading; a daily collect last ran the evening of the 6th.
    private func killed(since: Date, beat: Date, awake: TimeInterval?) -> TickSimulation {
        let sim = sim(
            schedule("collect", "Daily 18:00"), lastStarted: date(6, 18, 0), lastTick: since)
        sim.state.busy = BusyWake(since: since, pid: 4242, awake: awake)
        sim.holder = (4242, beat)
        return sim
    }

    /// Asleep from 23:10 to 07:00 with a run going, then killed: the night is not the run's.
    func testAKilledRunTheMacSleptThroughStillReadsAsOff() async {
        let wake = date(7, 7, 5)
        let sim = killed(
            since: date(6, 23, 0), beat: date(7, 7, 2), awake: awake(at: wake) - 20 * 60)

        let runs = await sim.run(wakes: [wake])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
    }

    /// An awake clock lower than the mark's was started again since.
    func testAKilledRunAfterARestartReadsAsOff() async {
        let wake = date(7, 6, 44)
        let sim = killed(
            since: date(7, 6, 0), beat: date(7, 6, 40), awake: awake(at: wake) + 3600)

        let runs = await sim.run(wakes: [wake])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
    }

    /// The same, soon after the mark: the report that had not started is not carried over.
    func testAMarkFromBeforeARestartIsNotUsedByAWakeSoonAfterIt() async {
        let wake = date(7, 7, 10)
        let sim = busySim(reportAt: "06:52")
        sim.state.busy = BusyWake(
            since: date(7, 7, 0), pid: 4242, awake: awake(at: wake) + 60)
        sim.state.lastStarted["\(prefix).collect"] = date(7, 7, 0)
        sim.state.lastTick = date(7, 7, 0)
        sim.holder = (4242, date(7, 7, 6))

        _ = await sim.run(wakes: [wake])

        XCTAssertEqual(sim.names, [])
    }

    /// A mark an earlier build left says nothing about sleep, so it is not used.
    func testABusyMarkWithoutAnAwakeReadingIsNotRecovered() async {
        let sim = killed(since: date(7, 6, 0), beat: date(7, 6, 40), awake: nil)

        let runs = await sim.run(wakes: [date(7, 6, 45)])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
    }

    /// An hour the clock gained during the run reads as sleep, as at a run's own end.
    func testAClockSetAheadDuringAKilledRunReadsAsOff() async {
        let wake = date(7, 7, 45)
        let sim = killed(
            since: date(7, 6, 0), beat: date(7, 7, 40), awake: awake(at: wake) - 45 * 60)

        let runs = await sim.run(wakes: [wake])

        XCTAssertEqual(runs.map(\.reason), [.catchUp])
    }

    /// A state file from an earlier build has a mark with no awake reading.
    func testABusyMarkReadsBackWithAndWithoutItsAwakeReading() throws {
        for awake in [nil, 12_345.5] as [TimeInterval?] {
            var state = TickState()
            state.busy = BusyWake(since: date(7, 7, 0), pid: 4242, awake: awake)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("busy-mark-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }

            try state.save(url: url)

            XCTAssertEqual(TickState.load(url: url).busy, state.busy)
        }
    }

    /// 14 minutes late still pays the fire's day; 16 minutes late pays the start's.
    func testALateStartPaysTheFiresDayOnlyWithinTheWindow() async {
        for (firstWake, nextNight) in [(date(8, 0, 12), true), (date(8, 0, 14), false)] {
            let sim = sim(
                schedule("late", "Daily 23:58"), lastStarted: date(6, 23, 58),
                lastTick: firstWake.addingTimeInterval(-300))

            let runs = await sim.run(wakes: [firstWake] + wakes(date(8, 23, 50), date(9, 0, 10)))

            XCTAssertEqual(runs.first?.at, firstWake)
            XCTAssertEqual(runs.count, nextNight ? 2 : 1, "first wake \(firstWake): \(runs)")
        }
    }

    /// A catch-up just after midnight pays the day it runs on, so that night's fire is covered.
    func testACatchUpPaysTheDayItRunsOn() async {
        let sim = sim(
            schedule("late", "Daily 23:58"), lastStarted: date(7, 23, 59),
            lastTick: date(7, 23, 30))

        let runs = await sim.run(wakes: wakes(date(8, 0, 5), date(10, 0, 10)))

        XCTAssertEqual(runs.map(\.reason), [.catchUp, .fire])
        XCTAssertEqual(runs.map(\.at), [date(8, 0, 5), date(10, 0, 0)])
    }

    /// A paid day stamped days ahead reads as none, so the next fire still runs.
    func testAPaidDayFromAClockSetAheadCoversNothing() async {
        let sim = sim(
            schedule("late", "Daily 23:58"), lastStarted: date(6, 23, 58),
            lastTick: date(7, 23, 45))
        sim.state.paidDay["\(prefix).late"] = date(10, 23, 58)

        let runs = await sim.run(wakes: wakes(date(7, 23, 50), date(8, 0, 10)))

        XCTAssertEqual(runs.map(\.at), [date(8, 0, 0)])
    }

    func testTheEndOfWakeDigestLeavesOutWhatCameDueDuringTheRuns() {
        func input(_ label: String, fire: Date?, profile: String = "alpha")
            -> LaunchAgentService.ScheduleHealthInput {
            LaunchAgentService.ScheduleHealthInput(
                label: label, displayName: label, enabled: true, profile: profile,
                isMulti: false, expectedFire: fire, lastRunFinishedAt: nil, lastRunSuccess: nil)
        }
        let inputs = [
            input("before", fire: date(7, 6, 0)), input("during", fire: date(7, 7, 10)),
            input("never", fire: nil), input("excluded", fire: date(7, 6, 0), profile: "beta"),
        ]

        let judged = overdueDigestInputs(
            inputs, excluding: ["beta"], runsNextWakeFrom: date(7, 7, 0))

        XCTAssertEqual(judged.map(\.label), ["before", "never"])
        XCTAssertEqual(
            overdueDigestInputs(inputs, excluding: ["beta"], runsNextWakeFrom: nil).map(\.label),
            ["before", "during", "never"])
    }

    /// The wakes are five minutes apart, so a 23:58 run starts after midnight.
    func testADailyCollectAt2358RunsEveryNight() async {
        let sim = sim(
            schedule("late", "Daily 23:58"), lastStarted: date(6, 23, 58),
            lastTick: date(7, 23, 45))

        let runs = await sim.run(wakes: wakes(date(7, 23, 50), date(10, 0, 30)))

        XCTAssertEqual(runs.map(\.at), [date(8, 0, 0), date(9, 0, 0), date(10, 0, 0)])
        // Read back from the state file: the last run paid the day of its fire, not its start.
        XCTAssertEqual(sim.state.paidDay["\(prefix).late"], date(9, 23, 58))
    }
}
