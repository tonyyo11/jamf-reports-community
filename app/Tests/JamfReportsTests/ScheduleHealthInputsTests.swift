import XCTest
@testable import JamfReports

final class ScheduleHealthInputsTests: XCTestCase {

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = 0
        return Calendar.current.date(from: c)!
    }

    private func schedule(
        _ label: String, profile: String, multi: Bool, cadence: String
    ) -> Schedule {
        Schedule(
            name: "n", profile: profile, schedule: cadence, cadence: "custom", mode: .snapshotOnly,
            next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: true,
            launchAgentLabel: label, multiTarget: multi ? MultiTarget(scope: .all) : nil)
    }

    func testInputsCarryExpectedFireProfileAndMultiFlag() {
        let now = date(2026, 9, 7, 14, 30)
        let single = schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                              profile: "alpha", multi: false, cadence: "Daily 06:20")
        let multi = schedule("com.github.tonyyo11.jamf-reports-community.multi.y",
                             profile: "", multi: true, cadence: "Mon 07:00")
        let inputs = LaunchAgentService.healthInputs(
            schedules: [single, multi], statusProfile: nil, now: now)
        XCTAssertEqual(inputs.count, 2)
        XCTAssertEqual(inputs[0].expectedFire, date(2026, 9, 7, 6, 20))
        XCTAssertEqual(inputs[0].profile, "alpha")
        XCTAssertFalse(inputs[0].isMulti)
        XCTAssertEqual(inputs[1].expectedFire, date(2026, 9, 7, 7, 0))  // Monday
        XCTAssertTrue(inputs[1].isMulti)
    }

    /// "Next due" on the Overview's collecting line: the next date from the entries the
    /// expected fire uses, for a stored and a managed schedule; none without entries.
    func testInputsCarryNextFire() {
        let now = date(2026, 9, 7, 14, 30)  // a Monday
        let single = schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                              profile: "alpha", multi: false, cadence: "Daily 06:20")
        let multi = schedule("com.github.tonyyo11.jamf-reports-community.multi.y",
                             profile: "", multi: true, cadence: "Mon 07:00")
        let none = schedule("com.github.tonyyo11.jamf-reports-community.alpha.z",
                            profile: "alpha", multi: false, cadence: "whenever")
        let inputs = LaunchAgentService.healthInputs(
            schedules: [single, multi, none], statusProfile: nil, now: now)
        XCTAssertEqual(inputs[0].nextFire, date(2026, 9, 8, 6, 20))
        XCTAssertEqual(inputs[1].nextFire, date(2026, 9, 14, 7, 0))
        XCTAssertNil(inputs[2].nextFire)
        XCTAssertEqual(WorkspaceStore.nextScheduledRun(inputs), date(2026, 9, 8, 6, 20))
    }

    /// A disabled schedule and one the product guard refuses are due at no time.
    func testNextScheduledRunSkipsSchedulesThatWillNotRun() {
        let next = date(2026, 9, 8, 6, 20)
        func input(enabled: Bool = true, refusal: String? = nil, next: Date?) -> LaunchAgentService.ScheduleHealthInput {
            LaunchAgentService.ScheduleHealthInput(
                label: "l", displayName: "n", enabled: enabled, expectedFire: nil,
                lastRunFinishedAt: nil, lastRunSuccess: nil, refusal: refusal, nextFire: next)
        }
        XCTAssertNil(WorkspaceStore.nextScheduledRun([
            input(enabled: false, next: next), input(refusal: "no login", next: next), input(next: nil),
        ]))
        XCTAssertEqual(
            WorkspaceStore.nextScheduledRun([input(next: next.addingTimeInterval(60)), input(next: next)]),
            next)
    }

    /// The per-row dates and the Overview's one date read the same `runs` rule, so a row that
    /// stops qualifying loses its date where the Overview stops counting it.
    func testTheRowDatesAndTheNextRunAgreeOnWhichSchedulesRun() {
        let next = date(2026, 9, 8, 6, 20)
        func input(
            _ label: String, enabled: Bool = true, refusal: String? = nil
        ) -> LaunchAgentService.ScheduleHealthInput {
            LaunchAgentService.ScheduleHealthInput(
                label: label, displayName: label, enabled: enabled, expectedFire: nil,
                lastRunFinishedAt: nil, lastRunSuccess: nil, refusal: refusal, nextFire: next)
        }
        let inputs = [input("on"), input("off", enabled: false), input("refused", refusal: "no")]
        XCTAssertEqual(inputs.map(\.runs), [true, false, false])
        let fires = WorkspaceStore.nextFires(inputs)
        XCTAssertEqual(fires["on"], .some(next))
        XCTAssertEqual(fires["off"], .some(nil), "a disabled row loses its date")
        XCTAssertEqual(fires["refused"], .some(nil), "a refused row loses its date")
        XCTAssertEqual(WorkspaceStore.nextScheduledRun(inputs), next)
        XCTAssertNil(WorkspaceStore.nextScheduledRun(inputs.filter { !$0.runs }))
    }

    func testUnreadableCadenceYieldsNoExpectedFire() {
        let s = schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                         profile: "alpha", multi: false, cadence: "whenever")
        let inputs = LaunchAgentService.healthInputs(
            schedules: [s], statusProfile: nil, now: Date())
        XCTAssertNil(inputs.first?.expectedFire)
    }

    /// A stored time the app cannot parse (an imported "3× weekly · Mon 08:00") never comes due,
    /// so it reads as failing with its reason instead of raising nothing.
    func testAnUnreadableCadenceIsAFaultThatQuotesItSafely() {
        let now = date(2026, 9, 7, 14, 30)
        let stored = "3× weekly · Mon 08:00\u{1B}[31m" + String(repeating: "x", count: 100)
        let inputs = LaunchAgentService.healthInputs(
            schedules: [
                schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                         profile: "alpha", multi: false, cadence: stored),
                schedule("com.github.tonyyo11.jamf-reports-community.alpha.y",
                         profile: "alpha", multi: false, cadence: "Daily 06:20"),
            ],
            statusProfile: nil, now: now, refusal: { _ in nil }, warning: { _ in nil })

        XCTAssertEqual(inputs.map(\.runs), [false, true])
        let issues = AutomationHealth.evaluate(inputs: Array(inputs.prefix(1)), now: now)
        XCTAssertEqual(issues.map(\.kind), [.failing])
        let reason = issues.first?.reason ?? ""
        XCTAssertTrue(reason.contains("3× weekly · Mon 08:00"), reason)
        XCTAssertTrue(reason.contains(ConfigSchema.displayText(stored)), reason)
        XCTAssertFalse(reason.contains("\u{1B}"), reason)
        // A schedule the product guard refuses says that instead: it is the thing to fix first.
        let refused = LaunchAgentService.healthInputs(
            schedules: [schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                                 profile: "alpha", multi: false, cadence: stored)],
            statusProfile: nil, now: now, refusal: { _ in "no login" }, warning: { _ in nil })
        XCTAssertEqual(refused.first?.refusal, "no login")
    }

    /// A managed (multi) schedule records its status once per profile under one
    /// label. `statusProfile` must read THAT profile's own record: a fleet-wide
    /// caller takes the newest finish, but a per-profile screen must keep
    /// showing this profile's failure even when a sibling profile succeeded
    /// later. Coverage restored after the writer-path test that used to pin the
    /// status-file naming was deleted with its dead symbols.
    func testMultiStatusIsReadPerProfileNotNewestWins() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("jrc-health-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let label = "com.github.tonyyo11.jamf-reports-community.multi.managed-freshness"
        // Newer SUCCESS on one profile, older FAILURE on the other.
        try writeStatus(root: root, profile: "winner", label: label,
                        finished: date(2026, 9, 7, 8, 0), success: true)
        try writeStatus(root: root, profile: "loser", label: label,
                        finished: date(2026, 9, 7, 6, 30), success: false)

        let multi = schedule(label, profile: "", multi: true, cadence: "Daily 06:20")
        let scoped = LaunchAgentService.healthInputs(
            schedules: [multi], statusProfile: "loser", now: date(2026, 9, 7, 9, 0))
        XCTAssertEqual(scoped.first?.lastRunSuccess, false,
                       "a sibling profile's later success must not clear this one's failure")

        let fleetWide = LaunchAgentService.healthInputs(
            schedules: [multi], statusProfile: nil, now: date(2026, 9, 7, 9, 0))
        XCTAssertEqual(fleetWide.first?.lastRunSuccess, true,
                       "the profile-less caller takes the newest finish across profiles")
    }

    /// An all-profiles run records a refused (org-level) profile too; its newer file must not
    /// hide the profile that did run, or the whole schedule reads overdue.
    func testANewerRefusedRecordDoesNotHideTheProfileThatRan() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("jrc-health-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let label = "com.github.tonyyo11.jamf-reports-community.multi.managed-freshness"
        try writeStatus(root: root, profile: "ran", label: label,
                        finished: date(2026, 9, 7, 6, 30), success: true)
        try writeStatus(root: root, profile: "org-level", label: label,
                        finished: date(2026, 9, 7, 8, 0), success: true, refused: true)

        let multi = schedule(label, profile: "", multi: true, cadence: "Daily 06:20")
        let input = try XCTUnwrap(LaunchAgentService.healthInputs(
            schedules: [multi], statusProfile: nil, now: date(2026, 9, 7, 9, 0)).first)
        XCTAssertEqual(input.lastRunFinishedAt, date(2026, 9, 7, 6, 30))
        XCTAssertEqual(input.lastRunSuccess, true)
    }

    private func writeStatus(
        root: URL, profile: String, label: String, finished: Date, success: Bool,
        refused: Bool = false
    ) throws {
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        let automation = workspace.appendingPathComponent("automation", isDirectory: true)
        try FileManager.default.createDirectory(at: automation, withIntermediateDirectories: true)
        // `ProfileService.discoverLocal` (which the profile-less branch scans)
        // only counts a directory as a profile when it holds a config.yaml.
        try "".write(to: workspace.appendingPathComponent("config.yaml"),
                     atomically: true, encoding: .utf8)
        var payload: [String: Any] = [
            "finished_at": ISO8601DateFormatter().string(from: finished),
            "success": success,
            "exit_code": success ? 0 : 1,
        ]
        if refused { payload["refused"] = true }
        try JSONSerialization.data(withJSONObject: payload)
            .write(to: automation.appendingPathComponent("\(label)_status.json"))
    }

    func testTickerDisabledCollapsesEverythingIntoOneIssue() {
        let now = date(2026, 9, 7, 14, 30)
        let overdue = LaunchAgentService.ScheduleHealthInput(
            label: "com.github.tonyyo11.jamf-reports-community.alpha.x", displayName: "x",
            enabled: true, profile: "alpha", isMulti: false,
            expectedFire: date(2026, 9, 7, 6, 20), lastRunFinishedAt: nil,
            lastRunSuccess: nil, lastRunExitCode: nil)
        for status in [TickerStatus.requiresApproval, .notRegistered] {
            let issues = AutomationHealth.evaluate(
                inputs: [overdue], tickerStatus: status, now: now)
            XCTAssertEqual(issues.map(\.kind), [.tickerDisabled], "\(status)")
            XCTAssertEqual(issues.first?.label, AutomationHealth.tickerLabel)
            XCTAssertTrue(issues.first?.isMulti == true)
        }
        XCTAssertEqual(AutomationHealth.evaluate(
            inputs: [overdue], tickerStatus: .enabled, now: now).map(\.kind), [.overdue])
        // A dev build (unavailable) is not a disabled ticker.
        XCTAssertEqual(AutomationHealth.evaluate(
            inputs: [overdue], tickerStatus: .unavailable, now: now).map(\.kind), [.overdue])
    }

    /// The dead-man switch needs to know when a workspace came to exist: a
    /// per-profile schedule takes its own workspace, a multi schedule the
    /// `statusProfile` workspace (the one whose status it read), and a missing
    /// workspace or a profile-less caller yields nil.
    func testInputsCarryTheWorkspaceCreationDate() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("jrc-active-\(UUID().uuidString)", isDirectory: true)
        let alpha = root.appendingPathComponent("alpha", isDirectory: true)
        try fm.createDirectory(at: alpha, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let created = try XCTUnwrap(
            alpha.resourceValues(forKeys: [.creationDateKey]).creationDate)

        let perProfile = schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                                  profile: "alpha", multi: false, cadence: "Daily 06:20")
        let ghost = schedule("com.github.tonyyo11.jamf-reports-community.ghost.x",
                             profile: "ghost", multi: false, cadence: "Daily 06:20")
        let multi = schedule("com.github.tonyyo11.jamf-reports-community.multi.y",
                             profile: "", multi: true, cadence: "Daily 06:20")

        let scoped = LaunchAgentService.healthInputs(
            schedules: [perProfile, ghost, multi], statusProfile: "alpha", now: Date())
        XCTAssertEqual(scoped.map(\.activeSince), [created, nil, created])

        let fleetWide = LaunchAgentService.healthInputs(
            schedules: [multi], statusProfile: nil, now: Date())
        XCTAssertNil(fleetWide.first?.activeSince,
                     "a profile-less caller has no workspace to bound overdue with")
    }

    /// With Manage automation off the Schedules screen is where an admin looks, so it shows the
    /// sentence the health strip shows.
    func testAnUnreadableTimeHasOneReasonAndTheSchedulesScreenShowsIt() throws {
        let reason = try XCTUnwrap(LaunchAgentService.unreadableTimeReason("Fortnightly 06:00"))
        XCTAssertTrue(reason.contains("Fortnightly 06:00"), reason)
        XCTAssertTrue(reason.contains("Run now still works"), reason)
        XCTAssertNil(LaunchAgentService.unreadableTimeReason("Daily 06:00"))
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/SchedulesView.swift")
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains("unreadableTimeReason("))
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains("runNowWorks: runNowWorks.contains(schedule.id)"))
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains("LaunchAgentService.runNowStarts(schedules)"))
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains("runNowWorks = found"))
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains(#"line: "\(schedule.name): \(reason)""#))
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains("Text(verbatim: problem.line)"))
    }

    /// The product guard refuses Run now too, so the note must not promise it.
    func testARefusedScheduleIsNotPromisedRunNow() throws {
        let agents = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: agents) }
        let label = "\(LaunchAgentWriter.labelPrefix).alpha.x"
        func note() throws -> String {
            try XCTUnwrap(LaunchAgentService.unreadableTimeReason(
                "Fortnightly 06:00", label: label, runNowWorks: false, agentsDir: agents))
        }
        let without = try note()
        try Data().write(to: agents.appendingPathComponent("\(label).plist"))
        let with = try note()
        for text in [without, with] {
            XCTAssertTrue(text.contains("Fortnightly 06:00"), text)
            XCTAssertFalse(text.contains("Run now"), text)
        }
        XCTAssertTrue(with.contains("may still run it"), with)

        let refused = schedule("\(LaunchAgentWriter.labelPrefix).alpha.no", profile: "alpha",
                               multi: false, cadence: "Fortnightly 06:00")
        let free = schedule("\(LaunchAgentWriter.labelPrefix).beta.yes", profile: "beta",
                            multi: false, cadence: "Fortnightly 06:00")
        XCTAssertEqual(
            LaunchAgentService.runNowStarts([refused, free]) {
                $0.profile == "alpha" ? "refused" : nil
            }, [free.id])
    }

    /// A pre-2.8 plist with two calendar entries imports as a time the app cannot run, and the
    /// import leaves the plist loaded: the words must not say the schedule is stopped.
    func testAnImportedPlistStillThereIsSaidToRunStill() throws {
        let agents = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: agents) }
        let label = "\(LaunchAgentWriter.labelPrefix).alpha.two"
        let file = agents.appendingPathComponent("\(label).plist")
        let body: [String: Any] = [
            "Label": label,
            "ProgramArguments": [
                "/Applications/JamfReports.app/Contents/MacOS/JamfReports", "--scheduled-run",
                "--profile", "alpha", "--mode", "jamf-cli-only",
            ],
            "StartCalendarInterval": [
                ["Weekday": 1, "Hour": 8, "Minute": 0], ["Weekday": 4, "Hour": 8, "Minute": 0],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
            .write(to: file)
        let imported = try XCTUnwrap(
            LaunchAgentService.installedLegacy(in: agents).schedules.first)
        XCTAssertTrue(imported.schedule.hasPrefix("2×"), imported.schedule)
        func reason() -> String {
            LaunchAgentService.healthInputs(
                schedules: [imported], statusProfile: nil,
                refusal: { _ in nil }, warning: { _ in nil }, agentsDir: agents
            ).first?.refusal ?? ""
        }

        XCTAssertTrue(reason().contains("may still run it"), reason())
        XCTAssertTrue(reason().contains("Config Doctor"), reason())
        // The row those words point to is there, with its command.
        let rows = ConfigDoctorService.legacyPlistRows(
            agentsDir: agents,
            records: [try XCTUnwrap(ScheduleRecord(schedule: imported))])
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.first?.hint?.contains("launchctl bootout") == true)
        // It is not a second copy: the app never runs this time.
        let row = (rows.first?.detail ?? "") + " " + (rows.first?.hint ?? "")
        XCTAssertFalse(row.contains("twice"), row)
        XCTAssertTrue(row.contains("cannot read"), row)
        XCTAssertTrue(row.contains("Note the times"), row)
        XCTAssertNil(LaunchAgentService.unreadableTimeReason(
            "Daily 06:00", label: label, agentsDir: agents), "a time that reads is no fault")
        // A label that is not the app's own names no file, whatever sits at that path.
        let inner = agents.appendingPathComponent("inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let outside = LaunchAgentService.unreadableTimeReason(
            imported.schedule, label: "../\(label)", agentsDir: inner) ?? ""
        XCTAssertFalse(outside.contains("may still run it"), outside)

        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(reason().contains("may still run it"), reason())
        XCTAssertTrue(reason().contains("cannot run on its schedule"), reason())
    }

    func testAnUnreadableTimeReachesTheFailingRow() throws {
        let stored = schedule("com.github.tonyyo11.jamf-reports-community.alpha.x",
                              profile: "alpha", multi: false, cadence: "Fortnightly 06:00")
        func input(refusal: String?) throws -> LaunchAgentService.ScheduleHealthInput {
            try XCTUnwrap(LaunchAgentService.healthInputs(
                schedules: [stored], statusProfile: nil,
                refusal: { _ in refusal }, warning: { _ in nil }).first)
        }
        let unreadable = try input(refusal: nil)
        XCTAssertEqual(unreadable.refusal,
                       LaunchAgentService.unreadableTimeReason("Fortnightly 06:00"))
        XCTAssertTrue(unreadable.unreadableTime)
        let row = try XCTUnwrap(AutomationHealth.evaluate(inputs: [unreadable]).first)
        XCTAssertTrue(row.unreadableTime)
        XCTAssertFalse(row.offersRunHistory, "nothing ran, so there is no log")

        let refused = try input(refusal: "No login.")
        XCTAssertEqual(refused.refusal, "No login.")
        XCTAssertFalse(refused.unreadableTime)
    }

    /// A refused start writes a record, so its row keeps the way to the log.
    func testARefusedScheduleWithARecordOffersRunHistory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-refused-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let label = "com.github.tonyyo11.jamf-reports-community.alpha.x"
        try writeStatus(root: root, profile: "alpha", label: label,
                        finished: date(2026, 9, 7, 6, 30), success: true, refused: true)
        let stored = schedule(label, profile: "alpha", multi: false, cadence: "Daily 06:20")
        let input = try XCTUnwrap(LaunchAgentService.healthInputs(
            schedules: [stored], statusProfile: nil,
            refusal: { _ in "No login." }, warning: { _ in nil }).first)
        XCTAssertTrue(input.hasRunRecord)
        let row = try XCTUnwrap(AutomationHealth.evaluate(inputs: [input]).first)
        XCTAssertTrue(row.offersRunHistory)
    }

    /// A schedule that did not run and left no record has no log to open; a failed run has one.
    func testOnlyARowWithARecordOffersRunHistory() throws {
        func issue(
            _ kind: AutomationHealthIssue.Kind, reason: String?, record: Bool = false
        ) -> AutomationHealthIssue {
            AutomationHealthIssue(
                label: "l", displayName: "n", kind: kind, expectedFire: nil,
                lastRunFinishedAt: nil, reason: reason, hasRunRecord: record)
        }
        XCTAssertFalse(issue(.failing, reason: "why").offersRunHistory)
        XCTAssertTrue(issue(.failing, reason: "why", record: true).offersRunHistory)
        XCTAssertFalse(issue(.overdue, reason: nil, record: true).offersRunHistory)
        XCTAssertFalse(issue(.overdue, reason: nil).offersRunHistory)
        XCTAssertTrue(issue(.failing, reason: nil).offersRunHistory)
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/AutomationView.swift")
        XCTAssertTrue(try String(contentsOf: view, encoding: .utf8)
            .contains("if issue.offersRunHistory"))
    }
}
